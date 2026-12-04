/*
 * icachetest.c - does sync_instruction_memory(3C) make freshly written code
 * fetchable on every hart?
 *
 * This is what a JIT or a libffi closure trampoline does: store instructions
 * into memory, sync, jump to them, later overwrite them and sync again. RISC-V
 * lets a hart's I-cache ignore stores, and `fence.i` only covers the hart that
 * runs it, so the sync has to reach the other harts through the kernel
 * (SYS_riscv_flush_icache -> SBI remote fence.i).
 *
 * The code buffer lives in .bss, which init.ld places in the program's one
 * RWX PT_LOAD: this kernel has no mprotect, so that is the only executable
 * memory a user process can write. The generated function is two words,
 * `addi a0, zero, V` then `ret`, and only the first word ever changes, so a
 * stale fetch of either word still runs a valid function that returns an old
 * value rather than crashing. That makes the stale case safe on real hardware.
 *
 * Each round of the cross-hart test:
 *   1. on hart X: write V, sync, call it (X's I-cache now holds V);
 *   2. sleep until the scheduler moves us to another hart Y, write V+1, sync;
 *   3. sleep until we're back on X and call it: anything but V+1 is stale.
 * A round counts only if getcpuid() confirms both moves and still reads X
 * after the call. The kernel has one shared run queue and a yield with nothing
 * else runnable returns at once, so a lone process never changes harts; one
 * spinning child per online hart keeps more threads runnable than there are
 * harts, and the clock tick then moves this one between them.
 *
 * The test runs three sync modes. "syscall" is sync_instruction_memory() and
 * must never see a stale value. "local" (a user-mode fence.i on Y only) and
 * "none" are the negative controls: on a hart with a non-coherent I-cache they
 * should see stale values. QEMU's TCG drops translated code when its page is
 * stored to, so under QEMU the controls see none either; the test reports what
 * it observed and judges only the "syscall" mode.
 */

#include "libc.h"

#define	ROUNDS		8
#define	MOVE_TRIES	4000	/* 1 ms sleeps while waiting for a migration */
#define	MAXKIDS		64	/* the kernel's MAXCPU */

#define	MODE_SYSCALL	0
#define	MODE_LOCAL	1
#define	MODE_NONE	2

static const char *mode_name[] = { "syscall", "local", "none" };

/* The generated function. 64-byte aligned so it sits in one cache block. */
static unsigned int code[16] __attribute__((aligned(64)));

static int checks, bad;

static void
check(int ok, const char *what)
{
	checks++;
	if (!ok)
		bad++;
	printf("  [%s] %s\n", ok ? "ok" : "FAIL", what);
}

/*
 * emit: store `addi a0, zero, v; ret` into code[] and sync it with `mode`.
 * v must fit the signed 12-bit immediate.
 */
static void
emit(int v, int mode)
{
	code[0] = ((unsigned int)(v & 0xfff) << 20) | (10u << 7) | 0x13u;
	code[1] = 0x00008067u;			/* jalr x0, 0(ra) */
	if (mode == MODE_SYSCALL)
		sync_instruction_memory((char *)code, sizeof (code));
	else if (mode == MODE_LOCAL)	/* fence.i, as .insn: no zifencei here */
		__asm__ __volatile__("fence rw, rw\n\t.insn i 0x0f, 1, x0, x0, 0"
		    ::: "memory");
}

static long
run(void)
{
	long (*fn)(void) = (long (*)(void))(void *)code;

	return (fn());
}

/* Sleep until the scheduler runs us on a hart other than `h` (1 on success). */
static int
move_off(int h)
{
	int i;

	for (i = 0; i < MOVE_TRIES; i++) {
		if (getcpuid() != h)
			return (1);
		(void) poll(0, 0, 1);
	}
	return (0);
}

/* Sleep until the scheduler runs us on hart `h` (1 on success). */
static int
move_to(int h)
{
	int i;

	for (i = 0; i < MOVE_TRIES; i++) {
		if (getcpuid() == h)
			return (1);
		(void) poll(0, 0, 1);
	}
	return (0);
}

