/*
 * test-afunix-pollout.c: a writer waiting for POLLOUT on a full AF_UNIX stream socket must wake when another
 * thread drains the peer.
 *
 * For each transport (AF_UNIX SOCK_STREAM socketpair, pipe, TCP loopback) and each wait mechanism (poll(2),
 * /dev/poll, event ports), fill the writer's buffer with non-blocking writes until EAGAIN, start a thread that
 * sleeps 200 ms and then drains the reader, and wait up to 2 s for POLLOUT on the writer.  A blocking write(2)
 * on a full socket is checked the same way.  Prints one PASS/FAIL line per case.  Exit 0 if every case passes,
 * 1 if any case fails, 2 on a setup error.
 * Regression check for scripts/patches/0022-tl-afunix-pollout-wakeup.patch (found by chr8, 2026-11-21).
 */
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <port.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/devpoll.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#define	WAIT_MS	2000

static int failures;

/* Print the reason for a setup failure and exit 2: the test could not run, which is not a FAIL. */
static void
die(const char *what)
{
	(void) printf("SETUP ERROR: %s: %s\n", what, strerror(errno));
	exit(2);
}

static void
set_nonblock(int fd)
{
	if (fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) == -1)
		die("fcntl O_NONBLOCK");
}

/* Make a connected TCP pair over 127.0.0.1 on an ephemeral port. */
static void
tcp_pair(int sv[2])
{
	struct sockaddr_in sin;
	socklen_t len = sizeof (sin);
	int ls = socket(AF_INET, SOCK_STREAM, 0);

	(void) memset(&sin, 0, sizeof (sin));
	sin.sin_family = AF_INET;
	sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (ls == -1 || bind(ls, (struct sockaddr *)&sin, sizeof (sin)) == -1 ||
	    listen(ls, 1) == -1 || getsockname(ls, (struct sockaddr *)&sin, &len) == -1)
		die("tcp listen");
	if ((sv[1] = socket(AF_INET, SOCK_STREAM, 0)) == -1 ||
	    connect(sv[1], (struct sockaddr *)&sin, sizeof (sin)) == -1 ||
	    (sv[0] = accept(ls, NULL, NULL)) == -1)
		die("tcp connect");
	(void) close(ls);
}

/*
 * Make a pair of the given kind: sv[0] is the reader, sv[1] the writer.  Both ends are non-blocking, and the
 * writer is filled until write(2) says EAGAIN.  The writer must then not be writable, or the test proves nothing.
 */
static void
make_full_pair(const char *kind, int sv[2])
{
	char buf[1024] = { 0 };
	struct pollfd pf;

	if (strcmp(kind, "unix") == 0) {
		if (socketpair(AF_UNIX, SOCK_STREAM, 0, sv) == -1)
			die("socketpair");
	} else if (strcmp(kind, "pipe") == 0) {
		if (pipe(sv) == -1)
			die("pipe");
	} else {
		tcp_pair(sv);
	}
	set_nonblock(sv[0]);
	set_nonblock(sv[1]);
	while (write(sv[1], buf, sizeof (buf)) > 0)
		continue;
	if (errno != EAGAIN)
		die("fill write");
	pf.fd = sv[1];
	pf.events = POLLOUT;
	pf.revents = 0;
	if (poll(&pf, 1, 0) != 0) {
		errno = 0;
		die("writer still writable after the fill");
	}
}

/*
 * Drainer thread: sleep 200 ms, then read the reader end once until EAGAIN, as Chromium's IOWatcherFdTest.Write
 * does.  Note that on an AF_UNIX stream socket this leaves data in flight inside tl: the writer has room again
 * (poll(..., 0) says POLLOUT), and that state must wake a waiting writer.
 */
static void *
drainer(void *arg)
{
	int fd = *(int *)arg;
	char buf[4096];

	(void) usleep(200000);
	while (read(fd, buf, sizeof (buf)) > 0)
		continue;
	return (NULL);
}

/* Wait for POLLOUT on fd with the named mechanism; return 1 if it arrived within WAIT_MS, 0 if not. */
static int
wait_pollout(const char *how, int fd)
{
	if (strcmp(how, "poll") == 0) {
		struct pollfd pf = { fd, POLLOUT, 0 };
		return (poll(&pf, 1, WAIT_MS) == 1 && (pf.revents & POLLOUT));
	}
	if (strcmp(how, "devpoll") == 0) {
		struct pollfd pf = { fd, POLLOUT, 0 }, out;
		struct dvpoll dp = { &out, 1, WAIT_MS, NULL };
		int dpfd = open("/dev/poll", O_RDWR), n;

		if (dpfd == -1 || write(dpfd, &pf, sizeof (pf)) != sizeof (pf))
			die("/dev/poll");
		n = ioctl(dpfd, DP_POLL, &dp);
		(void) close(dpfd);
		return (n == 1 && (out.revents & POLLOUT));
	} else {
		port_event_t pe;
		timespec_t ts = { WAIT_MS / 1000, 0 };
		int port = port_create(), n;

		if (port == -1 || port_associate(port, PORT_SOURCE_FD, fd, POLLOUT, NULL) == -1)
			die("event port");
		n = port_get(port, &pe, &ts);
		(void) close(port);
		return (n == 0 && (pe.portev_events & POLLOUT));
	}
}

static void
report(const char *kind, const char *how, int ok)
{
	(void) printf("%s %s/%s\n", ok ? "PASS" : "FAIL", kind, how);
	if (!ok)
		failures++;
}

/* One case: a full pair of this kind, a drainer, and a wait for POLLOUT by this mechanism. */
static void
run_wait_case(const char *kind, const char *how)
{
	int sv[2];
	pthread_t t;
	int ok;

	make_full_pair(kind, sv);
	if (pthread_create(&t, NULL, drainer, &sv[0]) != 0)
		die("pthread_create");
	ok = wait_pollout(how, sv[1]);
	(void) pthread_join(t, NULL);
	report(kind, how, ok);
	(void) close(sv[0]);
	(void) close(sv[1]);
}

static void
on_alarm(int sig)
{
	(void) sig;
}

/* A blocking write(2) on a full AF_UNIX stream socket must complete once the peer drains. */
static void
run_blocking_write(void)
{
	struct sigaction sa;
	int sv[2];
	pthread_t t;
	ssize_t n;

	(void) memset(&sa, 0, sizeof (sa));
	sa.sa_handler = on_alarm;
	(void) sigaction(SIGALRM, &sa, NULL);	/* no SA_RESTART: the alarm interrupts a stuck write */
	make_full_pair("unix", sv);
	(void) fcntl(sv[1], F_SETFL, fcntl(sv[1], F_GETFL) & ~O_NONBLOCK);
	if (pthread_create(&t, NULL, drainer, &sv[0]) != 0)
		die("pthread_create");
	(void) alarm(WAIT_MS / 1000 + 1);
	n = write(sv[1], "x", 1);
	(void) alarm(0);
	(void) pthread_join(t, NULL);
	report("unix", "blocking-write", n == 1);
	(void) close(sv[0]);
	(void) close(sv[1]);
}

int
main(void)
{
	const char *kinds[] = { "unix", "pipe", "tcp" };
	const char *hows[] = { "poll", "devpoll", "port" };

	(void) setvbuf(stdout, NULL, _IOLBF, 0);
	for (int k = 0; k < 3; k++)
		for (int h = 0; h < 3; h++)
			run_wait_case(kinds[k], hows[h]);
	run_blocking_write();
	return (failures == 0 ? 0 : 1);
}
