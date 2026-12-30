/*
 * libc.c — solnix riscv64 minimal libc slice (R-P10 gate 2).
 *
 * The IMPLEMENTATION half of libc.h: crt0 (_start), syscall stubs, a bump
 * malloc over brk, a small string set, and a real printf. Archived into
 * libc-riscv.a and linked into /bin/sh + the utilities. Freestanding, static,
 * no host libc. This is the first libc on illumos-RISC-V.
 */
#include "libc.h"

#include <stdarg.h>

long
__sys(long n, long a0, long a1, long a2, long a3)
{
	register long r_a0 asm("a0") = a0;
	register long r_a1 asm("a1") = a1;
	register long r_a2 asm("a2") = a2;
	register long r_a3 asm("a3") = a3;
	register long r_a7 asm("a7") = n;

	__asm__ __volatile__("ecall"
	    : "+r"(r_a0)
	    : "r"(r_a1), "r"(r_a2), "r"(r_a3), "r"(r_a7)
	    : "memory");
	return (r_a0);
}

/*
 * __sys6 -- the 6-argument syscall form. mmap is the only caller: its fd is a4
 * and its offset a5, past what __sys can pass.
 */
long
__sys6(long n, long a0, long a1, long a2, long a3, long a4, long a5)
{
	register long r_a0 asm("a0") = a0;
	register long r_a1 asm("a1") = a1;
	register long r_a2 asm("a2") = a2;
	register long r_a3 asm("a3") = a3;
	register long r_a4 asm("a4") = a4;
	register long r_a5 asm("a5") = a5;
	register long r_a7 asm("a7") = n;

	__asm__ __volatile__("ecall"
	    : "+r"(r_a0)
	    : "r"(r_a1), "r"(r_a2), "r"(r_a3), "r"(r_a4), "r"(r_a5), "r"(r_a7)
	    : "memory");
	return (r_a0);
}

int  ioctl(int fd, int req, void *arg)
{ return (int)__sys(SYS_ioctl, fd, req, (long)arg, 0); }

/*
 * mmap -- returns the mapped address, or MAP_FAILED on error. The kernel returns
 * the VA on success and a negative errno on failure, so any negative return
 * becomes MAP_FAILED (a real framebuffer VA is a low-canonical user address and
 * never negative).
 */
void *mmap(void *addr, size_t len, int prot, int flags, int fd, long off)
{
	long r = __sys6(SYS_mmap, (long)addr, (long)len, prot, flags, fd, off);

	return (r < 0 ? MAP_FAILED : (void *)r);
}

/*
 * mmap_anon -- fresh zeroed private pages. Spelled out as its own wrapper
 * because MAP_ANON is the case every allocator wants and the flag value is the
 * one thing easy to get wrong here (illumos 0x100, NOT Linux's 0x20).
 */
void *mmap_anon(size_t len)
{
	return (mmap(0, len, PROT_READ | PROT_WRITE,
	    MAP_ANON | MAP_PRIVATE, -1, 0));
}

/*
 * poll -- see libc.h. The kernel takes the flat millisecond timeout, so this is
 * a straight forward; a full ppoll (timespec + sigmask) belongs above this.
 */
int poll(struct pollfd *fds, unsigned long nfds, int timeout)
{
	return ((int)__sys(SYS_poll, (long)fds, (long)nfds, timeout, 0));
}

/*
 * monotonic_ms -- milliseconds since boot from CLOCK_MONOTONIC. Exists so a test
 * can prove a poll timeout ACTUALLY blocked for about the requested time; a test
 * with no clock cannot tell blocking from returning instantly.
 */
unsigned long monotonic_ms(void)
{
	long ts[2] = { 0, 0 };

	if (__sys(SYS_clock_gettime, CLOCK_MONOTONIC, (long)ts, 0, 0) != 0)
		return (0);
	return ((unsigned long)ts[0] * 1000UL +
	    (unsigned long)ts[1] / 1000000UL);
}

