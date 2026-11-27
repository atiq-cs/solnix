/*
 * test-segvn-reserve.c: a large PROT_NONE MAP_NORESERVE reservation must not cost kernel memory in proportion to
 * its size when part of it is opened up, when its protection changes as a whole, or when /proc reads its map.
 *
 * This is the shape of V8's 1.28 TB pointer cage.  The kernel memory is read from kstats: kmem_oversize's
 * mem_inuse (a vpage array for the whole segment, 2 bytes per page) and kmem_alloc_4096's buf_inuse (an anon_map
 * second-level chunk per 512 pages).  A case FAILs if it grows by more than 1/8 of what a whole-segment vpage
 * array or a fully populated chunk array would take.  A last case checks that protections and data stay right
 * while random mprotect()s cut a reservation into pieces, in the process and in a forked child.
 *
 * usage: test-segvn-reserve [GB]  (default 1311, V8's cage).  Exit 0 if every case PASSes, 1 if one FAILs, 2 on a
 * setup error.  Regression check for scripts/patches/0028-segvn-peek-anon-slots.patch and
 * scripts/patches/0029-segvn-setprot-split-large-segment.patch (found by lap12, 2026-11-26).
 */
#include <fcntl.h>
#include <kstat.h>
#include <procfs.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/wait.h>

#define	GB		(1UL << 30)
#define	PG		4096UL
#define	FLAGS		(MAP_PRIVATE | MAP_ANON | MAP_NORESERVE)
#define	STRESS_SIZE	(16 * GB)
#define	STRESS_OPS	3000

static kstat_ctl_t *kc;
static int failed;

/* Read one named kstat value; exit 2 if it cannot be read. */
static uint64_t
kval(const char *mod, const char *name, const char *stat)
{
	kstat_t *ksp;
	kstat_named_t *kn;

	if (kstat_chain_update(kc) == -1 || (ksp = kstat_lookup(kc, (char *)mod, -1, (char *)name)) == NULL ||
	    kstat_read(kc, ksp, NULL) == -1 || (kn = kstat_data_lookup(ksp, (char *)stat)) == NULL) {
		fprintf(stderr, "cannot read kstat %s:%s:%s\n", mod, name, stat);
		exit(2);
	}
	return (kn->data_type == KSTAT_DATA_UINT64 ? kn->value.ui64 : kn->value.ul);
}

static uint64_t
oversize(void)
{
	return (kval("vmem", "kmem_oversize", "mem_inuse"));
}

static uint64_t
chunks(void)
{
	return (kval("unix", "kmem_alloc_4096", "buf_inuse"));
}

/* Report a case: it grew by delta (bytes or buffers); the unfixed kernel grows by full, the limit is full / 8. */
static void
verdict(const char *what, int64_t delta, uint64_t full, const char *unit)
{
	int ok = delta < (int64_t)(full / 8);

	printf("%s: %s: +%lld %s (a whole-segment cost is %llu)\n", ok ? "PASS" : "FAIL", what,
	    (long long)delta, unit, (unsigned long long)full);
	failed |= !ok;
}

static char *
reserve(size_t size, int prot)
{
	char *p = mmap(NULL, size, prot, FLAGS, -1, 0);

	if (p == MAP_FAILED) {
		perror("mmap");
		exit(2);
	}
	return (p);
}

static void
xprotect(char *p, size_t len, int prot)
{
	if (mprotect(p, len, prot) != 0) {
		perror("mprotect");
		exit(2);
	}
}

/* Read a /proc/self file to the end, as pmap(1) does; return its size. */
static size_t
slurp(const char *path)
{
	static char buf[1 << 16];
	size_t total = 0;
	ssize_t n;
	int fd = open(path, O_RDONLY);

	if (fd < 0) {
		perror(path);
		exit(2);
	}
	while ((n = read(fd, buf, sizeof (buf))) > 0)
		total += n;
	(void) close(fd);
	return (total);
}

