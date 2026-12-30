/*
 * mesa-devnum-test.c -- mesa/default.nix's mesa build runs this against its own patched tree.
 *
 * meson defines MAJOR_IN_SYSMACROS on illumos, and sys/sysmacros.h's user-level major() and minor() are the SVR3
 * macros of a 16-bit dev_t.  mesa-26.3.1-illumos-devnum.patch adds src/util/illumos_devnum.h, which puts the SVR4
 * functions back, to every file the build compiles that decodes a dev_t.  This test includes the headers in Mesa's
 * order, then the patched tree's header (the build passes -Isrc), and decodes the dev_t of a solnix render node with
 * a non-zero instance field: major 362, minor 0x180 (renderD129: instance 1, kind 128), as the kernel's makedevice()
 * builds it.  It must read 362:0x180.  DEVNUM_NEG leaves the header out: the SVR3 macros must then read major 1 (the
 * instance byte), or this test cannot tell the fix from the bug.
 */
#include <stdio.h>
#include <sys/types.h>
#include <sys/sysmacros.h>
#ifndef DEVNUM_NEG
#include "util/illumos_devnum.h"
#endif

int
main(void)
{
	dev_t d = ((dev_t)362 << 32) | 0x180;

	printf("major %u minor 0x%x\n", (unsigned int)major(d), (unsigned int)minor(d));
#ifdef DEVNUM_NEG
	return (major(d) == 1 ? 0 : 1);
#else
	return (major(d) == 362 && minor(d) == 0x180 && makedev(362, 0x180) == d ? 0 : 1);
#endif
}
