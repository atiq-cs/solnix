/* SPDX-License-Identifier: MIT */
/*
 * test_maple.c -- userland test of port/nv_maple.c, the maple tree calls
 * nouveau_uvmm.c makes, driven the way nouveau_uvmm.c drives them:
 * region insert (walk, gap check, store), find-first in a range, remove,
 * and the fini loop (mas_for_each + mas_erase).
 *
 *   cc -Iinclude -I../include -o test_maple test_maple.c ../nv_maple.c && ./test_maple
 *
 * Exits 0 and prints "maple: PASS", or names the first failed check.
 */
#include <stdio.h>
#include <linux/types.h>
#include <linux/slab.h>
#include <linux/maple_tree.h>

static int fails;

#define CHECK(c) do { if (!(c)) { printf("FAIL line %d: %s\n", __LINE__, #c); fails++; } } while (0)

/* nouveau_uvma_region_insert(): 0 or -EEXIST. */
static int
insert(struct maple_tree *mt, unsigned long addr, unsigned long range, void *reg)
{
	unsigned long last = addr + range - 1;
	MA_STATE(mas, mt, addr, addr);

	if (mas_walk(&mas))
		return (-EEXIST);
	if (mas.last < last)
		return (-EEXIST);
	mas.index = addr;
	mas.last = last;
	return (mas_store_gfp(&mas, reg, GFP_KERNEL));
}

/* nouveau_uvma_region_find_first(). */
static void *
find_first(struct maple_tree *mt, unsigned long addr, unsigned long range)
{
	MA_STATE(mas, mt, addr, 0);

	return (mas_find(&mas, addr + range - 1));
}

int
main(void)
{
	struct maple_tree mt;
	int a, b, c, n = 0;
	void *e;

	mt_init_flags(&mt, MT_FLAGS_LOCK_EXTERN);
	CHECK(mtree_empty(&mt));
	CHECK(insert(&mt, 0x2000, 0x1000, &b) == 0);
	CHECK(insert(&mt, 0x0000, 0x1000, &a) == 0);
	CHECK(insert(&mt, 0x8000, 0x1000, &c) == 0);
	/* overlaps: inside, across the end of a gap, across the start of a region */
	CHECK(insert(&mt, 0x2800, 0x100, &a) == -EEXIST);
	CHECK(insert(&mt, 0x1000, 0x1001, &a) == -EEXIST);
	CHECK(insert(&mt, 0x7fff, 0x2, &a) == -EEXIST);
	/* the gap between two regions takes exactly its size */
	CHECK(insert(&mt, 0x3000, 0x5000, &a) == 0);
	{
		MA_STATE(m, &mt, 0x3000, 0);
		CHECK(mas_erase(&m) == &a);
	}
	CHECK(!mtree_empty(&mt));
	/* find-first: a region overlapping the range, or none */
	CHECK(find_first(&mt, 0x0800, 0x2000) == &a);
	CHECK(find_first(&mt, 0x1000, 0x1000) == NULL);
	CHECK(find_first(&mt, 0x1000, 0x1001) == &b);
	CHECK(find_first(&mt, 0x9000, 0x1000) == NULL);
	/* walk in a gap reports the gap's bounds (the insert's end check reads them) */
	{
		MA_STATE(m, &mt, 0x1234, 0x1234);
		CHECK(mas_walk(&m) == NULL && m.index == 0x1000 && m.last == 0x1fff);
	}
	/* store refuses a range that ends on a region's first byte, without a walk */
	{
		MA_STATE(m, &mt, 0x1000, 0x2000);
		CHECK(mas_store_gfp(&m, &c, GFP_KERNEL) == -EEXIST);
	}
	/* walk inside a region reports the region's bounds */
	{
		MA_STATE(m, &mt, 0x2abc, 0x2abc);
		CHECK(mas_walk(&m) == &b && m.index == 0x2000 && m.last == 0x2fff);
	}
	/* remove (nouveau_uvma_region_remove) */
	{
		MA_STATE(m, &mt, 0x2000, 0);
		CHECK(mas_erase(&m) == &b);
		CHECK(find_first(&mt, 0x2000, 0x1000) == NULL);
	}
	/* the fini loop visits every remaining region once, in order */
	{
		MA_STATE(m, &mt, 0, 0);
		void *want[] = { &a, &c };

		mas_for_each(&m, e, ULONG_MAX) {
			CHECK(n < 2 && e == want[n]);
			CHECK(mas_erase(&m) == e);
			n++;
		}
	}
	CHECK(n == 2);
	CHECK(mtree_empty(&mt));
	CHECK(mas_store_gfp(&(struct ma_state){ .tree = &mt, .index = 5, .last = 4 }, &a, 0) == -EINVAL);
	CHECK(insert(&mt, ULONG_MAX - 0xfff, 0x1000, &a) == 0);
	__mt_destroy(&mt);
	CHECK(mtree_empty(&mt));
	if (fails == 0)
		printf("maple: PASS\n");
	return (fails != 0);
}
