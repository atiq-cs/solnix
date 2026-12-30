/* SPDX-License-Identifier: MIT */
/*
 * nouveau_glue.c -- the few things the illumos cdev (nouveau_illumos.c) needs
 * from inside OpenBSD's drm structures, as src/drm-port/i915/i915_drmglue.c is
 * for i915.  Compiled with nouveau's flags (gate.mk, nouveau-driver.nix), so it
 * may name struct drm_device and drm_file; nouveau_illumos.c stays a plain DDI
 * file and calls only these functions.
 *
 * odev is always a dev_t whose minor is the OpenBSD drm minor
 * (i915_drmioc.h i915_il_ominor), the value drmopen keyed the drm_file with.
 */
#include <drm/drm_device.h>
#include <drm/drm_drv.h>
#include <drm/drm_file.h>
#include "nouveau_drv.h"
#include "nouveau_chan.h"
#include "nouveau_fence.h"
#include "nouveau_bo.h"
#include "nouveau_gem.h"
#include "nouveau_abi16.h"
#include <drm/drm_vma_manager.h>
#include <drm/ttm/ttm_tt.h>
#include <subdev/gsp.h>
#include <linux/dma-buf.h>
#include <drm/drm_prime.h>
#include <linux/file.h>
#include <linux/sync_file.h>
#include "dmabuf_il.h"

extern void obsd_dmabuf_register_pages(dev_info_t *, major_t, int,
    const dmabuf_il_pageops_t *);

static struct drm_file *
glue_file(dev_t odev)
{
	struct drm_device *dev = drm_get_device_from_kdev(odev);
	struct drm_file *fp;

	if (dev == NULL)
		return (NULL);
	mutex_lock(&dev->filelist_mutex);
	fp = drm_find_file_by_minor(dev, minor(odev));
	mutex_unlock(&dev->filelist_mutex);
	return (fp);
}

/*
 * The drm_cd unit of the drm child drm_attach_pci() made for dev, once
 * nouveau_drm_device_init()'s drm_dev_register() has run; -1 otherwise.
 */
int
nouveau_glue_drm_unit(struct drm_device *dev)
{
	extern struct cfdriver drm_cd;
	int u;

	if (dev == NULL)
		return (-1);
	for (u = 0; u < drm_cd.cd_ndevs; u++) {
		struct drm_softc *sc = drm_cd.cd_devs[u];

		if (sc != NULL && sc->sc_drm == dev)
			return (dev->registered ? u : -1);
	}
	return (-1);
}

/*
 * Detach the drm child drm_attach_pci() made (drm_detach, which drops the
 * last drm_device reference) and free it, as amdgpu_detach's config_detach.
 */
void
nouveau_glue_drm_free(struct drm_device *dev)
{
	obsd_config_free(dev->dev);
}

/* Files open on the device: detach refuses while there are any. */
int
nouveau_glue_open_count(struct drm_device *dev)
{
	return (atomic_read(&dev->open_count));
}

/*
 * References to the device beyond the one drm_attach() made: a dma-buf, a
 * drm client, or a GPU VM still being torn down after its file closed.
 * The detach, and N5's idle power-off, wait for 0.
 */
int
nouveau_glue_drm_refs(struct drm_device *dev)
{
	return (kref_read(&dev->ref) - 1);
}

/*
 * chpoll(9E) for a drm clone: readable while the drm_file has events
 * queued (vblank, page flip).  The pollhead is the drm_file's selinfo, which
 * OpenBSD's drm wakes with selwakeup (pollwakeup in obsd_glue.c).
 */
int
nouveau_glue_chpoll(dev_t odev, short events, int anyyet, short *reventsp,
    struct pollhead **phpp)
{
	struct drm_file *fp = glue_file(odev);

	if (fp == NULL)
		return (ENXIO);
	*reventsp = 0;
	if (!list_empty(&fp->event_list))
		*reventsp = events & (POLLIN | POLLRDNORM);
	if ((*reventsp == 0 && !anyyet) || (events & POLLET))
		*phpp = &fp->rsel.si_ph;
	return (0);
}

/* poll(9E): clean the pollhead before drmclose frees the drm_file holding it. */
void
nouveau_glue_pollhead_clean(dev_t odev)
{
	struct drm_file *fp = glue_file(odev);

	if (fp != NULL)
		pollhead_clean(&fp->rsel.si_ph);
}