long write(int fd, const char *b, size_t n) { return __sys(SYS_write, fd, (long)b, (long)n, 0); }
long read(int fd, char *b, size_t n)        { return __sys(SYS_read, fd, (long)b, (long)n, 0); }
int  open(const char *p, int fl)            { return (int)__sys(SYS_openat, -100, (long)p, fl, 0); }
int  close(int fd)                          { return (int)__sys(SYS_close, fd, 0, 0, 0); }
int  getpid(void)                           { return (int)__sys(SYS_getpid, 0, 0, 0, 0); }
int  fork(void)                             { return (int)__sys(SYS_fork, 0, 0, 0, 0); }
int  execve(const char *p, char *const av[], char *const ev[])
{ return (int)__sys(SYS_execve, (long)p, (long)av, (long)ev, 0); }
int  waitpid(int pid, int *st, int opt)     { return (int)__sys(SYS_wait4, pid, (long)st, opt, 0); }
void _exit(int s)                           { __sys(SYS_exit, s, 0, 0, 0); for (;;) ; }

long lseek(int fd, long off, int whence)    { return __sys(SYS_lseek, fd, off, whence, 0); }
int  kill(int pid, int sig)                 { return (int)__sys(SYS_kill, pid, sig, 0, 0); }
int  setuid(unsigned int uid)               { return (int)__sys(SYS_setuid, uid, 0, 0, 0); }
int  setgid(unsigned int gid)               { return (int)__sys(SYS_setgid, gid, 0, 0, 0); }
int  getuid(void)                           { return (int)__sys(SYS_getuid, 0, 0, 0, 0); }
int  pipe(int fds[2])                        { return (int)__sys(SYS_pipe2, (long)fds, 0, 0, 0); }
int  dup2(int o, int nw)                     { return (int)__sys(SYS_dup3, o, nw, 0, 0); }
int  sync_fs(void)                           { return (int)__sys(SYS_sync, 0, 0, 0, 0); }
int  remount_fs(void)                        { return (int)__sys(SYS_remount, 0, 0, 0, 0); }

/*
 * __sigreturn — the signal-handler return trampoline. When a handler returns,
 * its `ra` (set by the kernel at delivery) jumps here; we invoke rt_sigreturn,
 * which restores the interrupted frame in the kernel and resumes it. Naked so
 * no prologue perturbs the (about-to-be-discarded) register state.
 */
__attribute__((naked, used)) void
__sigreturn(void)
{
	__asm__ __volatile__(
	    "li a7, %0\n"
	    "ecall\n"
	    "1: j 1b\n"
	    :: "i"(SYS_rt_sigreturn));
}

/*
 * sigaction_h / signal — install `handler` for `sig`. Passes the __sigreturn
 * trampoline VA as the restorer so the kernel knows where to send a returning
 * handler. handler==SIG_DFL(0)/SIG_IGN(1) set the default/ignore disposition.
 * signal() returns the previous handler; sigaction_h returns 0/-1.
 */
extern void __sigreturn(void);
int
sigaction_h(int sig, void (*handler)(int))
{
	long r = __sys(SYS_rt_sigaction, sig, (long)handler,
	    (long)&__sigreturn, 0);
	return (r < 0 ? -1 : 0);
}

void (*
signal(int sig, void (*handler)(int)))(int)
{
	long prev = __sys(SYS_rt_sigaction, sig, (long)handler,
	    (long)&__sigreturn, 0);
	if (prev < 0)
		return (SIG_DFL);
	return ((void (*)(int))prev);
}

/*
 * Only S-mode can reach the other harts' I-caches (fence.i is local), so this
 * is a syscall rather than illumos's no-op (x86) or `flush` loop (SPARC). The
 * kernel can't fail it for a valid range, and the illumos signature returns
 * nothing, so the result is dropped.
 */
void sync_instruction_memory(char *addr, int len)
{
	(void) __sys(SYS_riscv_flush_icache, (long)addr, (long)(addr + len), 0, 0);
}

int getcpuid(void)
{
	unsigned int cpu = 0;

	if (__sys(SYS_getcpu, (long)&cpu, 0, 0, 0) != 0)
		return (-1);
	return ((int)cpu);
}

