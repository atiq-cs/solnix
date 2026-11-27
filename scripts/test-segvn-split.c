/*
 * test-segvn-split.c: the safety cases for segvn's split of a large segment on a partial mprotect(2)
 * (scripts/patches/0029-segvn-setprot-split-large-segment.patch) and its look-before-entering anon walks
 * (scripts/patches/0028-segvn-peek-anon-slots.patch).
 *
 * test-segvn-reserve.c measures what a V8-style reservation costs in kernel memory.  This program checks that the
 * paths those patches send through segvn_split_seg() and the anon walks keep the process's memory, protections,
 * swap reservation, and locked-page counts right.  Each case uses a segment larger than the 1 GB split size, so on
 * a patched kernel a partial mprotect() splits it.  Run it on a DEBUG kernel too: that is where the split's and
 * the callers' ASSERTs are compiled in.
 *
 * Cases (the letters follow the segvn2 review's list):
 *   a  swap reservation is back at its baseline after munmap(), reserved and MAP_NORESERVE
 *   b  the one-retry callers: a write through /proc/self/as into a read-only page, and a /proc watchpoint
 *   c  mlock(), then mprotect() inside a split piece; locked pages back at baseline after munlock()
 *   d  a 4 GB sparse file mapped MAP_PRIVATE: partial mprotect(), COW write, then msync(), mincore() and /proc
 *      map/xmap, which must report the file's pages and fill no anon chunks (stock fills the whole array)
 *   e  fork(), then copy-on-write in both parent and child after the split
 *   f  threads faulting pages while another thread runs mprotect(), msync(), MADV_PURGE and /proc map reads
 *   g  the number of segments after 10,000 random partial mprotect()s stays bounded
 *   h  MAP_SHARED anonymous memory: mincore(), msync() and /proc map reads fill no anon chunks (stock fills
 *      the shared anon_map's whole second-level array), and data written by a child is seen
 *
 * usage: test-segvn-split [DIR [SECS]]  (DIR holds case d's sparse file, default /var/tmp; SECS is case f's run
 * time, default 60).  Case c needs proc_lock_memory (root has it) and SKIPs without it.  Exit 0 if every case that
 * ran PASSes, 1 if one FAILs, 2 on a setup error.
 */
#include <errno.h>
#include <stdarg.h>
#include <fcntl.h>
#include <kstat.h>
#include <procfs.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <sys/mman.h>
#include <sys/swap.h>
#include <sys/wait.h>
#include <project.h>

#define	GB		(1UL << 30)
#define	PG		4096UL
#define	NORES		(MAP_PRIVATE | MAP_ANON | MAP_NORESERVE)
#define	RW		(PROT_READ | PROT_WRITE)

static int failed;
static kstat_ctl_t *kc;

/* Print a case's verdict and fold it into the exit status. */
static void
verdict(const char *what, int ok, const char *fmt, ...)
{
	char detail[256] = "";
	va_list ap;

	if (fmt != NULL) {
		va_start(ap, fmt);
		(void) vsnprintf(detail, sizeof (detail), fmt, ap);
		va_end(ap);
	}
	printf("%s: %s%s%s\n", ok ? "PASS" : "FAIL", what, *detail ? ": " : "", detail);
	(void) fflush(stdout);
	failed |= !ok;
}

/* A setup step that must not fail; the case cannot run without it. */
static void
must(int ok, const char *what)
{
	if (!ok) {
		fprintf(stderr, "setup: %s: %s\n", what, strerror(errno));
		exit(2);
	}
}

static char *
xmap(size_t size, int prot, int flags, int fd)
{
	char *p = mmap(NULL, size, prot, flags, fd, 0);

	must(p != MAP_FAILED, "mmap");
	return (p);
}

/* Reserved anonymous memory, in pages, as swap -s reports it (swapctl SC_AINFO ani_resv). */
static long
swap_resv(void)
{
	struct anoninfo ai;

	must(swapctl(SC_AINFO, &ai) != -1, "swapctl SC_AINFO");
	return ((long)ai.ani_resv);
}

/*
 * The reservation once it holds still: two reads 200 ms apart that agree within 8 pages.  Other processes move
 * the system-wide count too (a process that just exited is still releasing its reservation), so the cases below
 * read it settled, allow 64 pages of noise against changes of 24 pages to 1.5M, and try up to three times; a real
 * leak would show in every attempt.
 */
