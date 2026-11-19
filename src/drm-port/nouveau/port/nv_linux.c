/* SPDX-License-Identifier: MIT */
/*
 * nv_linux.c -- Linux kernel library functions nouveau calls that OpenBSD's
 * linux compat does not provide.  They are OS-independent: string parsing,
 * CRC32, the ACPI helpers Linux layers over ACPICA, and a size registry that
 * gives Linux's one-argument vunmap() OpenBSD's two-argument one.
 *
 * Compiled with nouveau's flags (gate.mk), so it sees the same Linux types.
 */
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/string.h>
#include <linux/mutex.h>
#include <linux/vmalloc.h>
#include <linux/acpi.h>
#include <linux/uuid.h>

/*
 * kstrndup: copy at most max bytes of s into a new NUL-terminated string.
 * Returns NULL for a NULL s or when the allocation fails.
 */
char *
kstrndup(const char *s, size_t max, gfp_t gfp)
{
	size_t len;
	char *p;

	if (s == NULL)
		return (NULL);
	len = strnlen(s, max);
	p = kmalloc(len + 1, gfp);
	if (p != NULL) {
		memcpy(p, s, len);
		p[len] = '\0';
	}
	return (p);
}

/*
 * kstrtol: parse a whole string as a signed long in the given base (0 means
 * auto-detect, as strtol).  Linux's contract: one trailing newline is
 * allowed, anything else after the number is -EINVAL, and overflow is
 * -ERANGE.  ddi_strtol() does the conversion and reports overflow.
 */
int
kstrtol(const char *s, unsigned int base, long *res)
{
	char *end;
	long v;
	int err;

	if (s == NULL || *s == '\0')
		return (-EINVAL);
	err = ddi_strtol(s, &end, (int)base, &v);
	if (err == ERANGE)
		return (-ERANGE);
	if (err != 0 || end == s)
		return (-EINVAL);
	if (*end == '\n')
		end++;
	if (*end != '\0')
		return (-EINVAL);
	*res = v;
	return (0);
}

/*
 * crc32_le: Linux's little-endian (bit-reflected) CRC-32, polynomial
 * 0xedb88320, with no pre- or post-inversion (callers pass ~0 as seed and
 * invert themselves).  Bitwise: it runs over a few firmware section headers
 * at GSP load time, so speed does not matter.
 */
u32
crc32_le(u32 crc, const void *buf, size_t len)
{
	const u8 *p = buf;
	int i;

	while (len-- > 0) {
		crc ^= *p++;
		for (i = 0; i < 8; i++)
			crc = (crc >> 1) ^ ((crc & 1) ? 0xedb88320U : 0);
	}
	return (crc);
}

/*
 * The vmap size registry.  OpenBSD's vunmap() needs the mapping's size,
 * which Linux callers don't pass.  nouveau holds few long-lived kernel
 * mappings (instance memory, user memory objects), so a list under a mutex
 * is enough.  An unknown address is a caller bug: warn and leak rather than
 * unmap a wrong range.
 */
struct nv_vmap {
	struct nv_vmap	*next;
	const void	*va;
	size_t		size;
};
static struct nv_vmap *nv_vmaps;
static kmutex_t nv_vmaps_lock;

void *
nouveau_vmap(struct vm_page **pages, unsigned int npages, unsigned long flags,
    pgprot_t prot)
{
	struct nv_vmap *m;
	void *va;

	m = kzalloc(sizeof (*m), GFP_KERNEL);
	if (m == NULL)
		return (NULL);
	va = (vmap)(pages, npages, flags, prot);
	if (va == NULL) {
		kfree(m);
		return (NULL);
	}
	m->va = va;
	m->size = (size_t)npages << PAGE_SHIFT;
	mutex_enter(&nv_vmaps_lock);
	m->next = nv_vmaps;
	nv_vmaps = m;
	mutex_exit(&nv_vmaps_lock);
	return (va);
}

void
nouveau_vunmap(const void *va)
{
	struct nv_vmap **mp, *m = NULL;

	if (va == NULL)
		return;
	mutex_enter(&nv_vmaps_lock);
	for (mp = &nv_vmaps; *mp != NULL; mp = &(*mp)->next) {
		if ((*mp)->va == va) {
			m = *mp;
			*mp = m->next;
			break;
		}
	}
	mutex_exit(&nv_vmaps_lock);
	if (m == NULL) {
		cmn_err(CE_WARN, "nouveau: vunmap of unknown address %p", va);
		return;
	}
	(vunmap)((void *)va, m->size);
	kfree(m);
}