/*
 * A snapshot of /proc/self/rmap, the reserved view, so reading it does not walk the pages' residency.  protat()
 * looks a page up in the last snapshot: its protection, or -1 if it is not mapped.
 */
static prmap_t map[1 << 16];
static size_t nmap;

static void
snap(void)
{
	int fd = open("/proc/self/rmap", O_RDONLY);
	ssize_t n = fd < 0 ? -1 : read(fd, map, sizeof (map));

	if (n < 0 || n == (ssize_t)sizeof (map)) {
		fprintf(stderr, "cannot read /proc/self/rmap (%zd bytes)\n", n);
		exit(2);
	}
	(void) close(fd);
	nmap = n / sizeof (prmap_t);
}

static int
protat(const char *a)
{
	for (size_t i = 0; i < nmap; i++) {
		if ((uintptr_t)a >= map[i].pr_vaddr && (uintptr_t)a < map[i].pr_vaddr + map[i].pr_size) {
			return (((map[i].pr_mflags & MA_READ) ? PROT_READ : 0) |
			    ((map[i].pr_mflags & MA_WRITE) ? PROT_WRITE : 0));
		}
	}
	return (-1);
}

static void
expect_prot(const char *what, const char *a, int prot)
{
	int got;

	snap();
	got = protat(a);

	if (got != prot) {
		printf("FAIL: %s: protection %d, expected %d\n", what, got, prot);
		failed = 1;
	}
}

/*
 * The cage: reserve size bytes PROT_NONE, open up and write one page in the middle (the vpage case), then change
 * the protection of the whole range twice (the anon chunk case), checking the protections /proc reports.
 */
static void
cage(size_t size)
{
	size_t pages = size / PG;
	char *p = reserve(size, PROT_NONE);
	char *mid = p + (size / 2 & ~(PG - 1));
	uint64_t o0 = oversize(), c0;

	xprotect(mid, PG, PROT_READ | PROT_WRITE);
	mid[0] = 42;
	verdict("one page opened in the reservation (vpages)", (int64_t)(oversize() - o0), pages * 2, "bytes");
	expect_prot("the opened page", mid, PROT_READ | PROT_WRITE);
	expect_prot("the page after it", mid + PG, PROT_NONE);
	expect_prot("the first page", p, PROT_NONE);

	c0 = chunks();
	xprotect(p, size, PROT_NONE);
	xprotect(p, size, PROT_READ);
	verdict("whole-range mprotect twice (anon chunks)", (int64_t)(chunks() - c0), pages / 512, "bufs");
	expect_prot("the last page after PROT_READ", p + size - PG, PROT_READ);
	if (mid[0] != 42) {
		printf("FAIL: the opened page lost its data\n");
		failed = 1;
	}
	(void) munmap(p, size);
}

/*
 * A writable reservation with one page written (so it has an anon_map): reading its map as pmap(1) and pmap -x do,
 * msync(), and an mprotect() that walks its pages must not fill in the anon_map.
 */
static void
readers(size_t size)
{
	size_t pages = size / PG;
	char *p = reserve(size, PROT_READ | PROT_WRITE);
	uint64_t c0;

	p[size / 2] = 1;
	c0 = chunks();
	(void) slurp("/proc/self/map");
	(void) slurp("/proc/self/xmap");
	verdict("/proc/self/map + xmap read (anon chunks)", (int64_t)(chunks() - c0), pages / 512, "bufs");
	(void) munmap(p, size);

	p = reserve(size, PROT_READ | PROT_WRITE);
	p[size / 2] = 1;
	c0 = chunks();
	if (msync(p, size, MS_ASYNC) != 0) {
		perror("msync");
		exit(2);
	}
	verdict("msync of the whole range (anon chunks)", (int64_t)(chunks() - c0), pages / 512, "bufs");
	(void) munmap(p, size);

	/* madvise() of one page gives the whole segment vpages, so the mprotect() after it walks every page. */
	p = reserve(size, PROT_READ | PROT_WRITE);
	p[size / 2] = 1;
	if (madvise(p, PG, MADV_SEQUENTIAL) != 0) {
		perror("madvise");
		exit(2);
	}
	c0 = chunks();
	xprotect(p, size, PROT_READ);
	verdict("mprotect of a segment with vpages (anon chunks)", (int64_t)(chunks() - c0), pages / 512, "bufs");
	(void) munmap(p, size);
}