static long
swap_resv_settled(void)
{
	long a = swap_resv(), b;

	for (int i = 0; i < 50; i++) {
		(void) usleep(200000);
		b = swap_resv();
		if (labs(b - a) <= 8)
			return (b);
		a = b;
	}
	return (a);
}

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

/* kmem_alloc_4096 buffers in use: an anon_map second-level chunk (512 slots) is one of them. */
static uint64_t
chunks(void)
{
	return (kval("unix", "kmem_alloc_4096", "buf_inuse"));
}

/* This process's project's locked memory in bytes (the project.max-locked-memory rctl's usage). */
static uint64_t
lockedmem(void)
{
	char name[64];

	(void) snprintf(name, sizeof (name), "lockedmem_project_%d", (int)getprojid());
	return (kval("caps", name, "usage"));
}

/* Read a /proc/self file to the end, as pmap(1) does. */
static void
slurp(const char *path)
{
	static char buf[1 << 16];
	int fd = open(path, O_RDONLY);

	must(fd >= 0, path);
	while (read(fd, buf, sizeof (buf)) > 0)
		continue;
	(void) close(fd);
}

/*
 * The mappings that start in [lo, hi), from /proc/self/rmap (the reserved view: no residency walk).  /proc reports
 * one mapping per run of equal protection within a segment and never merges two segments, so after an mprotect()
 * of the whole range to one protection this is the number of segments.
 */
static prmap_t rmap[1 << 16];

static int
nsegs(const char *lo, const char *hi)
{
	int fd = open("/proc/self/rmap", O_RDONLY);
	ssize_t n = fd < 0 ? -1 : read(fd, rmap, sizeof (rmap));
	int count = 0;

	must(n >= 0 && n < (ssize_t)sizeof (rmap), "read /proc/self/rmap");
	(void) close(fd);
	for (size_t i = 0; i < n / sizeof (prmap_t); i++) {
		if (rmap[i].pr_vaddr >= (uintptr_t)lo && rmap[i].pr_vaddr < (uintptr_t)hi)
			count++;
	}
	return (count);
}

/* The number of segments in [p, p + size): set it all to prot (whole-segment changes, no split), then count. */
static int
segments(char *p, size_t size, int prot)
{
	must(mprotect(p, size, prot) == 0, "mprotect (uniform)");
	return (nsegs(p, p + size));
}

/* The protection /proc/self/rmap reports for addr, or -1 if it is not mapped. */
static int
protat(const char *addr)
{
	int fd = open("/proc/self/rmap", O_RDONLY);
	ssize_t n = fd < 0 ? -1 : read(fd, rmap, sizeof (rmap));

	must(n >= 0 && n < (ssize_t)sizeof (rmap), "read /proc/self/rmap");
	(void) close(fd);
	for (size_t i = 0; i < n / sizeof (prmap_t); i++) {
		if ((uintptr_t)addr >= rmap[i].pr_vaddr && (uintptr_t)addr < rmap[i].pr_vaddr + rmap[i].pr_size) {
			return (((rmap[i].pr_mflags & MA_READ) ? PROT_READ : 0) |
			    ((rmap[i].pr_mflags & MA_WRITE) ? PROT_WRITE : 0));
		}
	}
	return (-1);
}

/*
 * One attempt of case a's reserved variant: a reserved (no MAP_NORESERVE) writable private mapping reserves its
 * whole size at mmap(); partial mprotect()s across the 1 GB boundaries split it, and the split hands each piece its
 * share of the reservation.  After munmap() the reservation must be back at the baseline.  1 if it balanced.
 */
