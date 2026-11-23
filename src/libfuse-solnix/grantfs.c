/*
 * grantfs.c -- a test file system for libfuse-solnix: a read-only view of the regular files in
 * DIR whose names are listed, one per line, in GRANTS.  GRANTS is read again on every lookup and
 * readdir, so editing it grants or revokes a file at once; that is the document portal's shape in
 * miniature, without D-Bus.
 *
 *   grantfs DIR GRANTS MOUNTPOINT
 *
 * Runs until SIGTERM or SIGINT, then unmounts.
 */
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "fuse_lowlevel.h"

static const char *dir, *grants;
static struct fuse_session *se;

/* 1 when name is listed in GRANTS (and is a plain name). */
static int
granted(const char *name)
{
	char line[NAME_MAX + 2];
	FILE *f;
	int ok = 0;

	if (strchr(name, '/') != NULL || strcmp(name, ".") == 0 || strcmp(name, "..") == 0)
		return (0);
	if ((f = fopen(grants, "r")) == NULL)
		return (0);
	while (!ok && fgets(line, sizeof (line), f) != NULL) {
		line[strcspn(line, "\n")] = '\0';
		ok = strcmp(line, name) == 0;
	}
	(void) fclose(f);
	return (ok);
}

/* Inode numbers: the root is FUSE_ROOT_ID; a file is its backing inode number (never 1 on ZFS). */
static int
stat_name(const char *name, struct stat *st)
{
	char path[PATH_MAX];

	(void) snprintf(path, sizeof (path), "%s/%s", dir, name);
	if (lstat(path, st) != 0)
		return (errno);
	if (!S_ISREG(st->st_mode) || st->st_ino == FUSE_ROOT_ID)
		return (ENOENT);
	st->st_mode &= ~(mode_t)0222;
	return (0);
}

/* The granted name whose backing inode is ino; 0 or an errno. */
static int
name_of(fuse_ino_t ino, char *name, size_t len)
{
	struct dirent *de;
	struct stat st;
	DIR *d = opendir(dir);
	int err = ENOENT;

	if (d == NULL)
		return (errno);
	while ((de = readdir(d)) != NULL) {
		if (granted(de->d_name) && stat_name(de->d_name, &st) == 0 && st.st_ino == ino) {
			(void) snprintf(name, len, "%s", de->d_name);
			err = 0;
			break;
		}
	}
	(void) closedir(d);
	return (err);
}

static void
g_lookup(fuse_req_t req, fuse_ino_t parent, const char *name)
{
	struct fuse_entry_param e;
	int err;

	memset(&e, 0, sizeof (e));
	if (parent != FUSE_ROOT_ID || !granted(name)) {
		fuse_reply_err(req, ENOENT);
		return;
	}
	if ((err = stat_name(name, &e.attr)) != 0) {
		fuse_reply_err(req, err);
		return;
	}
	e.ino = e.attr.st_ino;
	fuse_reply_entry(req, &e);
}

static void
g_getattr(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
	char name[NAME_MAX + 1];
	struct stat st;
	int err;

	(void) fi;
	if (ino == FUSE_ROOT_ID) {
		if (stat(dir, &st) != 0) {
			fuse_reply_err(req, errno);
			return;
		}
		st.st_ino = FUSE_ROOT_ID;
		st.st_mode = S_IFDIR | 0500;
		fuse_reply_attr(req, &st, 0);
		return;
	}
	if ((err = name_of(ino, name, sizeof (name))) != 0 || (err = stat_name(name, &st)) != 0) {
		fuse_reply_err(req, err);
		return;
	}
	fuse_reply_attr(req, &st, 0);
}

static void
g_readdir(fuse_req_t req, fuse_ino_t ino, size_t size, off_t off, struct fuse_file_info *fi)
{
	struct dirent *de;
	struct stat st;
	char *buf, *p;
	size_t rem = size, n;
	off_t i = 0;
	DIR *d;

	(void) fi;
	if (ino != FUSE_ROOT_ID) {
		fuse_reply_err(req, ENOTDIR);
		return;
	}
	if ((d = opendir(dir)) == NULL || (buf = malloc(size)) == NULL) {
		if (d != NULL)
			(void) closedir(d);
		fuse_reply_err(req, ENOMEM);
		return;
	}
	p = buf;
	while ((de = readdir(d)) != NULL) {
		if (!granted(de->d_name) || stat_name(de->d_name, &st) != 0)
			continue;
		if (++i <= off)
			continue;
		n = fuse_add_direntry(req, p, rem, de->d_name, &st, i);
		if (n > rem)
			break;
		p += n;
		rem -= n;
	}
	(void) closedir(d);
	fuse_reply_buf(req, buf, size - rem);
	free(buf);
}