/*
 * One fence on chan, waited for twice over: first by polling (nouveau's busy
 * wait), which shows the channel ran the push buffer and the GPU released
 * the fence semaphore; then a second fence by sleeping (the lazy wait), which
 * completes only when the GPU's non-stall interrupt reaches nouveau's handler
 * and its event work signals the fence.
 */
static void
glue_selftest_chan(struct nouveau_drm *drm, struct nouveau_channel *chan,
    const char *what)
{
	struct nouveau_fence *fence = NULL;
	hrtime_t t0;
	int busy, lazy;

	if (chan == NULL) {
		NV_INFO(drm, "selftest: %s: no channel\n", what);
		return;
	}
	t0 = gethrtime();
	busy = nouveau_fence_new(&fence, chan);
	if (busy == 0) {
		busy = nouveau_fence_wait(fence, false, false);
		nouveau_fence_unref(&fence);
	}
	lazy = nouveau_fence_new(&fence, chan);
	if (lazy == 0) {
		lazy = nouveau_fence_wait(fence, true, false);
		nouveau_fence_unref(&fence);
	}
	NV_INFO(drm, "selftest: %s channel %d: busy fence %d, lazy fence %d, "
	    "%lld us\n", what, chan->chid, busy, lazy,
	    (long long)((gethrtime() - t0) / 1000));
}

/* The bring-up self test (nouveau.conf selftest=1): each kernel channel. */
void
nouveau_glue_selftest(struct drm_device *dev)
{
	struct nouveau_drm *drm = nouveau_drm(dev);

	glue_selftest_chan(drm, drm->channel, "gr");
	glue_selftest_chan(drm, drm->cechan, "ce");
}

/*
 * Drop one mapping's pin, under the BO's reservation.  The last pin also
 * gives back the I/O window (the BAR1 range of a VRAM BO), as a move or the
 * BO's release would.  A window another pin, or nouveau's own kernel map
 * of the BO (nvbo->kmap), still uses stays, because that still points into
 * it.  Note that Linux's fault path puts a
 * mapped BO on nouveau's io_reserve_lru, so a later reservation can take
 * its window back; a devmap mapping cannot be revoked and never joins that
 * list, so its window stays until the last pin goes.
 */
static void
glue_bo_unpin_locked(struct nouveau_bo *nvbo)
{
	nouveau_bo_unpin_locked(nvbo);
	if (nvbo->bo.pin_count == 0 && nvbo->kmap.virtual == NULL)
		ttm_mem_io_free(nvbo->bo.bdev, nvbo->bo.resource);
}

/*
 * GEM mmap for the cdev's devmap(9E).  Mesa's nouveau winsys and NVK map a
 * whole BO at the offset NOUVEAU_GEM_NEW or GEM_INFO returned (map_handle,
 * the BO's drm_vma node).  OpenBSD's drm serves that offset from a uvm
 * pager fault (drm_gem_mmap, nouveau_ttm_fault); illumos has no such pager
 * for a character device, so the BO is pinned where it lives and its I/O
 * window reserved (ttm_mem_io_reserve, what the fault path does first).
 * A BO behind the BAR (VRAM, or tiled GART, through BAR1) gets no kernel
 * mapping: the cdev maps its bus address straight to the user.  Note that
 * a whole-BO kernel map of VRAM draws on the kernel's 1 GiB device arena,
 * which a few large BOs exhaust.  Only system pages (GART) are kmapped
 * whole, and that kernel VA is what the cdev hands to segdev as a umem
 * cookie, as i915_drmglue.c does for dumb buffers.  The pin, the window and
 * the kmap last until nouveau_glue_bo_unmap.
 *
 * Returns 0 and fills *kvap (GART) or *pap (the bus address behind the
 * BAR), *sizep, *wbp (map the user side cached) and *objp (the handle for
 * unmap), or an errno: ENXIO for a file that is not open, EINVAL for an
 * offset and length that are not one BO this file may see.
 */
struct glue_bomap {
	struct nouveau_bo	*nvbo;
	struct ttm_bo_kmap_obj	kmap;
};

static int glue_bo_pin_map(struct nouveau_bo *, void **, uint64_t *, size_t *,
    int *, void **);

