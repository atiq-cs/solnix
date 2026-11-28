/*
 * test-forbidnullmap-pie.c: a position-independent executable must grow its brk heap under security-flags
 * FORBIDNULLMAP.  Built as a PIE by scripts/test-forbidnullmap-pie.sh.
 *
 * Print sbrk(0) and a 100 KB malloc (past the first page, so brk must grow), then exit 0 if malloc worked, 1 if not.
 */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

int
main(void)
{
	void *start = sbrk(0);
	void *p = malloc(100000);

	(void) printf("sbrk(0)=%p malloc=%p\n", start, p);
	return (p == NULL);
}
