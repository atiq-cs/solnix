/* SPDX-License-Identifier: MIT */
/*
 * <linux/spinlock.h> for nouveau: the irq variants of the rwlock_t calls.
 * OpenBSD maps rwlock_t onto its spinning struct mutex, raised to IPL_TTY at
 * init, so masking interrupts is part of taking it: these are the same calls
 * OpenBSD's own spin_lock_irqsave() makes.
 */
#ifndef _NVK2_LINUX_SPINLOCK_H
#define _NVK2_LINUX_SPINLOCK_H
#include_next <linux/spinlock.h>

#define write_lock_irq(l)		mtx_enter(l)
#define write_unlock_irq(l)		mtx_leave(l)
#define read_lock_irq(l)		mtx_enter(l)
#define read_unlock_irq(l)		mtx_leave(l)
#define read_lock_irqsave(l, f)		do { (f) = 0; mtx_enter(l); } while (0)
#define read_unlock_irqrestore(l, f)	do { (void)(f); mtx_leave(l); } while (0)
#define write_lock_irqsave(l, f)	do { (f) = 0; mtx_enter(l); } while (0)
#define write_unlock_irqrestore(l, f)	do { (void)(f); mtx_leave(l); } while (0)
#endif