int
nouveau_glue_bo_map(dev_t odev, uint64_t off, size_t len, void **kvap,
    uint64_t *pap, size_t *sizep, int *wbp, void **objp)
{
	struct drm_file *fp = glue_file(odev);
	struct drm_device *dev;
	struct drm_vma_offset_node *node;
	struct drm_gem_object *gem = NULL;

	if (fp == NULL)
		return (ENXIO);
	dev = fp->minor->dev;

	/* The node of exactly this offset and size, referenced, as drm_gem_mmap. */
	drm_vma_offset_lock_lookup(dev->vma_offset_manager);
	node = drm_vma_offset_exact_lookup_locked(dev->vma_offset_manager,
	    off >> PAGE_SHIFT, atop(round_page(len)));
	if (node != NULL) {
		gem = container_of(node, struct drm_gem_object, vma_node);
		if (!kref_get_unless_zero(&gem->refcount))
			gem = NULL;
	}
	drm_vma_offset_unlock_lookup(dev->vma_offset_manager);
	if (gem == NULL)
		return (EINVAL);
	if (!drm_vma_node_is_allowed(node, fp)) {
		drm_gem_object_put(gem);
		return (EINVAL);
	}
	return (glue_bo_pin_map(nouveau_gem_object(gem), kvap, pap, sizep, wbp,
	    objp));
}

/*
 * Pin a referenced BO in the placement it has now and reserve its I/O
 * window: a BO behind the BAR comes back as *pap, system pages kmapped whole
 * as *kvap.  The reference becomes the mapping's (nouveau_glue_bo_unmap
 * drops it), or is dropped on an error.
 */
static int
glue_bo_pin_map(struct nouveau_bo *nvbo, void **kvap, uint64_t *pap,
    size_t *sizep, int *wbp, void **objp)
{
	struct glue_bomap *m;
	bool iomem;
	uint32_t domain;
	int ret;

	m = kzalloc(sizeof (*m), GFP_KERNEL);
	m->nvbo = nvbo;
	*kvap = NULL;
	*pap = 0;
	ret = ttm_bo_reserve(&nvbo->bo, false, false, NULL);
	if (ret == 0) {
		domain = nvbo->bo.resource->mem_type == TTM_PL_VRAM ?
		    NOUVEAU_GEM_DOMAIN_VRAM : NOUVEAU_GEM_DOMAIN_GART;
		ret = nouveau_bo_pin_locked(nvbo, domain, false);
		if (ret == 0) {
			ret = ttm_mem_io_reserve(nvbo->bo.bdev,
			    nvbo->bo.resource);
			if (ret == 0 && nvbo->bo.resource->bus.is_iomem)
				*pap = nvbo->bo.resource->bus.offset;
			else if (ret == 0)
				ret = ttm_bo_kmap(&nvbo->bo, 0,
				    PFN_UP(nvbo->bo.base.size), &m->kmap);
			if (ret != 0)
				glue_bo_unpin_locked(nvbo);
		}
		ttm_bo_unreserve(&nvbo->bo);
	}
	if (ret != 0) {
		kfree(m);
		drm_gem_object_put(&nvbo->bo.base);
		return (-ret);
	}

	/* The BAR and uncached GART pages map write-combined; cached GART, WB. */
	if (*pap == 0)
		*kvap = ttm_kmap_obj_virtual(&m->kmap, &iomem);
	*sizep = nvbo->bo.base.size;
	*wbp = *pap == 0 && nvbo->bo.ttm != NULL &&
	    nvbo->bo.ttm->caching == ttm_cached;
	*objp = m;
	return (0);
}

/* Undo nouveau_glue_bo_map: the kmap, the pin and the GEM reference. */
void
nouveau_glue_bo_unmap(void *o)
{
	struct glue_bomap *m = o;
	struct nouveau_bo *nvbo = m->nvbo;

	ttm_bo_kunmap(&m->kmap);
	if (ttm_bo_reserve(&nvbo->bo, false, false, NULL) == 0) {
		glue_bo_unpin_locked(nvbo);
		ttm_bo_unreserve(&nvbo->bo);
	}
	drm_gem_object_put(&nvbo->bo.base);
	kfree(m);
}

