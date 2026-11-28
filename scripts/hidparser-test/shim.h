/*
 * shim.h -- just enough of the kernel for illumos-gate's hidparser.c to build
 * and run as a userland program (hph.c).  It replaces the USBA and DDI headers
 * hidparser.c includes, maps kmem to calloc/free, and prints the parser's
 * L0-L2 messages to stderr when HPH_VERBOSE is set.
 */
#pragma once
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stddef.h>

#ifdef __sun
#include <sys/types.h>	/* uint_t, uchar_t, ushort_t, boolean_t */
#else
typedef unsigned int uint_t;
typedef unsigned char uchar_t;
typedef unsigned short ushort_t;
typedef enum { B_FALSE = 0, B_TRUE = 1 } boolean_t;
#endif
typedef void *usb_log_handle_t;

#define	KM_SLEEP		0
#define	kmem_zalloc(n, f)	calloc(1, (n))
#define	kmem_free(p, n)		free(p)
#define	bcopy(s, d, n)		memmove((d), (s), (n))
#define	bzero(p, n)		memset((p), 0, (n))
#define	_NOTE(x)

extern int hph_verbose;
#define	USB_LOG_L1		1
#define	USB_LOG_L4		4
#define	USB_DPRINTF_L4(m, h, ...)	((void)0)
#define	USB_DPRINTF_L3(m, h, ...)	((void)0)
#define	USB_DPRINTF_L2(m, h, ...)	(hph_verbose ? (fprintf(stderr, \
	"hidparser: " __VA_ARGS__), fputc('\n', stderr)) : 0)
#define	USB_DPRINTF_L1	USB_DPRINTF_L2
#define	usb_alloc_log_hdl(a, b, c, d, e, f)	NULL
#define	usb_free_log_hdl(h)

/* the module linkage hidparser.c declares, inert here */
struct mod_ops { int unused; };
struct modlmisc { struct mod_ops *ops; char *name; };
struct modlinkage { int rev; void *l1; void *l2; };
struct modinfo { int unused; };
#define	MODREV_1		1
#define	mod_install(x)		0
#define	mod_remove(x)		0
#define	mod_info(a, b)		0
#define	_init			hph_init
#define	_fini			hph_fini
#define	_info			hph_info
