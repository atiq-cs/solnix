/* SPDX-License-Identifier: MIT */
/*
 * <linux/list.h> for nouveau: list_rotate_left() (the first entry moves to
 * the tail), which nv50's fifo uses to round-robin channels.
 */
#ifndef _NVK2_LINUX_LIST_H
#define _NVK2_LINUX_LIST_H
#include_next <linux/list.h>

static inline void
list_rotate_left(struct list_head *head)
{
	if (!list_empty(head))
		list_move_tail(head->next, head);
}
#endif