/*
 * GSP RPC timeouts since the module loaded, counted by the port patch of
 * r535/rpc.c (nouveau-glue.patch) wherever nouveau gives up waiting on the
 * GSP's message or command queue.
 * shortcut: one count for every instance and never reset, so one hung GSP
 * marks all GPUs unmanaged until modunload; make it per nvkm_gsp if a host
 * ever carries two.
 */
unsigned int nouveau_gsp_rpc_timeouts;

/*
 * N5's "managed" bit, kstat nouveau:<inst>:gsp:managed: 1 while GSP-RM runs
 * on the GPU and has not stopped answering.  Under GSP-RM the firmware owns
 * thermal and clock management, so the thermal guard relaxes its limits
 * only while this reads 1.  r535_gsp_init sets gsp->running once the GSP
 * booted; r535_gsp_fini clears it before the GPU is let go; an RPC timeout
 * clears the bit for good.  0 for a device with no drm attach or no GSP.
 */
int
nouveau_glue_gsp_managed(struct drm_device *dev)
{
	struct nvkm_device *device;

	if (dev == NULL || nouveau_gsp_rpc_timeouts != 0)
		return (0);
	device = nvxx_device(nouveau_drm(dev));
	return (device != NULL && device->gsp != NULL &&
	    device->gsp->running ? 1 : 0);
}

/*
 * The dGPU's VRAM, kstat nouveau:<inst>:mem {used, total}: *totalp is the
 * VRAM nouveau exposes to clients (drm->gem.vram_available, the "VRAM: N
 * MiB" the driver logs at attach, equal to the NVIF ram_user), *usedp the
 * bytes the TTM VRAM manager has handed out (ttm_resource_manager_usage,
 * the same value NOUVEAU_GETPARAM_VRAM_USED returns).  Both read driver
 * state already in memory: no MMIO, so the call never touches the GPU and
 * never wakes it.  The caller must only call this while the drm attach is
 * up (nouveau_illumos.c guards it on il_drm_state and GSP-RM being
 * managed); dev must be that attach's drm_device.
 */
void
nouveau_glue_vram(struct drm_device *dev, uint64_t *usedp, uint64_t *totalp)
{
	struct nouveau_drm *drm = nouveau_drm(dev);
	struct ttm_resource_manager *vram_mgr =
	    ttm_manager_type(&drm->ttm.bdev, TTM_PL_VRAM);

	*totalp = drm->gem.vram_available;
	*usedp = vram_mgr != NULL ?
	    (uint64_t)ttm_resource_manager_usage(vram_mgr) : 0;
}

/*
 * DRM_NOUVEAU_NVIF, which Linux serves outside the drm ioctl table
 * (nouveau_drm_ioctl, the driver's unlocked_ioctl): the argument is
 * variable-length, so nouveau_abi16_ioctl copies it in and out itself from
 * the user address uarg, size bytes (the size field of the command).
 * Mesa's nouveau winsys allocates its device object and reads the device
 * info this way.  Returns 0 or an errno.
 */
int
nouveau_glue_nvif(dev_t odev, void *uarg, uint32_t size)
{
	struct drm_file *fp = glue_file(odev);

	if (fp == NULL)
		return (ENXIO);
	return (-nouveau_abi16_ioctl(fp, uarg, size));
}

/*
 * dma-buf fds (PRIME export), misc/dmabuf's minors of this node.  The
 * cdev's open, close, prop_op "Size" and devmap of a DMABUF-kind minor come
 * here with the minor's slot, as i915_drmglue.c's dma-buf trio does for
 * i915.  Only this driver's own GEM exports are served: the file's dma_buf
 * must be a drm_gem_prime_export of a nouveau BO.
 */
static struct nouveau_bo *
glue_dmabuf_bo(uint32_t slot, struct file **fpp)
{
	struct file *fp = obsd_file_get(slot);
	struct dma_buf *db;

	if (fp == NULL)
		return (NULL);
	db = fp->f_data;
	if (fp->f_type != DTYPE_DMABUF || db == NULL || db->ops == NULL ||
	    db->ops->release != drm_gem_dmabuf_release) {
		FRELE(fp, curproc);
		return (NULL);
	}
	*fpp = fp;
	return (nouveau_gem_object(db->priv));
}

