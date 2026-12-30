/*
 * solnix-sandbox-exec -- run a helper with a reduced (by default empty)
 * privilege set, handing it only the descriptors named with --fd.  It is
 * what xdg-desktop-portal's image and sound validators run under on illumos,
 * where Linux runs them under bubblewrap.
 *
 *   solnix-sandbox-exec [--fd N]... [--priv LIST] [--setenv NAME VALUE]...
 *                       [--nofile N] -- PROGRAM [ARG]...
 *
 * PROGRAM is an absolute path; --nofile (default 128) must exceed 64.
 *
 * The run has two halves, because illumos's runtime linker needs file_read
 * to map PROGRAM's libraries: with an empty inheritable set the child dies
 * in ld.so.1 before main() (measured).  So:
 *
 *  1. This launcher forks a child into a new process contract that kills it
 *     if the launcher dies (bubblewrap's --die-with-parent), a new session,
 *     a clean environment (only --setenv), no descriptors but 0-2 and a sync
 *     socket, a core-size limit of zero (no file-size limit: a child whose
 *     stdout is a file dies of SIGXFSZ, measured), aslr and noexecstack
 *     inheritable, and an inheritable privilege set of file_read and
 *     proc_secflags only.  It execs PROGRAM with solnix-sandbox-drop.so
 *     preloaded and lazy loading off, so ld.so.1 maps every library before
 *     any code of PROGRAM runs.
 *  2. The drop object's initializer (sandbox-drop.c) locks the security
 *     flags, sets the permitted, inheritable and limit sets to LIST, and
 *     tells the launcher.  The launcher reads the child's sets back from
 *     /proc/<pid>/priv, and only if all four are within LIST does it send
 *     the --fd descriptors over the socket.  So a child that skipped the
 *     drop (a secure process ignores LD_PRELOAD, for one) never gets its
 *     input: the run fails closed.
 *
 * The exit status is PROGRAM's, 128 + the signal if it was killed, or 126
 * when the sandbox could not be set up.
 */
#include <sys/types.h>
#include <sys/contract/process.h>
#include <sys/resource.h>
#include <sys/secflags.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <libcontract.h>
#include <priv.h>
#include <procfs.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "sandbox-proto.h"

#ifndef DROPLIB
#error "DROPLIB: the absolute path of solnix-sandbox-drop.so"
#endif

#define	MAXENV	32

typedef struct opts {
	int	fds[SBX_MAXFDS];	/* brokered: same number in the child */
	int	nfds;
	const char *priv;		/* the child's final privileges */
	char	*env[MAXENV + 1];
	int	nenv;
	rlim_t	nofile;
	char	**argv;			/* PROGRAM and its arguments */
} opts_t;

static void
die(const char *what)
{
	(void) fprintf(stderr, "solnix-sandbox-exec: %s: %s\n", what,
	    strerror(errno));
	exit(SBX_EXIT_SETUP);
}

static void
usage(void)
{
	(void) fprintf(stderr, "usage: solnix-sandbox-exec [--fd N]... "
	    "[--priv LIST] [--setenv NAME VALUE]... [--nofile N] "
	    "-- PROGRAM [ARG]...\n");
	exit(SBX_EXIT_SETUP);
}

static char *
mkenv(const char *name, const char *value)
{
	size_t n = strlen(name) + strlen(value) + 2;
	char *s = malloc(n);

	if (s == NULL)
		die("malloc");
	(void) snprintf(s, n, "%s=%s", name, value);
	return (s);
}

static void
addenv(opts_t *o, char *kv)
{
	if (o->nenv == MAXENV) {
		(void) fprintf(stderr, "solnix-sandbox-exec: too many --setenv\n");
		exit(SBX_EXIT_SETUP);
	}
	o->env[o->nenv++] = kv;
}

static int
parse_fd(const char *s)
{
	char *end;
	long v = strtol(s, &end, 10);

	if (*s == '\0' || *end != '\0' || v < 3 || v >= SBX_FD_CEILING ||
	    fcntl((int)v, F_GETFD) == -1) {
		(void) fprintf(stderr, "solnix-sandbox-exec: --fd %s: not an "
		    "open descriptor in [3, %d)\n", s, SBX_FD_CEILING);
		exit(SBX_EXIT_SETUP);
	}
	return ((int)v);
}