static int
case_a_reserved(char *detail, size_t dlen)
{
	size_t size = 6 * GB;
	long r0 = swap_resv_settled(), r1, r2, r3;
	char *p = xmap(size, RW, MAP_PRIVATE | MAP_ANON, -1);

	r1 = swap_resv_settled();
	must(mprotect(p + GB / 2, 2 * GB, PROT_NONE) == 0, "mprotect");
	must(mprotect(p + 3 * GB + PG, PG, PROT_READ) == 0, "mprotect");
	must(mprotect(p + 5 * GB - PG, 2 * PG, PROT_NONE) == 0, "mprotect");
	must(mprotect(p + GB / 2, 2 * GB, RW) == 0, "mprotect");
	p[0] = 1;
	p[3 * GB] = 2;
	p[size - PG] = 3;
	r2 = swap_resv_settled();
	must(munmap(p, size) == 0, "munmap");
	r3 = swap_resv_settled();
	(void) snprintf(detail, dlen, "baseline %ld, mapped %+ld, after the mprotects %+ld, after munmap %+ld pages",
	    r0, r1 - r0, r2 - r0, r3 - r0);
	return (labs(r3 - r0) <= 64 && labs(r1 - r0 - (long)(size / PG)) <= 64 && labs(r2 - r1) <= 64);
}

/*
 * One attempt of case a's MAP_NORESERVE variant: 24 touched pages reserve 24 pages; a split recounts each piece's
 * reservation with anon_pages(); one more touched page makes 25; munmap() returns to the baseline.
 */
static int
case_a_noreserve(char *detail, size_t dlen)
{
	size_t size = 6 * GB;
	long r0 = swap_resv_settled(), r1, r2, r3;
	char *p = xmap(size, RW, NORES, -1);

	for (size_t off = 0; off < size; off += GB / 4)
		p[off] = 1;
	r1 = swap_resv_settled();
	must(mprotect(p + GB + PG, PG, PROT_READ) == 0, "mprotect");
	must(mprotect(p + 2 * GB, 3 * GB, PROT_NONE) == 0, "mprotect");
	must(mprotect(p + 2 * GB, 3 * GB, RW) == 0, "mprotect");
	p[2 * GB + PG] = 4;
	r2 = swap_resv_settled();
	must(munmap(p, size) == 0, "munmap");
	r3 = swap_resv_settled();
	(void) snprintf(detail, dlen, "baseline %ld, touched %+ld, after the mprotects %+ld, after munmap %+ld pages",
	    r0, r1 - r0, r2 - r0, r3 - r0);
	return (labs(r3 - r0) <= 64 && labs(r1 - r0 - 24) <= 64 && labs(r2 - r0 - 25) <= 64);
}

/* Case a: the swap reservation balances across splits, in up to three attempts of each variant. */
static void
case_a(void)
{
	char d[3][160];
	int i, ok;

	for (i = 0, ok = 0; i < 3 && !ok; i++)
		ok = case_a_reserved(d[i], sizeof (d[i]));
	verdict("a: reserved 6 GB, mprotects across the 1 GB boundaries, munmap: reservation back at baseline", ok,
	    "attempt %d: %s%s%s", i, d[i - 1], i > 1 ? "; attempt 1: " : "", i > 1 ? d[0] : "");
	for (i = 0, ok = 0; i < 3 && !ok; i++)
		ok = case_a_noreserve(d[i], sizeof (d[i]));
	verdict("a: MAP_NORESERVE 6 GB with 24 pages touched, split, munmap: reservation back at baseline", ok,
	    "attempt %d: %s%s%s", i, d[i - 1], i > 1 ? "; attempt 1: " : "", i > 1 ? d[0] : "");
}

static volatile sig_atomic_t watch_hits;
static volatile uintptr_t watch_addr;

static void
on_trap(int sig, siginfo_t *si, void *uc)
{
	(void) sig;
	(void) uc;
	if (si->si_code == TRAP_WWATCH && (uintptr_t)si->si_addr == watch_addr)
		watch_hits++;
}

/* Set (flags != 0) or clear a watched area of this process, through /proc/self/ctl PCWATCH. */
static void
pcwatch(int ctl, const char *addr, size_t len, int flags)
{
	struct {
		long cmd;
		prwatch_t w;
	} msg;

	(void) memset(&msg, 0, sizeof (msg));
	msg.cmd = PCWATCH;
	msg.w.pr_vaddr = (uintptr_t)addr;
	msg.w.pr_size = len;
	msg.w.pr_wflags = flags;
	must(write(ctl, &msg, sizeof (msg)) == (ssize_t)sizeof (msg), "PCWATCH");
}