/* open(9E) from misc/dmabuf's insert: only a live slot opens. */
int
nouveau_glue_dmabuf_open(uint32_t slot)
{
	struct file *fp = obsd_file_get(slot);

	if (fp == NULL)
		return (ENXIO);
	FRELE(fp, curproc);
	return (0);
}

static void glue_poll_free(uint32_t);

/* The last close(9E) of the slot: drop the fds' references. */
void
nouveau_glue_dmabuf_close(uint32_t slot)
{
	glue_poll_free(slot);
	obsd_file_lastclose(slot);
}

/* The exported BO's size for prop_op "Size", or -1 (not one of ours). */
int64_t
nouveau_glue_dmabuf_size(uint32_t slot)
{
	struct file *fp;
	struct nouveau_bo *nvbo = glue_dmabuf_bo(slot, &fp);
	int64_t sz;

	if (nvbo == NULL)
		return (-1);
	sz = (int64_t)nvbo->bo.base.size;
	FRELE(fp, curproc);
	return (sz);
}

/*
 * mmap of a dma-buf fd: nouveau_glue_bo_map's pin and kmap (or BAR address)
 * of the exported BO, whatever process maps it.  The mapping holds its own
 * GEM reference, so it outlives the fd as a GEM mmap outlives the handle.
 */
int
nouveau_glue_dmabuf_map(uint32_t slot, void **kvap, uint64_t *pap,
    size_t *sizep, int *wbp, void **objp)
{
	struct file *fp;
	struct nouveau_bo *nvbo = glue_dmabuf_bo(slot, &fp);

	if (nvbo == NULL)
		return (ENXIO);
	drm_gem_object_get(&nvbo->bo.base);
	FRELE(fp, curproc);
	return (glue_bo_pin_map(nvbo, kvap, pap, sizep, wbp, objp));
}

/*
 * misc/dmabuf's page hand-off (dmabuf_il.h) for an importer in another
 * driver: the BO pinned in GART (nouveau_gem_prime_pin, as Linux pins a
 * PRIME export for a foreign importer) and the pfns of its TTM pages.  The
 * importer holds the file from before the pin until after the unpin.  A BO
 * that cannot move to GART (no_share, or pinned in VRAM by a scanout) is
 * EBUSY, as Linux's pin fails for it.
 */
struct glue_dmabuf_pin {
	struct nouveau_bo	*nvbo;
	size_t			npages;
	pfn_t			pfns[];
};

static int
glue_dmabuf_pin(struct file *fp, dmabuf_il_pages_t *dp)
{
	struct dma_buf *db = fp->f_data;
	struct nouveau_bo *nvbo;
	struct glue_dmabuf_pin *p;
	size_t i, n;
	int ret;

	if (db == NULL || db->ops == NULL ||
	    db->ops->release != drm_gem_dmabuf_release)
		return (EOPNOTSUPP);
	nvbo = nouveau_gem_object(db->priv);
	if (nvbo->no_share)
		return (EPERM);
	if ((ret = ttm_bo_reserve(&nvbo->bo, false, false, NULL)) != 0)
		return (-ret);
	if (nouveau_gem_prime_pin(&nvbo->bo.base) != 0) {
		ttm_bo_unreserve(&nvbo->bo);
		return (EBUSY);
	}
	if (nvbo->bo.ttm == NULL || nvbo->bo.resource->mem_type != TTM_PL_TT) {
		nouveau_gem_prime_unpin(&nvbo->bo.base);
		ttm_bo_unreserve(&nvbo->bo);
		return (EBUSY);
	}
	n = nvbo->bo.ttm->num_pages;
	p = kzalloc(sizeof (*p) + n * sizeof (pfn_t), GFP_KERNEL);
	p->nvbo = nvbo;
	p->npages = n;
	for (i = 0; i < n; i++)
		p->pfns[i] = nvbo->bo.ttm->pages[i]->pg_pfn;
	ttm_bo_unreserve(&nvbo->bo);
	drm_gem_object_get(&nvbo->bo.base);
	dp->dp_npages = n;
	dp->dp_pfns = p->pfns;
	dp->dp_cookie = p;
	return (0);
}