void cowreport(void)     { __sys(SYS_cowreport, 0, 0, 0, 0); }
long preemptreport(void) { return __sys(SYS_preemptreport, 0, 0, 0, 0); }
void spin(unsigned long n)
{ volatile unsigned long i; for (i = 0; i < n; i++) __asm__ __volatile__(""); }

size_t strlen(const char *s) { size_t n = 0; while (s[n]) n++; return n; }
void *memcpy(void *d, const void *s, size_t n)
{ char *cd = d; const char *cs = s; while (n--) *cd++ = *cs++; return d; }
void *memset(void *d, int c, size_t n)
{ char *cd = d; while (n--) *cd++ = (char)c; return d; }
int strcmp(const char *a, const char *b)
{ while (*a && *a == *b) { a++; b++; } return (int)((unsigned char)*a - (unsigned char)*b); }

/*
 * malloc over brk — a bump allocator. brk(0) queries the current break; each
 * malloc grows it and hands back the old top (8-byte aligned). free() is a
 * no-op: fine for short-lived userland (sh/utils). A real free-list is R-P11.
 * NOTE (R-P10 ceiling): bump allocator, no reuse; add a free-list if a util churns memory.
 */
static unsigned long heap_cur;
static unsigned long heap_end;

void *
malloc(size_t n)
{
	unsigned long p;

	n = (n + 7) & ~7UL;
	if (heap_cur == 0)
		heap_cur = heap_end = (unsigned long)__sys(SYS_brk, 0, 0, 0, 0);
	if (heap_cur + n > heap_end) {
		unsigned long want = heap_cur + n;
		unsigned long grow = (want + 0xfffUL) & ~0xfffUL;	/* page up */
		/*
		 * Kernel proc_brk ABI: brk(newbrk) returns 0 on success (the
		 * break moved to newbrk), <0 on failure. (brk(0) queries the
		 * current break.) So a 0 return means the grow succeeded.
		 */
		if (__sys(SYS_brk, (long)grow, 0, 0, 0) != 0)
			return (0);		/* out of memory */
		heap_end = grow;
	}
	p = heap_cur;
	heap_cur += n;
	return ((void *)p);
}

void free(void *p) { (void)p; }

int
puts(const char *s)
{
	long n = (long)strlen(s);
	return ((int)write(1, s, (size_t)n));
}

void
putdec(unsigned long v)
{
	char buf[24];
	int i = 0;
	if (v == 0) { write(1, "0", 1); return; }
	while (v) { buf[i++] = (char)('0' + (v % 10)); v /= 10; }
	while (i--) write(1, &buf[i], 1);
}

/* Format one unsigned into base (10 or 16) into buf, return length. */
static int
utoa(unsigned long v, unsigned base, char *buf)
{
	static const char hex[] = "0123456789abcdef";
	char tmp[24];
	int i = 0, j = 0;
	if (v == 0) { buf[0] = '0'; return (1); }
	while (v) { tmp[i++] = hex[v % base]; v /= base; }
	while (i--) buf[j++] = tmp[i];
	return (j);
}

/*
 * printf — the real thing (a genuine varargs formatter, not a fixed-arg stub):
 * %s %d %u %x %c %%. Emits to fd 1 via write(). Enough for sh + init + the
 * utilities; width/precision/long modifiers are R-P11.
 */
int
printf(const char *fmt, ...)
{
	va_list ap;
	char buf[32];
	int total = 0;

	va_start(ap, fmt);
	for (; *fmt; fmt++) {
		if (*fmt != '%') {
			write(1, fmt, 1);
			total++;
			continue;
		}
		fmt++;
		switch (*fmt) {
		case 's': {
			const char *s = va_arg(ap, const char *);
			int n = (int)strlen(s);
			write(1, s, (size_t)n);
			total += n;
			break;
		}
		case 'd': {
			int d = va_arg(ap, int);
			int n;
			if (d < 0) { write(1, "-", 1); total++; d = -d; }
			n = utoa((unsigned long)(unsigned)d, 10, buf);
			write(1, buf, (size_t)n);
			total += n;
			break;
		}
		case 'u': {
			unsigned u = va_arg(ap, unsigned);
			int n = utoa(u, 10, buf);
			write(1, buf, (size_t)n);
			total += n;
			break;
		}
		case 'x': {
			unsigned u = va_arg(ap, unsigned);
			int n = utoa(u, 16, buf);
			write(1, buf, (size_t)n);
			total += n;
			break;
		}
		case 'c': {
			char c = (char)va_arg(ap, int);
			write(1, &c, 1);
			total++;
			break;
		}
		case '%':
			write(1, "%", 1);
			total++;
			break;
		default:
			write(1, "%", 1);
			write(1, fmt, 1);
			total += 2;
			break;
		}
	}
	va_end(ap);
	return (total);
}

