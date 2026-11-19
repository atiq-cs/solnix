/* SPDX-License-Identifier: MIT */
/*
 * <linux/interrupt.h> for nouveau on illumos: OpenBSD's header, with its
 * no-op request_irq()/free_irq() replaced by DDI interrupts (port/nv_illumos.c).
 * nvkm_intr_install() is the only caller.  MIT (src/drm-port).
 */
#ifndef _NVK3_LINUX_INTERRUPT_H
#define _NVK3_LINUX_INTERRUPT_H
#include_next <linux/interrupt.h>
#undef request_irq
extern int nouveau_request_irq(unsigned int, irq_handler_t, unsigned long, const char *, void *);
extern void nouveau_free_irq(unsigned int, void *);
#define request_irq(irq, h, flags, name, arg)	nouveau_request_irq((irq), (h), (flags), (name), (arg))
#define free_irq(irq, arg)			nouveau_free_irq((irq), (arg))
#endif