static void
glue_dmabuf_unpin(struct file *fp, dmabuf_il_pages_t *dp)
{
	struct glue_dmabuf_pin *p = dp->dp_cookie;
	struct nouveau_bo *nvbo = p->nvbo;

	(void) fp;
	if (ttm_bo_reserve(&nvbo->bo, false, false, NULL) == 0) {
		nouveau_gem_prime_unpin(&nvbo->bo.base);
		ttm_bo_unreserve(&nvbo->bo);
	}
	drm_gem_object_put(&nvbo->bo.base);
	kfree(p);
}

static const dmabuf_il_pageops_t glue_dmabuf_pageops = {
	.dpo_pin = glue_dmabuf_pin,
	.dpo_unpin = glue_dmabuf_unpin,
};

/* DDI attach: this node's dma-buf minors, with the page hand-off. */
void
nouveau_glue_dmabuf_register(dev_info_t *dip, major_t maj, int inst)
{
	obsd_dmabuf_register_pages(dip, maj, inst, &glue_dmabuf_pageops);
}

/*
 * Implicit sync on nouveau's dma-buf fds: Linux's dma-buf uAPI
 * (DMA_BUF_IOCTL_EXPORT_SYNC_FILE, DMA_BUF_IOCTL_IMPORT_SYNC_FILE, and
 * poll(2)), served from the exported BO's reservation object.  Mesa's WSI
 * and smithay order a client's GPU writes before a compositor's reads with
 * these, so no dma_resv is ever shared between drivers: an importer in
 * another driver waits on the fd, and only nouveau's own code reads or
 * changes nouveau's resv.  A sync_file made here is one of this node's
 * DMABUF-kind minors too (sync_file_create's fnew), so its poll(2) comes to
 * nouveau_glue_dmabuf_chpoll as well, and only nouveau can read its fence
 * back (dmabuf_il_getfile lets no sync_file cross drivers).
 */
#define	GLUE_SYNC_READ	1u	/* DMA_BUF_SYNC_READ */
#define	GLUE_SYNC_WRITE	2u	/* DMA_BUF_SYNC_WRITE */
#define	GLUE_SYNC_RW	(GLUE_SYNC_READ | GLUE_SYNC_WRITE)

/*
 * DMA_BUF_IOCTL_EXPORT_SYNC_FILE: a sync_file fd whose one fence stands for
 * every fence an access of kind flags must wait for (a write waits for all
 * of them, a read for the writers), or an already signalled stub when there
 * is none, as Linux's dma_buf_export_sync_file.  ENOTTY when the slot is a
 * sync_file rather than one of nouveau's dma-bufs.
 */
int
nouveau_glue_dmabuf_export_sync(uint32_t slot, uint32_t flags, int *fdp)
{
	struct file *fp;
	struct nouveau_bo *nvbo = glue_dmabuf_bo(slot, &fp);
	struct dma_fence *f = NULL;
	struct sync_file *sf;
	int fd, ret;

	if (nvbo == NULL)
		return (ENOTTY);
	if ((flags & ~GLUE_SYNC_RW) != 0 || (flags & GLUE_SYNC_RW) == 0) {
		FRELE(fp, curproc);
		return (EINVAL);
	}
	ret = -dma_resv_get_singleton(nvbo->bo.base.resv,
	    dma_resv_usage_rw((flags & GLUE_SYNC_WRITE) != 0), &f);
	FRELE(fp, curproc);
	if (ret != 0)
		return (ret);
	if (f == NULL)
		f = dma_fence_get_stub();
	ret = ENOMEM;
	if ((fd = get_unused_fd_flags(O_CLOEXEC)) < 0) {
		ret = EMFILE;
	} else if ((sf = sync_file_create(f)) == NULL) {
		put_unused_fd(fd);
	} else {
		fd_install(fd, sf->file);
		*fdp = fd;
		ret = 0;
	}
	dma_fence_put(f);
	return (ret);
}

/*
 * DMA_BUF_IOCTL_IMPORT_SYNC_FILE: add the fence of sync_file fd sfd to the
 * BO's resv, as a writer if flags has DMA_BUF_SYNC_WRITE and as a reader
 * otherwise, so later readers (or every later access) wait for it.  Linux
 * unwraps containers; here one level of dma_fence_array (what an exported
 * sync_file holds) is unwrapped and a chain is EINVAL, as is a sync_file of
 * another driver (sync_file_get_fence cannot see it).
 */