/*
 * _start — the crt0 process entry (now in libc, not per-program). The kernel
 * builds an ELF-ABI initial stack: at sp is argc, then argv[0..argc-1], NULL,
 * envp, NULL, auxv. Read argc at 0(sp), argv at 8(sp), call main, exit its
 * return. Naked so sp is untouched before capture.
 */
__attribute__((naked, used)) void
_start(void)
{
	__asm__ __volatile__(
	    "ld a0, 0(sp)\n"
	    "addi a1, sp, 8\n"
	    "call main\n"
	    "li a7, 93\n"		/* SYS_exit(main's return in a0) */
	    "ecall\n"
	    "1: j 1b\n");
}

/*
 * ---------------------------------------------------------------------------
 * AF_UNIX socket wrappers.
 *
 * These are the thin syscall shims a real libsocket would sit on: illumos's
 * __xnet_socket/__xnet_bind/__xnet_connect/__xnet_socketpair/__xnet_getsockopt
 * are themselves thin wrappers over the corresponding kernel entry points, so
 * mapping them onto these is a rename plus the XPG4.2 version flag rather than
 * new logic.
 *
 * strlen-based path length: bind/connect pass sizeof(family) + strlen(path) + 1
 * as the address length, which is the sockaddr_un convention (the kernel reads
 * the path from offset 2 and stops at the NUL).
 * ---------------------------------------------------------------------------
 */

int
socket(int domain, int type, int protocol)
{
	return ((int)__sys(SYS_socket, domain, type, protocol, 0));
}

int
socketpair_un(int fds[2])
{
	return ((int)__sys(SYS_socketpair, AF_UNIX, SOCK_STREAM, 0,
	    (long)fds));
}

static void
sun_fill(struct sockaddr_un *sa, const char *path)
{
	unsigned long i;

	sa->sun_family = AF_UNIX;
	for (i = 0; i + 1 < sizeof (sa->sun_path) && path[i] != '\0'; i++)
		sa->sun_path[i] = path[i];
	sa->sun_path[i] = '\0';
}

int
bind_un(int fd, const char *path)
{
	struct sockaddr_un sa;

	sun_fill(&sa, path);
	return ((int)__sys(SYS_bind, fd, (long)&sa,
	    (long)(2 + strlen(sa.sun_path) + 1), 0));
}

int
listen_un(int fd, int backlog)
{
	return ((int)__sys(SYS_listen, fd, backlog, 0, 0));
}

int
accept_un(int fd)
{
	return ((int)__sys(SYS_accept, fd, 0, 0, 0));
}

int
connect_un(int fd, const char *path)
{
	struct sockaddr_un sa;

	sun_fill(&sa, path);
	return ((int)__sys(SYS_connect, fd, (long)&sa,
	    (long)(2 + strlen(sa.sun_path) + 1), 0));
}

int
getsockopt_int(int fd, int level, int name, int *val)
{
	unsigned int len = sizeof (int);

	return ((int)__sys6(SYS_getsockopt, fd, level, name, (long)val,
	    (long)&len, 0));
}

long
sendmsg_fds(int fd, const void *buf, unsigned long n, const int *fds, int nfds)
{
	return (__sys6(SYS_sendmsg, fd, (long)buf, (long)n, (long)fds,
	    (long)nfds, 0));
}

long
recvmsg_fds(int fd, void *buf, unsigned long n, int *fds, int maxfds,
    int *nfds_out)
{
	return (__sys6(SYS_recvmsg, fd, (long)buf, (long)n, (long)fds,
	    (long)maxfds, (long)nfds_out));
}