/*
 * Case b: urw() (behind a write to /proc/<pid>/as) and the /proc watchpoint code change one page's protection
 * with the address space lock held as a writer, and allow exactly one IE_RETRY (ASSERT(retrycnt == 0)).  In a
 * 4 GB segment with no vpages, that one call is what splits it.  The write must land in the read-only page and
 * leave it read-only; the watchpoint must fire on a write to its page and on nothing else, and clearing it must
 * restore the protection.
 */
static void
case_b(void)
{
	size_t size = 4 * GB;
	char *p = xmap(size, PROT_READ, NORES, -1);
	char *pg = p + 2 * GB + 7 * PG;
	volatile char *wp;
	int asfd = open("/proc/self/as", O_RDWR), ctl = open("/proc/self/ctl", O_WRONLY), segs, ok;
	uint32_t v = 0x5e6b3;
	struct sigaction sa;

	must(asfd >= 0 && ctl >= 0, "open /proc/self/as, ctl");
	/* urw() refuses a MAP_NORESERVE page with no backing yet (page_valid()), so read it in first. */
	must(*(volatile char *)pg == 0, "read the page");
	segs = nsegs(p, p + size);
	ok = pwrite(asfd, &v, sizeof (v), (off_t)(uintptr_t)pg) == (ssize_t)sizeof (v);
	verdict("b: write through /proc/self/as into a read-only page of a 4 GB segment",
	    ok && *(uint32_t *)pg == v && protat(pg) == PROT_READ && protat(pg + PG) == PROT_READ &&
	    p[0] == 0 && pg[PG] == 0, "pwrite %s, value %#x, protection %d (page) %d (next), mappings %d -> %d",
	    ok ? "ok" : strerror(errno), *(uint32_t *)pg, protat(pg), protat(pg + PG), segs, nsegs(p, p + size));
	(void) munmap(p, size);

	p = xmap(size, RW, NORES, -1);
	wp = p + 3 * GB - 5 * PG;
	segs = nsegs(p, p + size);
	(void) memset(&sa, 0, sizeof (sa));
	sa.sa_sigaction = on_trap;
	sa.sa_flags = SA_SIGINFO;
	must(sigaction(SIGTRAP, &sa, NULL) == 0, "sigaction");
	watch_addr = (uintptr_t)wp;
	pcwatch(ctl, (char *)wp, 8, WA_WRITE | WA_TRAPAFTER);
	p[0] = 1;
	wp[PG] = 2;
	wp[0] = 3;
	wp[0] = 4;
	pcwatch(ctl, (char *)wp, 8, 0);
	wp[0] = 5;
	verdict("b: a write watchpoint on a page of a 4 GB segment fires there only, then clears",
	    watch_hits == 2 && wp[0] == 5 && wp[PG] == 2 && protat((char *)wp) == RW,
	    "%d traps (want 2), value %d, protection %d after clearing, mappings %d -> %d",
	    (int)watch_hits, wp[0], protat((char *)wp), segs, nsegs(p, p + size));
	(void) signal(SIGTRAP, SIG_DFL);
	(void) munmap(p, size);
	(void) close(asfd);
	(void) close(ctl);
}

/*
 * Case c: mlock() pages in a piece that a split made, then change their protection both ways.  That reaches
 * setprot's VPP_ISPPLOCK branch (the one place 0028 still enters an anon slot) and its claim accounting.  Repeated
 * 32 times, on a fresh 4 GB mapping each time.  After munlock() and munmap(), this project's locked memory (the
 * project.max-locked-memory usage) must be back at its baseline exactly, and the system's locked pages within
 * noise of theirs (a leak of 16 pages per round would show as 512).
 */
