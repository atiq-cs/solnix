/*
 * libdrm-devnum-test.c -- ./libdrm-devfix.nix runs this against its patched xf86drm.c (the world-wave libdrm fix,
 * wip/nvbe1-libdrm, runs the same test from graphics/).
 *
 * xf86drm.c includes sys/mkdev.h and then sys/sysmacros.h, whose SVR3 major() and minor() (a 16-bit dev_t: minor()
 * keeps 8 bits) replace mkdev.h's.  libdrm-2.4.120-illumos-devnum.patch puts the SVR4 functions back.  The build
 * copies the patched xf86drm.c's lines from "#undef major" to its makedev define into devnum.h, so this test
 * includes the patch's own text, after the same two headers in the same order, and decodes the dev_t of a solnix
 * DRM node with a non-zero instance field: major 363, minor 0x100 (card1: instance 1, kind 0), as the kernel's
 * makedevice() builds it.  DEVNUM_NEG leaves devnum.h out: today's macros must then read instance 0, or this test
 * cannot tell the fix from the bug.
 */
#include <stdio.h>
#include <sys/types.h>
#include <sys/mkdev.h>
#include <sys/sysmacros.h>
#ifndef DEVNUM_NEG
#include "devnum.h"
#endif

int
main(void)
{
	dev_t d = ((dev_t)363 << 32) | 0x100;
	unsigned int inst = (minor(d) >> 8) & 0xff;

	printf("major %u minor 0x%x instance %u\n", (unsigned int)major(d), (unsigned int)minor(d), inst);
#ifdef DEVNUM_NEG
	return (inst == 0 ? 0 : 1);
#else
	return (major(d) == 363 && minor(d) == 0x100 && inst == 1 ? 0 : 1);
#endif
}