/* Check every page the stress wrote: its protection, and its marker where it is readable.  0 if all match. */
static int
check_pages(char *p, const unsigned char *prot, const uint32_t *mark, size_t npages, const char *who)
{
	int bad = 0;

	snap();
	for (size_t i = 0; i < npages; i++) {
		if (mark[i] == 0)
			continue;
		if (protat(p + i * PG) != prot[i]) {
			printf("FAIL: %s: page %zu protection %d, expected %d\n", who, i, protat(p + i * PG), prot[i]);
			bad = 1;
		} else if ((prot[i] & PROT_READ) && *(uint32_t *)(p + i * PG) != mark[i]) {
			printf("FAIL: %s: page %zu holds %u, expected %u\n", who, i, *(uint32_t *)(p + i * PG),
			    mark[i]);
			bad = 1;
		}
	}
	return (bad);
}

/*
 * Random mprotect()s, small and larger than the 1 GB split size, over a 16 GB reservation, writing a marker into a
 * page each time a range becomes writable.  Then every written page must have the protection and the marker the
 * shadow arrays say, here and in a forked child (which sees the pieces through fork's copy of the segments).
 */
static void
stress(void)
{
	size_t npages = STRESS_SIZE / PG, touched = 0;
	unsigned char *prot = calloc(npages, 1);
	uint32_t *mark = calloc(npages, sizeof (uint32_t));
	char *p = reserve(STRESS_SIZE, PROT_NONE);
	static const int prots[] = { PROT_NONE, PROT_READ, PROT_READ | PROT_WRITE };
	int status, bad;
	pid_t pid;

	srand48(20261126);
	for (uint32_t op = 1; op <= STRESS_OPS && prot != NULL && mark != NULL; op++) {
		size_t len = (op % 10 == 0) ? (size_t)(lrand48() % (2 * GB / PG)) + 1 : (size_t)(lrand48() % 64) + 1;
		size_t first = (size_t)(lrand48() % npages);
		int pr = prots[lrand48() % 3];

		len = (first + len > npages) ? npages - first : len;
		xprotect(p + first * PG, len * PG, pr);
		memset(prot + first, pr, len);
		if (pr & PROT_WRITE) {
			size_t pg = first + (size_t)(lrand48() % len);

			*(uint32_t *)(p + pg * PG) = op;
			touched += (mark[pg] == 0);
			mark[pg] = op;
		}
	}
	if (prot == NULL || mark == NULL)
		exit(2);
	bad = check_pages(p, prot, mark, npages, "stress");
	if ((pid = fork()) == 0)
		_exit(check_pages(p, prot, mark, npages, "stress, forked child"));
	if (pid < 0 || waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0)
		bad = 1;
	printf("%s: split stress: %d ops, %zu pages written, checked in the process and a forked child\n",
	    bad ? "FAIL" : "PASS", STRESS_OPS, touched);
	failed |= bad;
	(void) munmap(p, STRESS_SIZE);
}

int
main(int argc, char **argv)
{
	size_t size = (argc > 1 ? strtoul(argv[1], NULL, 10) : 1311) * GB;
	uint64_t o0, c0;

	if ((kc = kstat_open()) == NULL) {
		perror("kstat_open");
		return (2);
	}
	o0 = oversize();
	c0 = chunks();
	cage(size);
	readers(size / 4);
	stress();
	printf("after munmap: kmem_oversize %+lld bytes, kmem_alloc_4096 %+lld bufs\n",
	    (long long)(oversize() - o0), (long long)(chunks() - c0));
	return (failed);
}