static void
case_c(void)
{
	size_t size = 4 * GB, n = 16;
	uint64_t m0 = lockedmem(), l0 = kval("unix", "system_pages", "pageslocked"), m1 = 0, l2;
	int segs = 0, rounds = 32, r;

	for (r = 0; r < rounds; r++) {
		char *p = xmap(size, RW, NORES, -1), *q = p + 2 * GB + 3 * PG;

		must(mprotect(q, n * PG, PROT_READ) == 0, "mprotect");
		must(mprotect(q, n * PG, RW) == 0, "mprotect");
		for (size_t i = 0; i < n; i++)
			q[i * PG] = (char)i;
		if (mlock(q, n * PG) != 0) {
			must(errno == EPERM, "mlock");
			printf("SKIP: c: mlock + mprotect in a split piece: needs proc_lock_memory (run as root)\n");
			(void) munmap(p, size);
			return;
		}
		m1 = lockedmem();
		must(mprotect(q, n * PG, PROT_READ) == 0, "mprotect");
		must(mprotect(q + PG, PG, PROT_NONE) == 0, "mprotect");
		must(mprotect(q, n * PG, RW) == 0, "mprotect");
		q[5 * PG] = 55;
		must(q[4 * PG] == 4 && q[5 * PG] == 55, "locked data");
		must(munlock(q, n * PG) == 0, "munlock");
		segs = segments(p, size, PROT_READ);
		must(munmap(p, size) == 0, "munmap");
	}
	l2 = kval("unix", "system_pages", "pageslocked");
	verdict("c: 32 x (mlock 16 pages in a split piece, mprotect RO/NONE/RW, munlock): locked memory at baseline",
	    m1 == m0 + n * PG && lockedmem() == m0 && l2 < l0 + 256,
	    "project lockedmem %llu, locked %+lld, after %+lld bytes; pageslocked %+lld pages; %d segments",
	    (unsigned long long)m0, (long long)(m1 - m0), (long long)(lockedmem() - m0),
	    (long long)(l2 - l0), segs);
}

/* The word case d's 4 GB test file holds at off: 0, except a stamp of the offset every 1 MB. */
static uint64_t
file_word(off_t off)
{
	return ((off % (1 << 20)) == 0 ? (uint64_t)off ^ 0xf11eULL : 0);
}

/*
 * Case d: a MAP_PRIVATE mapping of a 4 GB sparse file.  The split has to carry the vnode and the file offset to
 * the new piece (VN_HOLD, nsvd->offset), which no anonymous case exercises.  After the split, pages on both sides
 * of each boundary must still read their own file offsets, a COW write must change the mapping and not the file,
 * and msync(), mincore() and a /proc/self/xmap read over the whole mapping must work.  Only the first 2 GB + 8 MB
 * are faulted (a fault enters its anon slot, which fills that chunk on any kernel), so the walks over the
 * untouched rest show what they cost: on a kernel without 0028 and 0029 they fill the anon_map's chunks there.
 */
static void
case_d(const char *dir)
{
	size_t size = 4 * GB, npg = size / PG;
	char path[1024];
	int fd, bad = 0;
	char *p, *vec, *mid;
	uint64_t w, c0, c1;

	(void) snprintf(path, sizeof (path), "%s/segvn-split.%ld", dir, (long)getpid());
	fd = open(path, O_RDWR | O_CREAT | O_EXCL, 0600);
	must(fd >= 0, path);
	(void) unlink(path);
	must(ftruncate(fd, (off_t)size) == 0, "ftruncate");
	for (off_t off = 0; off < (off_t)size; off += 1 << 20) {
		w = file_word(off);
		must(pwrite(fd, &w, sizeof (w), off) == (ssize_t)sizeof (w), "pwrite");
	}
	p = xmap(size, PROT_READ, MAP_PRIVATE, fd);
	mid = p + 2 * GB + (5 << 20);
	must(mprotect(mid, PG, RW) == 0, "mprotect");
	must(mprotect(p + GB - PG, 2 * PG, RW) == 0, "mprotect");
	*(uint64_t *)mid = 0xc0ffee;
	for (off_t off = 0; off < (off_t)(2 * GB + (8 << 20)); off += 1 << 20) {
		if (p + off != mid && *(uint64_t *)(p + off) != file_word(off))
			bad++;
	}
	for (int s = -2; s <= 2; s++) {
		char *edge = p + GB + s * (off_t)PG, *e2 = p + 2 * GB + s * (off_t)PG;

		if (*(uint64_t *)edge != file_word(edge - p) || *(uint64_t *)e2 != file_word(e2 - p))
			bad++;
	}
	must(pread(fd, &w, sizeof (w), mid - p) == (ssize_t)sizeof (w), "pread");
	verdict("d: 4 GB sparse file MAP_PRIVATE, split by mprotect: file offsets, COW write private",
	    bad == 0 && *(uint64_t *)mid == 0xc0ffee && w == file_word(mid - p),
	    "%d wrong pages, mapping %#llx, file %#llx at the COW page", bad,
	    (unsigned long long)*(uint64_t *)mid, (unsigned long long)w);
	vec = malloc(npg);
	must(vec != NULL, "malloc");
	c0 = chunks();
	must(msync(p, size, MS_SYNC) == 0, "msync MS_SYNC");
	must(mincore(p, size, vec) == 0, "mincore");
	slurp("/proc/self/map");
	slurp("/proc/self/xmap");
	c1 = chunks();
	must(pread(fd, &w, sizeof (w), mid - p) == (ssize_t)sizeof (w), "pread");
	/*
	 * The pages read above but never written have no anon page, only a vnode page: mincore() must still report
	 * them (segvn_incore()'s vnode half), and the COW page through its anon page.
	 */
	verdict("d: msync, mincore and /proc map/xmap over the split file mapping",
	    (vec[(mid - p) / PG] & 1) && (vec[(1 << 20) / PG] & 1) && (vec[(GB + PG) / PG] & 1) &&
	    *(uint64_t *)mid == 0xc0ffee && w == file_word(mid - p) && c1 - c0 < npg / 512 / 8,
	    "mincore: COW page %d, read-only file pages %d %d; +%lld kmem_alloc_4096 bufs (a whole-segment cost "
	    "is %zu); mapping %#llx, file %#llx; %d segments", vec[(mid - p) / PG] & 1, vec[(1 << 20) / PG] & 1,
	    vec[(GB + PG) / PG] & 1, (long long)(c1 - c0), npg / 512, (unsigned long long)*(uint64_t *)mid,
	    (unsigned long long)w, segments(p, size, PROT_READ));
	free(vec);
	(void) munmap(p, size);
	(void) close(fd);
}

