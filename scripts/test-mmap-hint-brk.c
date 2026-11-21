/*
 * test-mmap-hint-brk.c: a hinted mmap below the heap must not take the address space the heap grows into.
 *
 * Grow the brk heap, reserve 512 MB PROT_NONE with a hint below the heap (V8 reserves its code range this way),
 * then grow the heap again.  Exit 0 if the second brk works, 1 if it fails, 2 on a setup error.
 * Regression check for scripts/patches/0021-mmap-hint-stock-choose-addr.patch (found by lap4, 2026-11-21).
 */
#include <stdio.h>
#include <unistd.h>
#include <sys/mman.h>

int
main(void)
{
	char *b0 = sbrk(0);

	/* Step 1: a small heap, so the hint below sits under both the text and the heap. */
	if (sbrk(1 << 20) == (void *)-1) {
		perror("sbrk 1 MB");
		return (2);
	}
	char *b1 = sbrk(0);

	/* Step 2: the hinted reservation; the hint itself is taken (the text is there), so the kernel must pick. */
	void *m = mmap((void *)0x401000, 512UL << 20, PROT_NONE,
	    MAP_PRIVATE | MAP_NORESERVE | MAP_ANON, -1, 0);
	if (m == MAP_FAILED) {
		perror("mmap 512 MB");
		return (2);
	}
	printf("brk %p..%p, mmap(hint 0x401000) = %p%s\n", (void *)b0, (void *)b1, m,
	    (char *)m == b1 ? " (at the brk end)" : "");

	/* Step 3: the heap must still grow. */
	if (sbrk(1 << 16) == (void *)-1) {
		printf("FAIL: brk cannot grow after the hinted mmap\n");
		return (1);
	}
	printf("PASS: brk still grows\n");
	return (0);
}