static void
parse(opts_t *o, int argc, char **argv)
{
	int i;

	(void) memset(o, 0, sizeof (*o));
	o->priv = "";
	o->nofile = 128;	/* above SBX_SYNC_FD */
	for (i = 1; i < argc; i++) {
		if (strcmp(argv[i], "--") == 0) {
			i++;
			break;
		} else if (strcmp(argv[i], "--fd") == 0 && i + 1 < argc) {
			if (o->nfds == SBX_MAXFDS)
				usage();
			o->fds[o->nfds++] = parse_fd(argv[++i]);
		} else if (strcmp(argv[i], "--priv") == 0 && i + 1 < argc) {
			o->priv = argv[++i];
		} else if (strcmp(argv[i], "--setenv") == 0 && i + 2 < argc) {
			addenv(o, mkenv(argv[i + 1], argv[i + 2]));
			i += 2;
		} else if (strcmp(argv[i], "--nofile") == 0 && i + 1 < argc) {
			o->nofile = (rlim_t)strtoul(argv[++i], NULL, 10);
		} else {
			usage();
		}
	}
	if (i >= argc || argv[i][0] != '/' || o->nofile <= SBX_SYNC_FD)
		usage();
	o->argv = &argv[i];
}

/*
 * A process contract for the child: no events are critical, and NOORPHAN
 * makes the kernel kill the contract's processes when this launcher, its
 * holder, exits or dies.  Returns the template fd, active for the next fork.
 */
static int
contract_template(void)
{
	int fd = open("/system/contract/process/template", O_RDWR);

	if (fd == -1)
		die("open process contract template");
	if (ct_tmpl_set_critical(fd, 0) != 0 ||
	    ct_tmpl_set_informative(fd, 0) != 0 ||
	    ct_pr_tmpl_set_fatal(fd, CT_PR_EV_HWERR) != 0 ||
	    ct_pr_tmpl_set_param(fd, CT_PR_NOORPHAN) != 0 ||
	    ct_tmpl_activate(fd) != 0)
		die("process contract template");
	return (fd);
}

static void
child_limit(int resource, rlim_t value)
{
	struct rlimit rl = { value, value };

	if (setrlimit(resource, &rl) != 0)
		_exit(SBX_EXIT_SETUP);
}

/*
 * The forked child: everything except the privilege drop itself, which
 * must wait until ld.so.1 has mapped PROGRAM's libraries.  Never returns.
 */
static void
child(opts_t *o, int sync)
{
	secflagdelta_t sf;
	priv_set_t *inh;
	char fdstr[16];

	if (setsid() == -1)
		_exit(SBX_EXIT_SETUP);
	(void) memset(&sf, 0, sizeof (sf));
	secflag_set(&sf.psd_add, PROC_SEC_ASLR);
	secflag_set(&sf.psd_add, PROC_SEC_NOEXECSTACK);
	if (psecflags(P_PID, P_MYID, PSF_INHERIT, &sf) != 0)
		_exit(SBX_EXIT_SETUP);

	/*
	 * 0-2 and the sync socket at SBX_SYNC_FD, above every brokered
	 * number; nothing else crosses exec.  The --fd descriptors arrive
	 * over the socket after the drop.
	 */
	if (dup2(sync, SBX_SYNC_FD) == -1)
		_exit(SBX_EXIT_SETUP);
	for (int fd = 3; fd < SBX_SYNC_FD; fd++)
		(void) close(fd);
	closefrom(SBX_SYNC_FD + 1);
	child_limit(RLIMIT_CORE, 0);
	child_limit(RLIMIT_NOFILE, o->nofile);

	(void) snprintf(fdstr, sizeof (fdstr), "%d", SBX_SYNC_FD);
	addenv(o, mkenv(SBX_ENV_SYNC, fdstr));
	addenv(o, mkenv(SBX_ENV_PRIV, o->priv));
	addenv(o, mkenv("LD_PRELOAD_64", DROPLIB));
	addenv(o, mkenv("LD_NOLAZYLOAD", "1"));
	o->env[o->nenv] = NULL;

	inh = priv_str_to_set("file_read,proc_secflags", ",", NULL);
	if (inh == NULL || setppriv(PRIV_SET, PRIV_INHERITABLE, inh) != 0)
		_exit(SBX_EXIT_SETUP);
	(void) execve(o->argv[0], o->argv, o->env);
	(void) fprintf(stderr, "solnix-sandbox-exec: exec %s: %s\n",
	    o->argv[0], strerror(errno));
	_exit(127);
}