/*
 * Case e: COW across fork and split, in both directions.  The parent writes pages, forks, and then splits its
 * copy and writes again; the child splits its own copy and writes too.  Each must see its own writes and the
 * pre-fork data, and neither may see the other's.
 */
static void
case_e(void)
{
	size_t size = 8 * GB;
	char *p = xmap(size, RW, NORES, -1);
	static const size_t offs[] = { 0, GB - PG, GB, 3 * GB + 17 * PG, 6 * GB, 8 * GB - PG };
	const int n = sizeof (offs) / sizeof (offs[0]);
	int status, bad = 0;
	pid_t pid;

	for (int i = 0; i < n; i++)
		p[offs[i]] = (char)(10 + i);
	must(mprotect(p + 5 * GB + PG, PG, PROT_READ) == 0, "mprotect");
	if ((pid = fork()) == 0) {
		int cbad = 0;

		if (mprotect(p + 3 * GB, PG, PROT_READ) != 0 || mprotect(p + 3 * GB, PG, RW) != 0)
			cbad++;
		for (int i = 0; i < n; i++) {
			cbad += (p[offs[i]] != (char)(10 + i));
			p[offs[i] + 1] = (char)(50 + i);
		}
		(void) usleep(200000);
		for (int i = 0; i < n; i++)
			cbad += (p[offs[i] + 1] != (char)(50 + i) || p[offs[i] + 2] != 0);
		_exit(cbad == 0 ? 0 : 1);
	}
	must(pid > 0, "fork");
	must(mprotect(p + 2 * GB + PG, PG, PROT_READ) == 0 && mprotect(p + 2 * GB + PG, PG, RW) == 0, "mprotect");
	for (int i = 0; i < n; i++)
		p[offs[i] + 2] = (char)(90 + i);
	must(waitpid(pid, &status, 0) == pid, "waitpid");
	for (int i = 0; i < n; i++)
		bad += (p[offs[i]] != (char)(10 + i) || p[offs[i] + 1] != 0 || p[offs[i] + 2] != (char)(90 + i));
	verdict("e: fork, then split + copy-on-write in parent and child", bad == 0 &&
	    WIFEXITED(status) && WEXITSTATUS(status) == 0, "parent %d wrong, child exit %d, %d segments",
	    bad, WIFEXITED(status) ? WEXITSTATUS(status) : -1, segments(p, size, RW));
	(void) munmap(p, size);
}