int
nouveau_glue_dmabuf_import_sync(uint32_t slot, uint32_t flags, int sfd)
{
	struct file *fp;
	struct nouveau_bo *nvbo = glue_dmabuf_bo(slot, &fp);
	struct dma_fence *f, *leaf;
	struct dma_resv *resv;
	unsigned int i, n = 0;
	int ret = 0;

	if (nvbo == NULL)
		return (ENOTTY);
	if ((flags & ~GLUE_SYNC_RW) != 0 || (flags & GLUE_SYNC_RW) == 0 ||
	    (f = sync_file_get_fence(sfd)) == NULL) {
		FRELE(fp, curproc);
		return (EINVAL);
	}
	dma_fence_array_for_each(leaf, i, f) {
		if (dma_fence_is_container(leaf))
			ret = EINVAL;
		n++;
	}
	resv = nvbo->bo.base.resv;
	if (ret == 0 && n > 0) {
		(void) dma_resv_lock(resv, NULL);
		ret = -dma_resv_reserve_fences(resv, n);
		if (ret == 0) {
			dma_fence_array_for_each(leaf, i, f)
				dma_resv_add_fence(resv, leaf,
				    (flags & GLUE_SYNC_WRITE) != 0 ?
				    DMA_RESV_USAGE_WRITE : DMA_RESV_USAGE_READ);
		}
		dma_resv_unlock(resv);
	}
	dma_fence_put(f);
	FRELE(fp, curproc);
	return (ret);
}

/*
 * poll(2) state of one slot, made by the first poll that has to wait and
 * freed at the slot's last close.  arm[0] waits for the fence POLLIN waits
 * for (a writer of the BO, or a sync_file's fence), arm[1] for POLLOUT's
 * (any access).  One fence is armed per direction, the first unsignalled
 * one: when it signals the pollers poll again and arm the next, as Linux's
 * dma_buf_poll.  glue_poll_mtx guards the table and every arm's f.
 */
struct glue_poll;
struct glue_poll_arm {
	struct dma_fence_cb	cb;
	struct dma_fence	*f;	/* armed and referenced, or NULL */
	struct glue_poll	*p;
};
struct glue_poll {
	pollhead_t		ph;
	struct task		task;	/* the pollwakeup, on systq */
	struct glue_poll_arm	arm[2];
};
static struct mutex glue_poll_mtx = MUTEX_INITIALIZER(IPL_NONE);
static struct glue_poll *glue_polls[DMABUF_IL_SLOTS];

/*
 * An armed fence signalled, in the signaller's context with the fence's
 * lock held.  The pollwakeup runs from systq instead: it may block on a
 * poller's pollcache lock, and a poller holds that lock while chpoll takes
 * this fence's lock to arm it.
 */
static void
glue_poll_cb(struct dma_fence *f, struct dma_fence_cb *cb)
{
	struct glue_poll_arm *a = container_of(cb, struct glue_poll_arm, cb);

	(void) f;
	(void) task_add(systq, &a->p->task);
}

/* systq: drop the arms that fired, then wake every poller to poll again. */
static void
glue_poll_task(void *arg)
{
	struct glue_poll *p = arg;
	struct dma_fence *done[2] = { NULL, NULL };
	int i;

	mtx_enter(&glue_poll_mtx);
	for (i = 0; i < 2; i++) {
		if (p->arm[i].f != NULL && dma_fence_is_signaled(p->arm[i].f)) {
			done[i] = p->arm[i].f;
			p->arm[i].f = NULL;
		}
	}
	mtx_leave(&glue_poll_mtx);
	for (i = 0; i < 2; i++)
		dma_fence_put(done[i]);
	pollwakeup(&p->ph, POLLIN | POLLRDNORM | POLLOUT | POLLWRNORM);
}

static struct glue_poll *
glue_poll_get(uint32_t slot)
{
	struct glue_poll *p;

	mtx_enter(&glue_poll_mtx);
	if ((p = glue_polls[slot]) == NULL) {
		p = kzalloc(sizeof (*p), GFP_KERNEL);
		task_set(&p->task, glue_poll_task, p);
		p->arm[0].p = p->arm[1].p = p;
		glue_polls[slot] = p;
	}
	mtx_leave(&glue_poll_mtx);
	return (p);
}

