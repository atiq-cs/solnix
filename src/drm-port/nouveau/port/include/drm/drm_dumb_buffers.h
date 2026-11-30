/* SPDX-License-Identifier: MIT */
/*
 * <drm/drm_dumb_buffers.h> for nouveau: Linux 7.0's drm_mode_size_dumb(),
 * which OpenBSD's drm core (at Linux 6.18.55) lacks.  It sets args->pitch to
 * the minimum pitch of the colour mode's format (or width times bytes per
 * pixel for a bpp with no format), rounded up to hw_pitch_align, and
 * args->size to pitch times height, rounded up to hw_size_align (a page if
 * 0).  It fails with -EINVAL on a zero or overflowing result, as Linux's does.
 * MIT (src/drm-port).
 */
#ifndef _NVRB3_DRM_DUMB_BUFFERS_H
#define _NVRB3_DRM_DUMB_BUFFERS_H
#include <drm/drm_fourcc.h>
#include <drm/drm_mode.h>

static inline int
drm_mode_size_dumb(struct drm_device *dev, struct drm_mode_create_dumb *args,
    unsigned long hw_pitch_align, unsigned long hw_size_align)
{
	const struct drm_format_info *info;
	uint64_t pitch = 0;
	uint32_t fourcc, size;

	/* The pitch: from the colour mode's format, else from bpp alone. */
	fourcc = drm_driver_color_mode_format(dev, args->bpp);
	if (fourcc != DRM_FORMAT_INVALID) {
		if ((info = drm_format_info(fourcc)) == NULL)
			return (-EINVAL);
		pitch = drm_format_info_min_pitch(info, 0, args->width);
	} else if (args->bpp != 0) {
		pitch = (uint64_t)args->width * DIV_ROUND_UP(args->bpp, 8);
	}
	if (pitch == 0 || pitch > U32_MAX)
		return (-EINVAL);
	if (hw_pitch_align != 0)
		pitch = roundup(pitch, hw_pitch_align);
	if (pitch > U32_MAX)
		return (-EINVAL);

	/* The size: pitch times height, aligned to whole pages at least. */
	if (hw_size_align == 0)
		hw_size_align = PAGE_SIZE;
	else if (!IS_ALIGNED(hw_size_align, PAGE_SIZE))
		return (-EINVAL);
	if (check_mul_overflow(args->height, (uint32_t)pitch, &size))
		return (-EINVAL);
	size = ALIGN(size, hw_size_align);
	if (size == 0)
		return (-EINVAL);

	args->pitch = pitch;
	args->size = size;
	return (0);
}
#endif
