/* SPDX-License-Identifier: MIT */
/* Userland stand-in for <linux/slab.h> (test_maple.c). */
#ifndef _TEST_LINUX_SLAB_H
#define _TEST_LINUX_SLAB_H
#include <stdlib.h>
#define GFP_KERNEL	0
#define kzalloc(n, gfp)	((void)(gfp), calloc(1, (n)))
#define kfree(p)	free(p)
#endif