/*
 * cross_hart: ROUNDS rounds of the write-on-Y, run-on-X test with sync mode
 * `mode`. Returns the number of stale results; *done gets the number of rounds
 * whose migrations getcpuid() confirmed.
 */
static int
cross_hart(int mode, int *done)
{
	int r, stale = 0;

	*done = 0;
	for (r = 0; r < ROUNDS; r++) {
		int v = 100 + 2 * r + 20 * mode;
		int x = getcpuid();
		long got;

		emit(v, MODE_SYSCALL);
		if (run() != v || !move_off(x))
			continue;
		emit(v + 1, mode);
		if (!move_to(x))
			continue;
		got = run();
		if (getcpuid() != x)
			continue;
		(*done)++;
		if (got != v + 1)
			stale++;
	}
	return (stale);
}

/* Fork a child that only burns CPU, until main() kills it. */
static int
spinner(void)
{
	int pid = fork();

	if (pid == 0) {
		for (;;)
			spin(1000000);
	}
	return (pid);
}

int
main(int argc, char **argv)
{
	int m, done, stale, harts_seen = 0, first, i, st, nkids, forked = 0;
	int kids[MAXKIDS];
	unsigned int ncpu = 0;

	(void) argc; (void) argv;
	printf("[icachetest] start: pid %d on hart %d\n", getpid(), getcpuid());
	/* SYS_pset(207), PSET_INFO=3: a3 = &numcpus, as porttest reads it. */
	if (__sys6(207, 3, 0, 0, (long)&ncpu, 0, 0) != 0 || ncpu < 2) {
		printf("ICACHETEST SKIP: needs 2 or more online harts (%u)\n",
		    ncpu);
		return (0);
	}
	nkids = ncpu < MAXKIDS ? (int)ncpu : MAXKIDS;
	for (i = 0; i < nkids; i++) {
		kids[i] = spinner();
		if (kids[i] > 0)
			forked++;
	}
	printf("  %u harts online, %d spinners\n", ncpu, forked);
	check(forked == nkids, "fork one spinner per hart to force migration");

	/* Same hart: write, sync, run; rewrite, sync, run. */
	emit(42, MODE_SYSCALL);
	check(run() == 42, "write + sync_instruction_memory + run returns 42");
	emit(43, MODE_SYSCALL);
	check(run() == 43, "rewrite + sync again + run returns 43");

	/* The raw syscall: 0 for flags 0 and 1, EINVAL for any other flag. */
	check(__sys(SYS_riscv_flush_icache, (long)code, (long)code + 64, 0, 0)
	    == 0, "riscv_flush_icache(flags 0) returns 0");
	check(__sys(SYS_riscv_flush_icache, (long)code, (long)code + 64, 2, 0)
	    == -22, "riscv_flush_icache(flags 2) returns EINVAL");

	/* The cross-hart test needs a second hart to move to. */
	first = getcpuid();
	if (move_off(first))
		harts_seen = 2;
	check(harts_seen == 2, "the scheduler moves this process to a 2nd hart");

	for (m = MODE_SYSCALL; m <= MODE_NONE && harts_seen == 2; m++) {
		stale = cross_hart(m, &done);
		printf("  mode %s: %d/%d rounds crossed harts, %d stale\n",
		    mode_name[m], done, ROUNDS, stale);
		if (m == MODE_SYSCALL) {
			check(done > 0, "at least one round wrote on Y and ran on X");
			check(stale == 0, "no stale code after the syscall sync");
		}
	}

	for (i = 0; i < nkids; i++) {
		if (kids[i] > 0) {
			kill(kids[i], SIGKILL);
			waitpid(kids[i], &st, 0);
		}
	}

	printf("ICACHETEST %s: %d checks, %d failed\n", bad ? "FAIL" : "PASS",
	    checks, bad);
	return (bad ? 1 : 0);
}
