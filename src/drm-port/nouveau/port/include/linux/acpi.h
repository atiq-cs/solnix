/* SPDX-License-Identifier: MIT */
/*
 * <linux/acpi.h> for nouveau on illumos.
 *
 * This replaces OpenBSD's header for nouveau objects only (port/include is
 * searched before the OpenBSD tree).  OpenBSD's version describes objects with
 * its own AML interpreter's layout and has no packages; nouveau's _DSM, _ROM,
 * _DOD and MXM code needs Linux's, which is ACPICA's.  illumos runs ACPICA
 * (misc/acpica), so the Linux names map straight onto the ACPICA entry points
 * with no translation: union acpi_object, struct acpi_buffer and struct
 * acpi_object_list below have ACPI_OBJECT's, ACPI_BUFFER's and
 * ACPI_OBJECT_LIST's layout (uts/intel/sys/acpi/actypes.h), field for field.
 *
 * The helpers Linux builds on top of ACPICA (acpi_evaluate_integer,
 * acpi_has_method, acpi_check_dsm, acpi_evaluate_dsm) are in port/nv_linux.c.
 */
#ifndef _NVK2_LINUX_ACPI_H
#define _NVK2_LINUX_ACPI_H

#include <sys/types.h>
#include <linux/types.h>
#include <linux/uuid.h>
#include <linux/module.h>
#include <linux/property.h>

typedef uint32_t	acpi_status;
typedef void		*acpi_handle;
typedef uint64_t	acpi_size;
typedef uint32_t	acpi_object_type;

union acpi_object {
	acpi_object_type type;
	struct {
		acpi_object_type type;
		uint64_t	value;
	} integer;
	struct {
		acpi_object_type type;
		uint32_t	length;
		char		*pointer;
	} string;
	struct {
		acpi_object_type type;
		uint32_t	length;
		uint8_t		*pointer;
	} buffer;
	struct {
		acpi_object_type type;
		uint32_t	count;
		union acpi_object *elements;
	} package;
	struct {
		acpi_object_type type;
		acpi_object_type actual_type;
		acpi_handle	handle;
	} reference;
	struct {
		acpi_object_type type;
		uint32_t	proc_id;
		uint64_t	pblk_address;
		uint32_t	pblk_length;
	} processor;
	struct {
		acpi_object_type type;
		uint32_t	system_level;
		uint32_t	resource_order;
	} power_resource;
};

struct acpi_buffer {
	acpi_size	length;
	void		*pointer;
};

struct acpi_object_list {
	uint32_t	count;
	union acpi_object *pointer;
};

#define ACPI_ALLOCATE_BUFFER	((acpi_size)-1)
#define ACPI_FULL_PATHNAME	0

#define ACPI_TYPE_ANY		0x00
#define ACPI_TYPE_INTEGER	0x01
#define ACPI_TYPE_STRING	0x02
#define ACPI_TYPE_BUFFER	0x03
#define ACPI_TYPE_PACKAGE	0x04
#define ACPI_TYPE_DEVICE	0x06

/* ACPICA's exception codes (acexcep.h): environment 0x0nnn, programmer 0x1nnn. */
#define AE_OK			((acpi_status)0x0000)
#define AE_ERROR		((acpi_status)0x0001)
#define AE_NOT_FOUND		((acpi_status)0x0005)
#define AE_NOT_EXIST		((acpi_status)0x0006)
#define AE_TYPE			((acpi_status)0x0008)
#define AE_BAD_PARAMETER	((acpi_status)0x1001)
#define ACPI_SUCCESS(s)		((s) == AE_OK)
#define ACPI_FAILURE(s)		((s) != AE_OK)

/* The ACPICA entry points, by their Linux names. */
extern acpi_status AcpiEvaluateObject(acpi_handle, const char *,
    struct acpi_object_list *, struct acpi_buffer *);
extern acpi_status AcpiGetHandle(acpi_handle, const char *, acpi_handle *);
extern acpi_status AcpiGetName(acpi_handle, uint32_t, struct acpi_buffer *);
extern acpi_status AcpiGetNextObject(acpi_object_type, acpi_handle,
    acpi_handle, acpi_handle *);
extern const char *AcpiFormatException(acpi_status);
extern void AcpiOsFree(void *);
#define acpi_evaluate_object	AcpiEvaluateObject
#define acpi_get_handle		AcpiGetHandle
#define acpi_get_name		AcpiGetName
#define acpi_get_next_object	AcpiGetNextObject
#define acpi_format_exception	AcpiFormatException
/*
 * Linux's ACPI_FREE is kfree, which ignores NULL; illumos's AcpiOsFree reads
 * the size word before the pointer, so a NULL panics.  nouveau frees a NULL
 * _DSM result when the firmware has no such method (r535_gsp_acpi_jt on an
 * EC2 g5: a #pf at 0xfffffffffffffff8).
 */
#define ACPI_FREE(p)		do { void *__p = (p); if (__p != NULL) AcpiOsFree(__p); } while (0)

/* Linux's helpers over ACPICA, in port/nv_linux.c. */
extern acpi_status acpi_evaluate_integer(acpi_handle, const char *,
    struct acpi_object_list *, unsigned long long *);
extern bool acpi_has_method(acpi_handle, const char *);
extern bool acpi_check_dsm(acpi_handle, const guid_t *, u64, u64);
extern union acpi_object *acpi_evaluate_dsm(acpi_handle, const guid_t *, u64,
    u64, union acpi_object *);
extern union acpi_object *acpi_evaluate_dsm_typed(acpi_handle, const guid_t *,
    u64, u64, union acpi_object *, acpi_object_type);

/*
 * ACPI_HANDLE(dev): the ACPI node of a device.  nouveau's struct device is
 * the OpenBSD-layer device whose dv_private is the illumos dip (see
 * obsd-compat/obsd_kern.h), and acpica_get_handle() maps a dip to its node.
 */
struct device;
extern acpi_handle nouveau_acpi_handle(struct device *);
#define ACPI_HANDLE(dev)	nouveau_acpi_handle(dev)

#define acpi_handle_info(h, fmt, ...)	\
	printf("nouveau: ACPI: " fmt, ##__VA_ARGS__)

/*
 * The ACPI video bus (Linux drivers/acpi/acpi_video.c) has no illumos
 * counterpart, so no device has an ACPI companion and nouveau_acpi_edid()
 * returns no EDID, as on a Linux kernel built without CONFIG_ACPI_VIDEO.
 * Only LVDS-era panels publish their EDID through _DDC; eDP panels on the
 * GPUs in scope are read over DP AUX.
 */
struct acpi_device;
#define ACPI_COMPANION(dev)		((struct acpi_device *)NULL)
#define ACPI_VIDEO_DISPLAY_LCD		4
#define acpi_video_get_edid(adev, type, id, edid)	(-ENODEV)

/* The ACPI notifier chain nouveau_display.c registers on (OpenBSD's drm_linux.c). */
struct acpi_bus_event {
	const char	*device_class;
	int		type;
};
#define ACPI_VIDEO_CLASS		"video"
#define ACPI_VIDEO_NOTIFY_PROBE		0x81
struct notifier_block;
extern int register_acpi_notifier(struct notifier_block *);
extern int unregister_acpi_notifier(struct notifier_block *);

#endif /* _NVK2_LINUX_ACPI_H */
