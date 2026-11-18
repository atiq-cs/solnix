/* SPDX-License-Identifier: MIT */
/*
 * <linux/maple_tree.h> for nouveau on illumos: the part of the maple tree API
 * nouveau_uvmm.c uses for its VM_BIND region map (one tree per VM, ranges of
 * GPU virtual address, lock held by the caller).  Declarations only: the
 * bodies (N3, on an rb-tree of ranges) are in the gate's unresolved list.
 */
#ifndef _NVK1_LINUX_MAPLE_TREE_H
#define _NVK1_LINUX_MAPLE_TREE_H
#include <linux/types.h>
#define MT_FLAGS_LOCK_EXTERN	0x300

struct maple_tree {
	void		*ma_root;
	unsigned int	ma_flags;
	void		*ma_external_lock;
};

struct ma_state {
	struct maple_tree *tree;
	unsigned long	index;
	unsigned long	last;
	void		*node;
};

#define MA_STATE(name, mt, first, end)	\
	struct ma_state name = { .tree = (mt), .index = (first), .last = (end), .node = NULL }

extern void mt_init_flags(struct maple_tree *, unsigned int);
#define mt_set_external_lock(mt, lock)	((mt)->ma_external_lock = (lock))
extern bool mtree_empty(const struct maple_tree *);
extern void *mas_walk(struct ma_state *);
extern void *mas_find(struct ma_state *, unsigned long);
extern void *mas_erase(struct ma_state *);
extern int mas_store_gfp(struct ma_state *, void *, gfp_t);
#define mas_for_each(mas, entry, max)	\
	while (((entry) = mas_find((mas), (max))) != NULL)
#endif
