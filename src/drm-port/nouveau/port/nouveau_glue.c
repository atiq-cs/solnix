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
