/*
 * fuse-mount.c -- solnix-fuse-mount: mount (or unmount) a libfuse-solnix server for its owner.
 *
 *   solnix-fuse-mount mount  127.0.0.1:PORT MOUNTPOINT
 *   solnix-fuse-mount umount 127.0.0.1:PORT MOUNTPOINT
 *
 * libfuse-solnix runs as an ordinary user, but mounting NFS takes the sys_mount and net_privaddr
 * privileges.  modules/config/solnix-document-portal.nix grants exactly those two to this program
 * through pfexec(1) (an exec_attr line), and this program spends them on one thing: the caller's own
 * loopback server, on the caller's own $XDG_RUNTIME_DIR/doc.  It refuses
 *
 *   - a server other than 127.0.0.1, or a port whose listener isn't the caller's (getpeerucred(3C)
 *     on the connecting socket names the listening process);
 *   - a mount point other than $XDG_RUNTIME_DIR/doc, where $XDG_RUNTIME_DIR must be a directory the
 *     caller owns with no group or other access, and doc a directory the caller owns (the kernel
 *     checks that last one again: with sys_mount alone, secpolicy_fs_common() lets a user mount only
 *     on a directory they own, and makes the mount nosuid);
 *   - for umount, anything but an NFS mount of 127.0.0.1 on exactly that directory.
 *
 * The mount runs /usr/sbin/mount with a fixed option set and an empty environment.
 */
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <ucred.h>
#include <priv.h>
#include <zone.h>
#include <sys/mnttab.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <netinet/in.h>
#include <arpa/inet.h>

#define SERVER_HOST "127.0.0.1"

static void
die(const char *what, const char *detail)
{
	(void) fprintf(stderr, "solnix-fuse-mount: %s%s%s\n", what, detail != NULL ? ": " : "",
	    detail != NULL ? detail : "");
	exit(1);
}

/* The port of "127.0.0.1:PORT"; dies on any other server. */
static int
parse_server(const char *server)
{
	const char *colon = strrchr(server, ':');
	char *end;
	long port;

	if (colon == NULL || (size_t)(colon - server) != strlen(SERVER_HOST) ||
	    strncmp(server, SERVER_HOST, strlen(SERVER_HOST)) != 0)
		die("the server must be " SERVER_HOST ":PORT", server);
	errno = 0;
	port = strtol(colon + 1, &end, 10);
	if (errno != 0 || *end != '\0' || port < IPPORT_RESERVED || port > 65535)
		die("bad port", colon + 1);
	return ((int)port);
}

/* Die unless 127.0.0.1:port is listened on by a process running as uid. */
static void
check_port_owner(int port, uid_t uid)
{
	struct sockaddr_in sin;
	ucred_t *uc = NULL;
	int fd;

	memset(&sin, 0, sizeof (sin));
	sin.sin_family = AF_INET;
	sin.sin_port = htons((uint16_t)port);
	sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if ((fd = socket(AF_INET, SOCK_STREAM, 0)) < 0)
		die("socket", strerror(errno));
	if (connect(fd, (struct sockaddr *)&sin, sizeof (sin)) != 0)
		die("nothing listens on that port", strerror(errno));
	if (getpeerucred(fd, &uc) != 0)
		die("getpeerucred", strerror(errno));
	if (ucred_geteuid(uc) != uid || ucred_getzoneid(uc) != getzoneid())
		die("that port belongs to another user", NULL);
	ucred_free(uc);
	(void) close(fd);
}

/* Die unless path is a real directory (not a symlink) owned by uid. */
static void
check_own_dir(const char *path, uid_t uid, int private)
{
	struct stat st;

	if (lstat(path, &st) != 0)
		die(path, strerror(errno));
	if (!S_ISDIR(st.st_mode))
		die("not a directory", path);
	if (st.st_uid != uid)
		die("not the caller's directory", path);
	if (private && (st.st_mode & 077) != 0)
		die("XDG_RUNTIME_DIR is open to others", path);
}

/* The only allowed mount point, $XDG_RUNTIME_DIR/doc, resolved; dies when mp names another. */
static char *
check_mountpoint(const char *mp, uid_t uid)
{
	const char *rd = getenv("XDG_RUNTIME_DIR");
	char rdreal[PATH_MAX], mpreal[PATH_MAX], want[PATH_MAX];

	if (rd == NULL || rd[0] != '/')
		die("XDG_RUNTIME_DIR must be set to an absolute path", NULL);
	if (realpath(rd, rdreal) == NULL)
		die(rd, strerror(errno));
	check_own_dir(rdreal, uid, 1);
	if (snprintf(want, sizeof (want), "%s/doc", rdreal) >= (int)sizeof (want))
		die("path too long", rd);
	if (realpath(mp, mpreal) == NULL)
		die(mp, strerror(errno));
	if (strcmp(mpreal, want) != 0)
		die("the mount point must be $XDG_RUNTIME_DIR/doc", mp);
	check_own_dir(want, uid, 0);
	return (strdup(want));
}

/* 1 when mnttab has an NFS mount of SERVER_HOST on exactly mp. */
static int
is_our_mount(const char *mp)
{
	struct mnttab m;
	FILE *f = fopen(MNTTAB, "r");
	int found = 0;

	if (f == NULL)
		die(MNTTAB, strerror(errno));
	while (getmntent(f, &m) == 0) {
		if (strcmp(m.mnt_mountp, mp) == 0 && strcmp(m.mnt_fstype, "nfs") == 0 &&
		    strncmp(m.mnt_special, SERVER_HOST ":", strlen(SERVER_HOST) + 1) == 0)
			found = 1;
	}
	(void) fclose(f);
	return (found);
}

static void
run(char *const argv[])
{
	char *envp[] = { "PATH=/usr/sbin:/usr/bin", NULL };

	(void) execve(argv[0], argv, envp);
	die(argv[0], strerror(errno));
}

int
main(int argc, char **argv)
{
	uid_t uid = getuid();
	char opts[160], special[64];
	char *mp;
	int port;

	if (argc != 4)
		die("usage: solnix-fuse-mount mount|umount 127.0.0.1:PORT MOUNTPOINT", NULL);
	port = parse_server(argv[2]);
	mp = check_mountpoint(argv[3], uid);
	if (mp == NULL)
		die("out of memory", NULL);

	if (strcmp(argv[1], "umount") == 0) {
		char *um[] = { "/usr/sbin/umount", "-f", mp, NULL };

		if (!is_our_mount(mp))
			die("not a libfuse-solnix mount", mp);
		run(um);
	}
	if (strcmp(argv[1], "mount") != 0)
		die("unknown verb", argv[1]);
	check_port_owner(port, uid);
	if (is_our_mount(mp))
		die("already mounted", mp);
	/*
	 * public: find the root with a WebNFS LOOKUP (no rpcbind, no MOUNT protocol); noac: no
	 * attribute cache, so a revoked grant disappears at the next lookup; soft: a dead server
	 * returns errors instead of hanging its callers.
	 */
	(void) snprintf(opts, sizeof (opts), "vers=3,proto=tcp,public,port=%d,noac,soft,retrans=2,"
	    "timeo=50,nosuid,noxattr", port);
	(void) snprintf(special, sizeof (special), SERVER_HOST ":/");
	{
		char *mnt[] = { "/usr/sbin/mount", "-F", "nfs", "-o", opts, special, mp, NULL };

		run(mnt);
	}
	return (1);
}