static void
g_open(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
	char name[NAME_MAX + 1], path[PATH_MAX];
	int err, fd;

	if ((fi->flags & O_ACCMODE) != O_RDONLY) {
		fuse_reply_err(req, EROFS);
		return;
	}
	if ((err = name_of(ino, name, sizeof (name))) != 0) {
		fuse_reply_err(req, err);
		return;
	}
	(void) snprintf(path, sizeof (path), "%s/%s", dir, name);
	if ((fd = open(path, O_RDONLY | O_NOFOLLOW)) < 0) {
		fuse_reply_err(req, errno);
		return;
	}
	fi->fh = (uint64_t)fd;
	fuse_reply_open(req, fi);
}

static void
g_read(fuse_req_t req, fuse_ino_t ino, size_t size, off_t off, struct fuse_file_info *fi)
{
	struct fuse_bufvec b = FUSE_BUFVEC_INIT(size);

	(void) ino;
	b.buf[0].flags = FUSE_BUF_IS_FD | FUSE_BUF_FD_SEEK;
	b.buf[0].fd = (int)fi->fh;
	b.buf[0].pos = off;
	fuse_reply_data(req, &b, FUSE_BUF_SPLICE_MOVE);
}

static void
g_release(fuse_req_t req, fuse_ino_t ino, struct fuse_file_info *fi)
{
	(void) ino;
	(void) close((int)fi->fh);
	fuse_reply_err(req, 0);
}

static void
g_access(fuse_req_t req, fuse_ino_t ino, int mask)
{
	(void) ino;
	fuse_reply_err(req, (mask & W_OK) ? EACCES : 0);
}

static void
g_statfs(fuse_req_t req, fuse_ino_t ino)
{
	struct statvfs v;

	(void) ino;
	if (statvfs(dir, &v) != 0)
		fuse_reply_err(req, errno);
	else
		fuse_reply_statfs(req, &v);
}

static const struct fuse_lowlevel_ops ops = {
	.lookup = g_lookup,
	.getattr = g_getattr,
	.readdir = g_readdir,
	.open = g_open,
	.read = g_read,
	.release = g_release,
	.access = g_access,
	.statfs = g_statfs,
};

/* Invalidate the root whenever GRANTS changes, as the portal does on a grant or a revocation. */
static void *
watcher(void *arg)
{
	struct timespec last = { 0, 0 };
	struct stat st;

	(void) arg;
	for (;;) {
		if (stat(grants, &st) == 0 && (st.st_mtim.tv_sec != last.tv_sec ||
		    st.st_mtim.tv_nsec != last.tv_nsec)) {
			last = st.st_mtim;
			(void) fuse_lowlevel_notify_inval_inode(se, FUSE_ROOT_ID, 0, 0);
		}
		(void) usleep(50000);
	}
	return (NULL);
}

static void *
waiter(void *arg)
{
	sigset_t *set = arg;
	int sig;

	(void) sigwait(set, &sig);
	fuse_session_exit(se);
	return (NULL);
}

int
main(int argc, char **argv)
{
	char *fargv[] = { argv[0], NULL };
	struct fuse_args args = FUSE_ARGS_INIT(1, fargv);
	sigset_t set;
	pthread_t t;

	if (argc != 4) {
		(void) fprintf(stderr, "usage: grantfs DIR GRANTS MOUNTPOINT\n");
		return (2);
	}
	dir = argv[1];
	grants = argv[2];
	(void) sigemptyset(&set);
	(void) sigaddset(&set, SIGTERM);
	(void) sigaddset(&set, SIGINT);
	(void) pthread_sigmask(SIG_BLOCK, &set, NULL);
	if ((se = fuse_session_new(&args, &ops, sizeof (ops), NULL)) == NULL)
		return (1);
	if (fuse_session_mount(se, argv[3]) != 0) {
		(void) fprintf(stderr, "grantfs: mount failed\n");
		return (1);
	}
	(void) printf("mounted\n");
	(void) fflush(stdout);
	(void) pthread_create(&t, NULL, waiter, &set);
	(void) pthread_create(&t, NULL, watcher, NULL);
	(void) fuse_session_loop_mt(se, NULL);
	fuse_session_unmount(se);
	fuse_session_destroy(se);
	return (0);
}