/*
 * The HDA device link record (see nouveau_prelude.h).  Linux returns NULL on
 * failure, which dispnv50 reports with WARN_ON and -ENOMEM.
 */
struct device_link *
device_link_add(struct device *consumer, struct device *supplier, u32 flags)
{
	struct device_link *l = kzalloc(sizeof (*l), GFP_KERNEL);

	(void)flags;
	if (l != NULL) {
		l->consumer = consumer;
		l->supplier = supplier;
	}
	return (l);
}

void
device_link_del(struct device_link *l)
{
	kfree(l);
}

/*
 * ACPI helpers, as Linux's drivers/acpi/utils.c defines them over ACPICA.
 */
acpi_status
acpi_evaluate_integer(acpi_handle h, const char *path,
    struct acpi_object_list *args, unsigned long long *val)
{
	union acpi_object obj;
	struct acpi_buffer buf = { sizeof (obj), &obj };
	acpi_status st;

	st = AcpiEvaluateObject(h, path, args, &buf);
	if (ACPI_FAILURE(st))
		return (st);
	if (obj.type != ACPI_TYPE_INTEGER)
		return (AE_BAD_PARAMETER);
	*val = obj.integer.value;
	return (AE_OK);
}

bool
acpi_has_method(acpi_handle h, const char *name)
{
	acpi_handle m;

	return (ACPI_SUCCESS(AcpiGetHandle(h, name, &m)));
}

/*
 * acpi_evaluate_dsm: run _DSM(guid, rev, func, argv4) on h.  Returns the
 * ACPICA-allocated result (the caller frees it with ACPI_FREE) or NULL.  The
 * GUID goes in as a 16-byte buffer in its in-memory (mixed-endian) order,
 * as the ACPI spec's ToUUID produces it.
 */
union acpi_object *
acpi_evaluate_dsm(acpi_handle h, const guid_t *guid, u64 rev, u64 func,
    union acpi_object *argv4)
{
	union acpi_object params[4];
	struct acpi_object_list in = { 4, params };
	struct acpi_buffer out = { ACPI_ALLOCATE_BUFFER, NULL };

	params[0].type = ACPI_TYPE_BUFFER;
	params[0].buffer.length = sizeof (guid_t);
	params[0].buffer.pointer = (uint8_t *)guid;
	params[1].type = ACPI_TYPE_INTEGER;
	params[1].integer.value = rev;
	params[2].type = ACPI_TYPE_INTEGER;
	params[2].integer.value = func;
	if (argv4 != NULL) {
		params[3] = *argv4;
	} else {
		params[3].type = ACPI_TYPE_PACKAGE;
		params[3].package.count = 0;
		params[3].package.elements = NULL;
	}
	if (ACPI_FAILURE(AcpiEvaluateObject(h, "_DSM", &in, &out)))
		return (NULL);
	return (out.pointer);
}

union acpi_object *
acpi_evaluate_dsm_typed(acpi_handle h, const guid_t *guid, u64 rev, u64 func,
    union acpi_object *argv4, acpi_object_type type)
{
	union acpi_object *o = acpi_evaluate_dsm(h, guid, rev, func, argv4);

	if (o != NULL && o->type != type) {
		ACPI_FREE(o);
		o = NULL;
	}
	return (o);
}

/*
 * acpi_check_dsm: does _DSM(guid, rev) implement every function in funcs?
 * Function 0 returns a bitmask of supported functions; bit 0 set means the
 * mask is valid.  funcs == 0 asks only whether _DSM answers at all.
 */
bool
acpi_check_dsm(acpi_handle h, const guid_t *guid, u64 rev, u64 funcs)
{
	union acpi_object *o;
	u64 mask = 0;
	int i;

	o = acpi_evaluate_dsm(h, guid, rev, 0, NULL);
	if (o == NULL)
		return (false);
	if (o->type == ACPI_TYPE_INTEGER) {
		mask = o->integer.value;
	} else if (o->type == ACPI_TYPE_BUFFER) {
		for (i = 0; i < (int)o->buffer.length && i < 8; i++)
			mask |= (u64)o->buffer.pointer[i] << (i * 8);
	}
	ACPI_FREE(o);
	if ((mask & 1) == 0)
		return (false);
	return (funcs == 0 || (mask & funcs) == funcs);
}
