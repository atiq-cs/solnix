/* SPDX-License-Identifier: MIT */
/*
 * nv_maple.c -- the maple tree calls nouveau_uvmm.c makes for its VM_BIND
 * region map (port/include/linux/maple_tree.h), on a sorted list of ranges.
 *
 * The tree maps disjoint ranges [start, last] of GPU virtual address to one
 * entry each.  The caller holds the tree's external lock (uvmm->mutex) around
 * every call, as with Linux's MT_FLAGS_LOCK_EXTERN, so there is no lock here.
 *
 * shortcut: a sorted singly-linked list, O(n) per call; a VM has a handful of
 * sparse regions.  Move to an AVL tree if region counts grow into the
 * thousands.
 */
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/maple_tree.h>

struct nv_mt_node {
	struct nv_mt_node	*next;
	unsigned long		start, last;
	void			*entry;
};

/* mas->node after a walk or find: the next mas_find continues past mas->last. */
#define NV_MAS_ACTIVE	((void *)1)

void
mt_init_flags(struct maple_tree *mt, unsigned int flags)
{
	mt->ma_root = NULL;
	mt->ma_flags = flags;
	mt->ma_external_lock = NULL;
}

bool
mtree_empty(const struct maple_tree *mt)
{
	return (mt->ma_root == NULL);
}

/*
 * The entry whose range holds mas->index, with mas->index/last set to that
 * range.  With no such entry, NULL, and mas->index/last set to the empty gap
 * around the index (nouveau_uvma_region_insert checks the gap's end).
 */
void *
mas_walk(struct ma_state *mas)
{
	struct nv_mt_node *n, *prev = NULL;

	for (n = mas->tree->ma_root; n != NULL; prev = n, n = n->next) {
		if (n->last < mas->index)
			continue;
		if (n->start <= mas->index) {
			mas->index = n->start;
			mas->last = n->last;
			mas->node = NV_MAS_ACTIVE;
			return (n->entry);
		}
		break;
	}
	mas->index = (prev != NULL) ? prev->last + 1 : 0;
	mas->last = (n != NULL) ? n->start - 1 : ULONG_MAX;
	mas->node = NV_MAS_ACTIVE;
	return (NULL);
}

/*
 * The first call finds the first entry whose range ends at or after
 * mas->index; later calls find the first entry after the previous one.
 * NULL once the next range starts past max.
 */
void *
mas_find(struct ma_state *mas, unsigned long max)
{
	struct nv_mt_node *n;
	bool more = mas->node == NV_MAS_ACTIVE;

	if (more && mas->last == ULONG_MAX)
		return (NULL);
	for (n = mas->tree->ma_root; n != NULL; n = n->next) {
		if (more ? n->start > mas->last : n->last >= mas->index)
			break;
	}
	if (n == NULL || n->start > max)
		return (NULL);
	mas->index = n->start;
	mas->last = n->last;
	mas->node = NV_MAS_ACTIVE;
	return (n->entry);
}

/* Remove the entry whose range holds mas->index; return it (NULL: none). */
void *
mas_erase(struct ma_state *mas)
{
	struct nv_mt_node **np, *n;
	void *entry;

	for (np = (struct nv_mt_node **)&mas->tree->ma_root; (n = *np) != NULL;
	    np = &n->next) {
		if (n->start <= mas->index && mas->index <= n->last)
			break;
	}
	if (n == NULL)
		return (NULL);
	*np = n->next;
	entry = n->entry;
	mas->index = n->start;
	mas->last = n->last;
	mas->node = NV_MAS_ACTIVE;
	kfree(n);
	return (entry);
}

/*
 * Map [mas->index, mas->last] to entry.  The range must be empty: nouveau
 * stores only into a gap mas_walk found.  -EEXIST if it overlaps an entry,
 * -EINVAL for a NULL entry or a reversed range, -ENOMEM.
 */
int
mas_store_gfp(struct ma_state *mas, void *entry, gfp_t gfp)
{
	struct nv_mt_node **np, *n, *new;

	if (entry == NULL || mas->index > mas->last)
		return (-EINVAL);
	for (np = (struct nv_mt_node **)&mas->tree->ma_root; (n = *np) != NULL;
	    np = &n->next) {
		if (n->last < mas->index)
			continue;
		if (n->start <= mas->last)
			return (-EEXIST);
		break;
	}
	new = kzalloc(sizeof (*new), gfp);
	if (new == NULL)
		return (-ENOMEM);
	new->start = mas->index;
	new->last = mas->last;
	new->entry = entry;
	new->next = n;
	*np = new;
	return (0);
}

/* Free every node; the entries belong to the caller. */
void
__mt_destroy(struct maple_tree *mt)
{
	struct nv_mt_node *n, *next;

	for (n = mt->ma_root; n != NULL; n = next) {
		next = n->next;
		kfree(n);
	}
	mt->ma_root = NULL;
}
