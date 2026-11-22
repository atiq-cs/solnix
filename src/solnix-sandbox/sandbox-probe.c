/*
 * sandbox-probe -- the self-test's stand-in for a validator.  Run as
 *
 *   solnix-sandbox-exec --fd N -- sandbox-probe N PATH
 *
 * it reads descriptor N to the end and tries to open PATH, then prints one
 * line: "read <bytes> open <errno name|ok> E=<set> L=<set>".  Under the
 * sandbox the read must work and the open must fail with EACCES; with the
 * same command run directly (the control) both work.  "sandbox-probe env"
 * prints the environment, one variable per line.
 */
#include <errno.h>
#include <fcntl.h>
#include <priv.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

extern char **environ;

static const char *
set_str(priv_ptype_t which)
{
	priv_set_t *s = priv_allocset();
	char *str;

	if (s == NULL || getppriv(which, s) != 0)
		return ("?");
	if (priv_isemptyset(s))
		return ("none");
	str = priv_set_to_str(s, ',', PRIV_STR_SHORT);
	return (str == NULL ? "?" : str);
}

int
main(int argc, char **argv)
{
	char buf[4096];
	ssize_t n;
	long total = 0;
	int fd;
	const char *how = "ok";

	if (argc == 2 && strcmp(argv[1], "env") == 0) {
		for (char **e = environ; *e != NULL; e++)
			(void) printf("%s\n", *e);
		return (0);
	}
	if (argc != 3) {
		(void) fprintf(stderr, "usage: sandbox-probe FD PATH\n");
		return (2);
	}
	fd = atoi(argv[1]);
	while ((n = read(fd, buf, sizeof (buf))) > 0)
		total += n;
	if (n < 0)
		total = -errno;
	if ((fd = open(argv[2], O_RDONLY)) == -1)
		how = errno == EACCES ? "EACCES" : strerror(errno);
	else
		(void) close(fd);
	(void) printf("read %ld open %s E=%s L=%s\n", total, how,
	    set_str(PRIV_EFFECTIVE), set_str(PRIV_LIMIT));
	return (0);
}
