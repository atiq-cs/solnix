/*
 * solnix-sandbox-drop.so -- the child half of solnix-sandbox-exec.  Its
 * initializer runs after ld.so.1 has mapped the whole program (the launcher
 * sets LD_NOLAZYLOAD) and before any of the program's own code, so the
 * program starts with only the privileges the launcher named.
 *
 * The initializer locks aslr and noexecstack into the lower security-flag
 * set, so the program can't turn them off for itself or a child; sets the
 * permitted, inheritable and limit sets to SOLNIX_SANDBOX_PRIV (the
 * effective set follows the permitted one); reports 'D' on the sync socket;
 * and waits there for the brokered descriptors, which it installs at their
 * target numbers before closing the socket.  Any failure kills the process:
 * a program that runs on must be a program that dropped.
 *
 * The untrusted input reaches the program only through the brokered
 * descriptors, and they arrive after the drop.  Initializers of libraries
 * that ld.so.1 runs before this one do run with file_read, but they run
 * before the program has any input to be subverted by.
 *
 * Only libc is used, and the environment variables it reads are removed so
 * the program, and anything it execs, never sees them.
 */
#include <sys/types.h>
#include <sys/secflags.h>
#include <sys/socket.h>
#include <errno.h>
#include <fcntl.h>
#include <priv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "sandbox-proto.h"

extern char **environ;

static void
fatal(const char *what)
{
	(void) fprintf(stderr, "solnix-sandbox-drop: %s: %s\n", what,
	    strerror(errno));
	_exit(SBX_EXIT_SETUP);
}

static void
lock_secflags(void)
{
	secflagdelta_t sf;

	(void) memset(&sf, 0, sizeof (sf));
	secflag_set(&sf.psd_add, PROC_SEC_ASLR);
	secflag_set(&sf.psd_add, PROC_SEC_NOEXECSTACK);
	if (psecflags(P_PID, P_MYID, PSF_LOWER, &sf) != 0)
		fatal("psecflags(lower)");
}

static void
drop_to(const char *list)
{
	const priv_ptype_t sets[] = { PRIV_PERMITTED, PRIV_INHERITABLE,
	    PRIV_LIMIT };
	priv_set_t *want = priv_str_to_set(list, ",", NULL);
	priv_set_t *got = priv_allocset();
	size_t i;

	if (want == NULL || got == NULL)
		fatal("privilege list");
	for (i = 0; i < sizeof (sets) / sizeof (sets[0]); i++) {
		if (setppriv(PRIV_SET, sets[i], want) != 0)
			fatal("setppriv");
	}
	if (getppriv(PRIV_EFFECTIVE, got) != 0 || !priv_issubset(got, want))
		fatal("effective set after the drop");
	priv_freeset(want);
	priv_freeset(got);
}

/* Receive the brokered descriptors and put each at its target number. */
static void
take_fds(int sock)
{
	char cbuf[CMSG_SPACE(sizeof (int) * SBX_MAXFDS)];
	sbx_msg_t m;
	struct iovec iov = { &m, sizeof (m) };
	struct msghdr mh;
	struct cmsghdr *c;
	int got[SBX_MAXFDS], i;

	(void) memset(&mh, 0, sizeof (mh));
	mh.msg_iov = &iov;
	mh.msg_iovlen = 1;
	mh.msg_control = cbuf;
	mh.msg_controllen = sizeof (cbuf);
	if (recvmsg(sock, &mh, 0) != (ssize_t)sizeof (m) ||
	    m.nfds < 0 || m.nfds > SBX_MAXFDS)
		fatal("recvmsg");
	if (m.nfds == 0)
		return;
	c = CMSG_FIRSTHDR(&mh);
	if (c == NULL || c->cmsg_type != SCM_RIGHTS ||
	    c->cmsg_len != CMSG_LEN(sizeof (int) * m.nfds))
		fatal("descriptor message");
	(void) memcpy(got, CMSG_DATA(c), sizeof (int) * m.nfds);
	/* Park them above the targets first, so no dup2 clobbers another. */
	for (i = 0; i < m.nfds; i++) {
		int hi = fcntl(got[i], F_DUPFD, SBX_SYNC_FD + 1);

		if (hi == -1)
			fatal("park descriptor");
		(void) close(got[i]);
		got[i] = hi;
	}
	for (i = 0; i < m.nfds; i++) {
		if (dup2(got[i], m.target[i]) == -1)
			fatal("install descriptor");
		(void) close(got[i]);
	}
}

/*
 * Remove the launcher's variables from environ in place.  unsetenv(3C)
 * called from this initializer left one of them behind and duplicated
 * another entry (measured), so the array is compacted by hand.
 */
static void
scrub_environ(void)
{
	static const char *const ours[] = { SBX_ENV_PRIV "=", SBX_ENV_SYNC "=",
	    "LD_PRELOAD_64=", "LD_NOLAZYLOAD=" };
	char **r, **w;
	size_t i;

	for (r = w = environ; *r != NULL; r++) {
		int drop = 0;

		for (i = 0; i < sizeof (ours) / sizeof (ours[0]); i++) {
			if (strncmp(*r, ours[i], strlen(ours[i])) == 0)
				drop = 1;
		}
		if (!drop)
			*w++ = *r;
	}
	*w = NULL;
}

static void __attribute__((constructor))
sandbox_drop(void)
{
	const char *list = getenv(SBX_ENV_PRIV);
	const char *fdstr = getenv(SBX_ENV_SYNC);
	char ack = SBX_ACK_DROPPED;
	int sock;

	if (list == NULL || fdstr == NULL) {
		errno = EINVAL;
		fatal("not started by solnix-sandbox-exec");
	}
	sock = atoi(fdstr);
	lock_secflags();
	drop_to(list);
	if (write(sock, &ack, 1) != 1)
		fatal("report the drop");
	take_fds(sock);
	(void) close(sock);
	scrub_environ();
}