/*
 * The slot's last close: no fd is left to poll it.  Disarm under the lock
 * (glue_poll_task may be dropping a fired arm's fence), wait for a wakeup a
 * callback already queued, and free.  A removed callback can't fire, and
 * one that had fired queued its task before the removal took the fence's
 * lock, so after the barrier the arms still set are this function's.
 */
static void
glue_poll_free(uint32_t slot)
{
	struct glue_poll *p = NULL;
	int i;

	mtx_enter(&glue_poll_mtx);
	if (slot < DMABUF_IL_SLOTS) {
		p = glue_polls[slot];
		glue_polls[slot] = NULL;
	}
	for (i = 0; p != NULL && i < 2; i++) {
		if (p->arm[i].f != NULL)
			(void) dma_fence_remove_callback(p->arm[i].f,
			    &p->arm[i].cb);
	}
	mtx_leave(&glue_poll_mtx);
	if (p == NULL)
		return;
	taskq_barrier(systq);
	for (i = 0; i < 2; i++)
		dma_fence_put(p->arm[i].f);
	pollhead_clean(&p->ph);
	kfree(p);
}

/* The first unsignalled fence a poll of resv for usage waits on, or NULL. */
static struct dma_fence *
glue_resv_busy(struct dma_resv *resv, enum dma_resv_usage usage)
{
	struct dma_resv_iter it;
	struct dma_fence *f, *busy = NULL;

	dma_resv_iter_begin(&it, resv, usage);
	dma_resv_for_each_fence_unlocked(&it, f) {
		busy = dma_fence_get(f);	/* the walk skips signalled ones */
		break;
	}
	dma_resv_iter_end(&it);
	return (busy);
}

/*
 * chpoll(9E) of a DMABUF-kind minor.  A dma-buf is readable (POLLIN) once
 * its writers are done and writable (POLLOUT) once every access is, as
 * Linux's dma_buf_poll; a sync_file is readable once its fence signalled
 * and never writable, as Linux's sync_file_poll.
 */
int
nouveau_glue_dmabuf_chpoll(uint32_t slot, short events, int anyyet,
    short *reventsp, struct pollhead **phpp)
{
	const short ev[2] = { POLLIN | POLLRDNORM, POLLOUT | POLLWRNORM };
	struct dma_fence *busy[2] = { NULL, NULL };
	struct file *fp = obsd_file_get(slot);
	struct nouveau_bo *nvbo;
	struct sync_file *sf;
	struct glue_poll *p;
	short rev = 0, can = ev[0] | ev[1];
	int i;

	if (fp == NULL)
		return (ENXIO);
	if (fp->f_type == DTYPE_SYNC) {
		sf = fp->f_data;
		can = ev[0];
		if ((events & ev[0]) != 0 && !dma_fence_is_signaled(sf->fence))
			busy[0] = dma_fence_get(sf->fence);
	} else {
		FRELE(fp, curproc);
		if ((nvbo = glue_dmabuf_bo(slot, &fp)) == NULL)
			return (ENXIO);
		if ((events & ev[0]) != 0)
			busy[0] = glue_resv_busy(nvbo->bo.base.resv,
			    DMA_RESV_USAGE_WRITE);
		if ((events & ev[1]) != 0)
			busy[1] = glue_resv_busy(nvbo->bo.base.resv,
			    DMA_RESV_USAGE_READ);
	}
	for (i = 0; i < 2; i++) {
		if (busy[i] == NULL)
			rev |= events & ev[i] & can;
	}
	if ((rev == 0 && !anyyet) || (events & POLLET) != 0) {
		p = glue_poll_get(slot);
		*phpp = &p->ph;
		mtx_enter(&glue_poll_mtx);
		for (i = 0; i < 2; i++) {
			if (busy[i] == NULL || p->arm[i].f != NULL)
				continue;
			p->arm[i].f = busy[i];
			busy[i] = NULL;
			if (dma_fence_add_callback(p->arm[i].f, &p->arm[i].cb,
			    glue_poll_cb) != 0) {
				busy[i] = p->arm[i].f;	/* signalled since */
				p->arm[i].f = NULL;
				rev |= events & ev[i] & can;
			}
		}
		mtx_leave(&glue_poll_mtx);
	}
	for (i = 0; i < 2; i++)
		dma_fence_put(busy[i]);
	FRELE(fp, curproc);
	*reventsp = rev;
	return (0);
}