/* Case f's shared state: the region, its page count, the hot window's page count, and the counters. */
static char *fbase;
static size_t fpages, fhot;
static volatile int fstop;
static volatile long fbad, fpurged, ffaults, fops, fsyncs, freads;

/*
 * A faulting thread: write and read back its own word in random pages of the hot window (the first fhot pages),
 * which the churn thread purges again and again, so the writes keep faulting pages in.  Each thread owns the word
 * at offset 64 * id, so no two threads race on data.  A read-back of 0 means a purge came in between; any other
 * wrong value is corruption.
 */
static void *
fault_thread(void *arg)
{
	long id = (long)(intptr_t)arg, n = 0;
	unsigned short seed[3] = { (unsigned short)id, 7, 1126 };

	while (!fstop) {
		size_t pg = (size_t)nrand48(seed) % fhot;
		volatile uint64_t *w = (uint64_t *)(fbase + pg * PG + 64 * id);
		uint64_t want = (pg << 8) | (uint64_t)id, got;

		*w = want;
		got = *w;
		if (got == 0)
			fpurged++;
		else if (got != want)
			fbad++;
		n++;
	}
	ffaults += n;
	return (NULL);
}

/*
 * The churn thread, in a loop: mprotect() a range of the upper half (which splits the segment at its 1 GB
 * windows); every 4th time msync() a random 64 MB window of the region; every 8th time MADV_PURGE the hot window
 * (its pages are freed, so the faulting threads fault them in again); every 16th time, right after that purge,
 * read /proc/self/map and xmap, whose residency walk (segvn_incore()) then runs while the pages fault back in.
 * The hot window stays small because a map read costs more than linearly in a segment's resident pages.
 */
static void *
churn_thread(void *arg)
{
	unsigned short seed[3] = { 3, 1, 4 };
	static const int prots[] = { PROT_NONE, PROT_READ, RW };
	const size_t win = (64UL << 20) / PG;

	(void) arg;
	while (!fstop) {
		size_t first = fpages / 2 + (size_t)nrand48(seed) % (fpages / 2);
		size_t len = 1 + (size_t)nrand48(seed) % 256;

		len = first + len > fpages ? fpages - first : len;
		if (mprotect(fbase + first * PG, len * PG, prots[nrand48(seed) % 3]) != 0)
			fbad++;
		if (fops % 4 == 0) {
			first = (size_t)nrand48(seed) % (fpages - win);
			if (msync(fbase + first * PG, win * PG, MS_ASYNC) != 0)
				fbad++;
			fsyncs++;
		}
		if (fops % 8 == 0 && madvise(fbase, fhot * PG, MADV_PURGE) != 0)
			fbad++;
		if (fops % 16 == 0) {
			slurp("/proc/self/map");
			slurp("/proc/self/xmap");
			freads++;
		}
		fops++;
	}
	return (NULL);
}

/*
 * Case f: 0028's walks race with faults.  Eight threads fault pages of a 16 MB hot window at the start of a 4 GB
 * MAP_NORESERVE region while a ninth mprotects parts of its upper half, msyncs windows of it, purges the hot
 * window, and reads the /proc map and xmap, for secs seconds.  The data each thread writes must read back (or be
 * purged), and no call may fail.  A DEBUG kernel checks the locking as it goes.
 */
static void
case_f(int secs)
{
	pthread_t t[9];
	int i;

	fpages = 4 * GB / PG;
	fhot = (16UL << 20) / PG;
	fbase = xmap(fpages * PG, RW, NORES, -1);
	for (i = 0; i < 8; i++)
		must(pthread_create(&t[i], NULL, fault_thread, (void *)(intptr_t)i) == 0, "pthread_create");
	must(pthread_create(&t[8], NULL, churn_thread, NULL) == 0, "pthread_create");
	(void) sleep(secs);
	fstop = 1;
	for (i = 0; i < 9; i++)
		(void) pthread_join(t[i], NULL);
	verdict("f: 8 threads faulting while a thread mprotects, msyncs, purges and reads /proc map/xmap",
	    fbad == 0 && freads >= 10, "%d s, %ld writes (%ld purged before read-back), %ld mprotects, %ld msyncs, "
	    "%ld map+xmap reads, %ld errors, %d segments", secs, (long)ffaults, (long)fpurged, (long)fops,
	    (long)fsyncs, (long)freads, (long)fbad, segments(fbase, fpages * PG, RW));
	(void) munmap(fbase, fpages * PG);
}

