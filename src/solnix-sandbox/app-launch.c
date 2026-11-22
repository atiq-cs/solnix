/*
 * solnix-app-launch -- start an app with an identity it can't change.
 *
 *   pfexec solnix-app-launch APP-ID PROGRAM [ARG]...
 *
 * The app runs in a new process contract whose service FMRI is
 * "app:/APP-ID" (app-id.h).  Setting that FMRI needs contract_identity,
 * which an ordinary user has only for this program, through the RBAC entry
 * the solnix module installs (exec_attr: "Basic Solaris User ...
 * privs=contract_identity"), so it must run under pfexec.  The launcher
 * drops contract_identity, and clears the pfexec flag pfexec set, before it
 * execs PROGRAM.  An app then can't run the launcher under pfexec at all:
 * the kernel refuses an exec that would grant a privilege outside the
 * caller's limit set (measured: EACCES).
 *
 * A caller that already runs in an app contract is refused: otherwise an
 * app could pfexec this launcher and start itself again under another
 * app's id.  The user who launches an app does choose its id; what the id
 * protects is one app from another, not an app from its user.
 *
 * The launcher stays as the contract's holder until the app exits, and
 * exits with its status, so the contract and its id last as long as any
 * process of the app.
 */
#include <sys/types.h>
#include <sys/contract/process.h>
#include <sys/wait.h>
#include <errno.h>
#include <fcntl.h>
#include <libcontract.h>
#include <priv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "app-id.h"

#define	EXIT_SETUP	126

static void
die(const char *what, int err)
{
	(void) fprintf(stderr, "solnix-app-launch: %s: %s\n", what,
	    strerror(err));
	exit(EXIT_SETUP);
}

/* The template for the app's contract, active for the next fork. */
static int
app_template(const char *id)
{
	char fmri[sizeof (SOLNIX_APP_FMRI_PREFIX) + SOLNIX_APP_ID_MAX];
	int fd = open("/system/contract/process/template", O_RDWR);
	int r;

	if (fd == -1)
		die("open process contract template", errno);
	(void) snprintf(fmri, sizeof (fmri), "%s%s", SOLNIX_APP_FMRI_PREFIX,
	    id);
	if ((r = ct_pr_tmpl_set_svc_fmri(fd, fmri)) != 0)
		die("set the contract's FMRI (run under pfexec?)", r);
	if ((r = ct_tmpl_set_critical(fd, 0)) != 0 ||
	    (r = ct_tmpl_set_informative(fd, 0)) != 0 ||
	    (r = ct_pr_tmpl_set_fatal(fd, CT_PR_EV_HWERR)) != 0 ||
	    (r = ct_pr_tmpl_set_param(fd, CT_PR_INHERIT)) != 0 ||
	    (r = ct_tmpl_activate(fd)) != 0)
		die("process contract template", r);
	return (fd);
}

/*
 * Take contract_identity out of every set, so the app never holds it, and
 * clear the pfexec flag so the app's execs are plain ones.
 */
static void
drop_identity(void)
{
	priv_set_t *s = priv_allocset();

	if (s == NULL)
		die("priv_allocset", errno);
	priv_emptyset(s);
	(void) priv_addset(s, PRIV_CONTRACT_IDENTITY);
	if (setppriv(PRIV_OFF, PRIV_PERMITTED, s) != 0 ||
	    setppriv(PRIV_OFF, PRIV_INHERITABLE, s) != 0 ||
	    setppriv(PRIV_OFF, PRIV_LIMIT, s) != 0)
		die("drop contract_identity", errno);
	priv_freeset(s);
	if (setpflags(PRIV_PFEXEC, 0) != 0)
		die("clear the pfexec flag", errno);
}

int
main(int argc, char **argv)
{
	char own[SOLNIX_APP_ID_MAX + 1];
	int tmpl, st, r;
	pid_t pid;

	if (argc < 3 || argv[2][0] != '/') {
		(void) fprintf(stderr, "usage: pfexec solnix-app-launch APP-ID "
		    "/PROGRAM [ARG]...\n");
		return (EXIT_SETUP);
	}
	if (!solnix_app_id_valid(argv[1])) {
		(void) fprintf(stderr, "solnix-app-launch: '%s' is not an app "
		    "id (reverse-DNS, like org.example.App)\n", argv[1]);
		return (EXIT_SETUP);
	}
	if ((r = solnix_app_id_of_pid(getpid(), own, sizeof (own))) != 0) {
		if (r == -1)
			die("read own contract", errno);
		(void) fprintf(stderr, "solnix-app-launch: refused: the caller "
		    "is app %s, and an app can't start another app id\n", own);
		return (EXIT_SETUP);
	}

	tmpl = app_template(argv[1]);
	if ((pid = fork()) == -1)
		die("fork", errno);
	if (pid == 0) {
		drop_identity();
		(void) execv(argv[2], &argv[2]);
		(void) fprintf(stderr, "solnix-app-launch: exec %s: %s\n",
		    argv[2], strerror(errno));
		_exit(127);
	}
	(void) ct_tmpl_clear(tmpl);
	(void) close(tmpl);
	drop_identity();
	while (waitpid(pid, &st, 0) == -1) {
		if (errno != EINTR)
			die("waitpid", errno);
	}
	if (WIFEXITED(st))
		return (WEXITSTATUS(st));
	return (WIFSIGNALED(st) ? 128 + WTERMSIG(st) : EXIT_SETUP);
}