/*
 * True when each of the child's privilege sets (E, I, P, L), as /proc shows
 * them, is within want.  This is the check that does not trust the child.
 */
static int
child_privs_within(pid_t pid, const priv_set_t *want)
{
	char path[64], buf[4096];
	prpriv_t *pp = (prpriv_t *)buf;
	ssize_t n;
	uint32_t i;
	int fd, ok = 1;
	priv_set_t *set = priv_allocset();

	(void) snprintf(path, sizeof (path), "/proc/%d/priv", (int)pid);
	if (set == NULL || (fd = open(path, O_RDONLY)) == -1)
		return (0);
	n = read(fd, buf, sizeof (buf));
	(void) close(fd);
	if (n < (ssize_t)sizeof (prpriv_t) || pp->pr_nsets < 4 ||
	    (size_t)n < PRIV_PRPRIV_SIZE(pp)) {
		priv_freeset(set);
		return (0);
	}
	for (i = 0; i < pp->pr_nsets; i++) {
		(void) memcpy(set, &pp->pr_sets[i * pp->pr_setsize],
		    pp->pr_setsize * sizeof (priv_chunk_t));
		if (!priv_issubset(set, want))
			ok = 0;
	}
	priv_freeset(set);
	return (ok);
}

/* Send the brokered descriptors with their target numbers as the payload. */
static int
send_fds(int sock, const opts_t *o)
{
	char cbuf[CMSG_SPACE(sizeof (int) * SBX_MAXFDS)];
	sbx_msg_t m;
	struct iovec iov = { &m, sizeof (m) };
	struct msghdr mh;
	struct cmsghdr *c;

	(void) memset(&m, 0, sizeof (m));
	(void) memset(&mh, 0, sizeof (mh));
	m.nfds = o->nfds;
	(void) memcpy(m.target, o->fds, sizeof (int) * o->nfds);
	mh.msg_iov = &iov;
	mh.msg_iovlen = 1;
	if (o->nfds > 0) {
		mh.msg_control = cbuf;
		mh.msg_controllen = CMSG_SPACE(sizeof (int) * o->nfds);
		c = CMSG_FIRSTHDR(&mh);
		c->cmsg_level = SOL_SOCKET;
		c->cmsg_type = SCM_RIGHTS;
		c->cmsg_len = CMSG_LEN(sizeof (int) * o->nfds);
		(void) memcpy(CMSG_DATA(c), o->fds, sizeof (int) * o->nfds);
	}
	return (sendmsg(sock, &mh, 0) == (ssize_t)sizeof (m) ? 0 : -1);
}

static int
exit_status(int st)
{
	if (WIFEXITED(st))
		return (WEXITSTATUS(st));
	if (WIFSIGNALED(st))
		return (128 + WTERMSIG(st));
	return (SBX_EXIT_SETUP);
}

int
main(int argc, char **argv)
{
	opts_t o;
	int sv[2], tmpl, st, i;
	char ack = 0;
	priv_set_t *want;
	pid_t pid;

	parse(&o, argc, argv);
	want = priv_str_to_set(o.priv, ",", NULL);
	if (want == NULL) {
		(void) fprintf(stderr, "solnix-sandbox-exec: --priv '%s': not a "
		    "privilege list\n", o.priv);
		return (SBX_EXIT_SETUP);
	}
	if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) != 0)
		die("socketpair");
	tmpl = contract_template();
	if ((pid = fork()) == -1)
		die("fork");
	if (pid == 0) {
		(void) close(sv[0]);
		child(&o, sv[1]);
	}
	(void) ct_tmpl_clear(tmpl);
	(void) close(tmpl);
	(void) close(sv[1]);

	/* Phase 2: the drop is reported, verified from outside, then fed. */
	if (read(sv[0], &ack, 1) != 1 || ack != SBX_ACK_DROPPED ||
	    !child_privs_within(pid, want) || send_fds(sv[0], &o) != 0) {
		(void) fprintf(stderr, "solnix-sandbox-exec: %s did not drop "
		    "to '%s'; killed\n", o.argv[0], o.priv);
		(void) kill(pid, SIGKILL);
		(void) waitpid(pid, &st, 0);
		return (SBX_EXIT_SETUP);
	}
	for (i = 0; i < o.nfds; i++)
		(void) close(o.fds[i]);
	(void) close(sv[0]);
	while (waitpid(pid, &st, 0) == -1) {
		if (errno != EINTR)
			die("waitpid");
	}
	return (exit_status(st));
}