/*
 * Case g: after 10,000 random partial mprotect()s of a 64 GB reservation, small ones and some over 1 GB, the
 * number of segments covering it must stay bounded: at most one piece per 1 GB window plus the pieces the large
 * ranges cut, 2 * 64 + 1 = 129 here.  A regression that split on every call would make thousands.  It must also be
 * more than one: a kernel that never splits (no 0029) gives every page of the segment a vpage instead.
 */
static void
case_g(void)
{
	size_t size = 64 * GB, npages = size / PG;
	char *p = xmap(size, PROT_NONE, NORES, -1);
	static const int prots[] = { PROT_NONE, PROT_READ, RW };
	int segs;

	srand48(20261127);
	for (int op = 1; op <= 10000; op++) {
		size_t len = (op % 50 == 0) ? (size_t)(lrand48() % (3 * GB / PG)) + 1 : (size_t)(lrand48() % 64) + 1;
		size_t first = (size_t)(lrand48() % npages);

		len = (first + len > npages) ? npages - first : len;
		must(mprotect(p + first * PG, len * PG, prots[lrand48() % 3]) == 0, "mprotect");
	}
	segs = segments(p, size, PROT_NONE);
	verdict("g: segments covering a 64 GB reservation after 10,000 random mprotects", segs > 1 && segs <= 2 * 64 + 1,
	    "%d segments (bounds 2 to 129)", segs);
	(void) munmap(p, size);
}

/*
 * Case h: MAP_SHARED anonymous memory (shared amp, refcnt > 1 after fork).  0029 does not split it; 0028's incore
 * and sync walks do run over it.  A child writes a page and msyncs the whole mapping, the parent msyncs it,
 * mincore()s it and reads its /proc map and xmap: together they must fill no anon chunks (counted from before the
 * fork), the parent must see the child's write, and mincore() must report the touched pages and not the rest.
 */
static void
case_h(void)
{
	size_t size = 4 * GB, npg = size / PG;
	char *p = xmap(size, RW, MAP_SHARED | MAP_ANON, -1), *vec;
	size_t resident = 0;
	uint64_t c0;
	int status;
	pid_t pid;

	p[GB] = 1;
	c0 = chunks();
	if ((pid = fork()) == 0) {
		p[3 * GB + PG] = 7;
		_exit(msync(p, size, MS_ASYNC) == 0 ? 0 : 1);
	}
	must(pid > 0 && waitpid(pid, &status, 0) == pid, "fork/waitpid");
	vec = malloc(npg);
	must(vec != NULL, "malloc");
	must(msync(p, size, MS_SYNC) == 0, "msync");
	must(mincore(p, size, vec) == 0, "mincore");
	slurp("/proc/self/map");
	slurp("/proc/self/xmap");
	verdict("h: 4 GB MAP_SHARED anon, 2 pages touched: msync, mincore, /proc map/xmap fill no anon chunks",
	    chunks() - c0 < npg / 512 / 8, "+%lld kmem_alloc_4096 bufs (a whole-segment cost is %zu)",
	    (long long)(chunks() - c0), npg / 512);
	for (size_t i = 0; i < npg; i++)
		resident += vec[i] & 1;
	verdict("h: 4 GB MAP_SHARED anon: the child's write is seen, mincore reports only the touched pages",
	    p[3 * GB + PG] == 7 && (vec[GB / PG] & 1) && (vec[(3 * GB + PG) / PG] & 1) && resident <= 64 &&
	    WIFEXITED(status) && WEXITSTATUS(status) == 0, "value %d, %zu pages resident of %zu",
	    p[3 * GB + PG], resident, npg);
	free(vec);
	(void) munmap(p, size);
}

int
main(int argc, char **argv)
{
	const char *dir = argc > 1 ? argv[1] : "/var/tmp";
	int secs = argc > 2 ? atoi(argv[2]) : 60;

	must((kc = kstat_open()) != NULL, "kstat_open");
	case_a();
	case_b();
	case_c();
	case_d(dir);
	case_e();
	case_f(secs);
	case_g();
	case_h();
	return (failed);
}
