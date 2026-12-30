/*
 * fuse-session.c -- the libfuse side of libfuse-solnix: the reply calls, buffers, directory
 * entries, and the session's life (mount, loop, exit, unmount).  nfs3-server.c turns NFS calls
 * into calls of the file system's operations; this file is what those operations call back.
 *
 * Mounting.  fuse_session_mount() starts the NFS server on 127.0.0.1 and then runs
 * solnix-fuse-mount under pfexec(1), which holds just enough privilege to mount that port on a
 * directory the caller owns (src/libfuse-solnix/fuse-mount.c).  The server must already answer
 * when the helper runs, because mount(8) looks up the root over NFS before it mounts.
 */
#include <errno.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#include <spawn.h>
#include <sys/wait.h>
#include <sys/socket.h>

#include "fuse-internal.h"

#ifndef SFUSE_MOUNT_HELPER
#error "SFUSE_MOUNT_HELPER: the path of solnix-fuse-mount"
#endif

/* An idle cached open is released after this long (NFS never tells us a file was closed). */
#define SFUSE_OPEN_IDLE_SECS 5

extern char **environ;

/* Requests. */

void
sfuse_req_init(struct fuse_req *req, struct fuse_session *se)
{
	memset(req, 0, sizeof (*req));
	req->se = se;
}

void
sfuse_req_done(struct fuse_req *req)
{
	free(req->data);
	req->data = NULL;
}

void *
fuse_req_userdata(fuse_req_t req)
{
	return (req->se->userdata);
}

int
fuse_reply_err(fuse_req_t req, int err)
{
	req->kind = SFUSE_ERR;
	req->err = err;
	return (0);
}

void
fuse_reply_none(fuse_req_t req)
{
	req->kind = SFUSE_NONE;
}

int
fuse_reply_entry(fuse_req_t req, const struct fuse_entry_param *e)
{
	req->kind = SFUSE_ENTRY;
	req->entry = *e;
	return (0);
}

int
fuse_reply_create(fuse_req_t req, const struct fuse_entry_param *e,
    const struct fuse_file_info *fi)
{
	req->kind = SFUSE_CREATE;
	req->entry = *e;
	req->fi = *fi;
	return (0);
}

int
fuse_reply_attr(fuse_req_t req, const struct stat *attr, double attr_timeout)
{
	(void) attr_timeout;
	req->kind = SFUSE_ATTR;
	req->attr = *attr;
	return (0);
}

int
fuse_reply_open(fuse_req_t req, const struct fuse_file_info *fi)
{
	req->kind = SFUSE_OPEN;
	req->fi = *fi;
	return (0);
}

int
fuse_reply_write(fuse_req_t req, size_t count)
{
	req->kind = SFUSE_WRITE;
	req->count = count;
	return (0);
}

int
fuse_reply_statfs(fuse_req_t req, const struct statvfs *stbuf)
{
	req->kind = SFUSE_STATFS;
	req->stv = *stbuf;
	return (0);
}

int
fuse_reply_xattr(fuse_req_t req, size_t count)
{
	req->kind = SFUSE_XATTR;
	req->count = count;
	return (0);
}

/* Keep a copy of a reply's bytes; a failed allocation turns the reply into ENOMEM. */
static int
reply_bytes(fuse_req_t req, enum sfuse_reply kind, const void *buf, size_t size)
{
	free(req->data);
	req->data = malloc(size + 1);
	if (req->data == NULL)
		return (fuse_reply_err(req, ENOMEM));
	if (size > 0)
		memcpy(req->data, buf, size);
	req->data[size] = '\0';
	req->len = size;
	req->kind = kind;
	return (0);
}

int
fuse_reply_buf(fuse_req_t req, const char *buf, size_t size)
{
	return (reply_bytes(req, SFUSE_BUF, buf, size));
}

int
fuse_reply_readlink(fuse_req_t req, const char *link)
{
	return (reply_bytes(req, SFUSE_READLINK, link, strlen(link)));
}

/* Buffers. */

size_t
fuse_buf_size(const struct fuse_bufvec *bufv)
{
	size_t i, size = 0;

	for (i = bufv->idx; i < bufv->count; i++)
		size += bufv->buf[i].size;
	return (size - bufv->off);
}

/* Move up to len bytes from one buffer to another; returns the count moved or -errno. */
static ssize_t
copy_one(const struct fuse_buf *dst, size_t doff, const struct fuse_buf *src, size_t soff,
    size_t len)
{
	char *tmp = NULL;
	const char *from;
	ssize_t n;

	if (src->flags & FUSE_BUF_IS_FD) {
		if ((tmp = malloc(len)) == NULL)
			return (-ENOMEM);
		n = pread(src->fd, tmp, len, src->pos + soff);
		if (n < 0) {
			n = -errno;
			free(tmp);
			return (n);
		}
		len = (size_t)n;
		from = tmp;
	} else {
		from = (const char *)src->mem + soff;
	}
	if (dst->flags & FUSE_BUF_IS_FD) {
		n = pwrite(dst->fd, from, len, dst->pos + doff);
		if (n < 0)
			n = -errno;
	} else {
		memcpy((char *)dst->mem + doff, from, len);
		n = (ssize_t)len;
	}
	free(tmp);
	return (n);
}

/* Copy as fuse_buf_copy() does; only single-buffer vectors occur in practice, so both sides walk. */
ssize_t
fuse_buf_copy(struct fuse_bufvec *dst, struct fuse_bufvec *src, enum fuse_buf_copy_flags flags)
{
	size_t copied = 0;
	ssize_t n;

	(void) flags;
	while (src->idx < src->count && dst->idx < dst->count) {
		const struct fuse_buf *s = &src->buf[src->idx], *d = &dst->buf[dst->idx];
		size_t len = s->size - src->off;

		if (d->size - dst->off < len)
			len = d->size - dst->off;
		n = copy_one(d, dst->off, s, src->off, len);
		if (n < 0)
			return (copied > 0 ? (ssize_t)copied : n);
		copied += (size_t)n;
		src->off += (size_t)n;
		dst->off += (size_t)n;
		if (src->off == s->size) {
			src->idx++;
			src->off = 0;
		}
		if (dst->off == d->size) {
			dst->idx++;
			dst->off = 0;
		}
		if ((size_t)n < len)
			break;
	}
	return ((ssize_t)copied);
}

int
fuse_reply_data(fuse_req_t req, struct fuse_bufvec *bufv, enum fuse_buf_copy_flags flags)
{
	size_t size = fuse_buf_size(bufv);
	char *mem = malloc(size + 1);
	struct fuse_bufvec dst = FUSE_BUFVEC_INIT(size);
	ssize_t n;
	int rc;

	if (mem == NULL)
		return (fuse_reply_err(req, ENOMEM));
	dst.buf[0].mem = mem;
	n = fuse_buf_copy(&dst, bufv, flags);
	if (n < 0) {
		free(mem);
		return (fuse_reply_err(req, (int)-n));
	}
	rc = reply_bytes(req, SFUSE_BUF, mem, (size_t)n);
	free(mem);
	return (rc);
}

/* Directory entries, in a private format only nfs3-server.c reads. */

size_t
fuse_add_direntry(fuse_req_t req, char *buf, size_t bufsize, const char *name,
    const struct stat *stbuf, off_t off)
{
	size_t namelen = strlen(name);
	size_t size = (sizeof (struct sfuse_dirent) + namelen + 7) & ~(size_t)7;
	struct sfuse_dirent d;

	(void) req;
	if (buf == NULL || size > bufsize)
		return (size);
	memset(&d, 0, sizeof (d));
	d.ino = stbuf != NULL ? (uint64_t)stbuf->st_ino : 0;
	d.type = stbuf != NULL ? ((uint32_t)stbuf->st_mode & S_IFMT) >> 12 : 0;
	d.off = (uint64_t)off;
	d.namelen = (uint32_t)namelen;
	memset(buf, 0, size);
	memcpy(buf, &d, sizeof (d));
	memcpy(buf + sizeof (d), name, namelen);
	return (size);
}

/* Inodes the server has handed out a file handle for (never removed: see README.md). */

int
sfuse_ino_known(struct fuse_session *se, fuse_ino_t ino, fuse_ino_t *parent, uint64_t *inval)
{
	struct sfuse_ino *i;
	int found = 0;

	pthread_mutex_lock(&se->lock);
	for (i = se->inodes[ino % SFUSE_INO_BUCKETS]; i != NULL; i = i->next) {
		if (i->ino == ino) {
			if (parent != NULL)
				*parent = i->parent;
			if (inval != NULL)
				*inval = i->inval_ns;
			found = 1;
			break;
		}
	}
	pthread_mutex_unlock(&se->lock);
	return (found);
}

void
sfuse_ino_add(struct fuse_session *se, fuse_ino_t ino, fuse_ino_t parent)
{
	struct sfuse_ino *i, **head = &se->inodes[ino % SFUSE_INO_BUCKETS];

	pthread_mutex_lock(&se->lock);
	for (i = *head; i != NULL; i = i->next) {
		if (i->ino == ino) {
			i->parent = parent;
			break;
		}
	}
	if (i == NULL && (i = calloc(1, sizeof (*i))) != NULL) {
		i->ino = ino;
		i->parent = parent;
		i->next = *head;
		*head = i;
	}
	pthread_mutex_unlock(&se->lock);
}

/* A stamp later than any before it, so a client sees each invalidation as a new mtime. */
static uint64_t
next_stamp(struct fuse_session *se)
{
	struct timespec ts;
	uint64_t now;

	clock_gettime(CLOCK_REALTIME, &ts);
	now = (uint64_t)ts.tv_sec * 1000000000ULL + (uint64_t)ts.tv_nsec;
	if (now <= se->last_inval_ns)
		now = se->last_inval_ns + 1;
	se->last_inval_ns = now;
	return (now);
}

/* Mark an inode changed, and its idle opens for release; called with se->lock held. */
static void
stamp_locked(struct fuse_session *se, fuse_ino_t ino)
{
	struct sfuse_ino *i;
	struct sfuse_open *o;

	for (i = se->inodes[ino % SFUSE_INO_BUCKETS]; i != NULL; i = i->next) {
		if (i->ino == ino)
			i->inval_ns = next_stamp(se);
	}
	for (o = se->opens; o != NULL; o = o->next) {
		if (o->ino == ino)
			o->last_used = 0;
	}
}

/*
 * The kernel's NFS client has no callback to drop a cached name, so an invalidation becomes a new
 * mtime on the directory: with noac the client fetches the attributes, sees the change, and purges
 * its name cache for that directory.  This never blocks, as libfuse's doesn't.
 */
int
fuse_lowlevel_notify_inval_entry(struct fuse_session *se, fuse_ino_t parent, const char *name,
    size_t namelen)
{
	(void) name;
	(void) namelen;
	pthread_mutex_lock(&se->lock);
	stamp_locked(se, parent);
	pthread_mutex_unlock(&se->lock);
	return (0);
}

int
fuse_lowlevel_notify_inval_inode(struct fuse_session *se, fuse_ino_t ino, off_t off, off_t len)
{
	(void) off;
	(void) len;
	pthread_mutex_lock(&se->lock);
	stamp_locked(se, ino);
	pthread_mutex_unlock(&se->lock);
	return (0);
}

/* Opens.  NFS has no open or close: READ and WRITE borrow a cached FUSE open of the inode. */

static int
open_fits(const struct sfuse_open *o, fuse_ino_t ino, int accmode)
{
	if (o->ino != ino || o->last_used == 0)
		return (0);
	return (o->accmode == accmode || o->accmode == O_RDWR);
}

void
sfuse_open_add(struct fuse_session *se, fuse_ino_t ino, const struct fuse_file_info *fi)
{
	struct sfuse_open *o = calloc(1, sizeof (*o));

	if (o == NULL) {
		struct fuse_req req;

		sfuse_req_init(&req, se);
		if (se->op.release != NULL)
			se->op.release(&req, ino, (struct fuse_file_info *)fi);
		sfuse_req_done(&req);
		return;
	}
	o->ino = ino;
	o->fi = *fi;
	o->accmode = fi->flags & O_ACCMODE;
	o->last_used = time(NULL);
	pthread_mutex_lock(&se->lock);
	o->next = se->opens;
	se->opens = o;
	pthread_mutex_unlock(&se->lock);
}

/* Borrow an open of ino good for accmode, opening one if none is cached; NULL sets *err. */
struct sfuse_open *
sfuse_open_get(struct fuse_session *se, fuse_ino_t ino, int accmode, int *err)
{
	struct sfuse_open *o;
	struct fuse_req req;

	pthread_mutex_lock(&se->lock);
	for (o = se->opens; o != NULL; o = o->next) {
		if (open_fits(o, ino, accmode)) {
			o->busy++;
			o->last_used = time(NULL);
			pthread_mutex_unlock(&se->lock);
			return (o);
		}
	}
	pthread_mutex_unlock(&se->lock);

	if (se->op.open == NULL) {
		*err = ENOSYS;
		return (NULL);
	}
	sfuse_req_init(&req, se);
	req.fi.flags = accmode;
	se->op.open(&req, ino, &req.fi);
	if (req.kind != SFUSE_OPEN) {
		*err = req.kind == SFUSE_ERR && req.err != 0 ? req.err : EIO;
		sfuse_req_done(&req);
		return (NULL);
	}
	req.fi.flags = accmode;
	sfuse_open_add(se, ino, &req.fi);
	sfuse_req_done(&req);
	return (sfuse_open_get(se, ino, accmode, err));
}

void
sfuse_open_put(struct fuse_session *se, struct sfuse_open *o)
{
	pthread_mutex_lock(&se->lock);
	o->busy--;
	pthread_mutex_unlock(&se->lock);
}

/* Release the opens idle past SFUSE_OPEN_IDLE_SECS (or invalidated), or every open when all is set. */
void
sfuse_open_reap(struct fuse_session *se, int all)
{
	struct sfuse_open **pp, *o, *dead = NULL;
	time_t now = time(NULL);

	pthread_mutex_lock(&se->lock);
	for (pp = &se->opens; (o = *pp) != NULL; ) {
		if (o->busy == 0 && (all || now - o->last_used >= SFUSE_OPEN_IDLE_SECS)) {
			*pp = o->next;
			o->next = dead;
			dead = o;
		} else {
			pp = &o->next;
		}
	}
	pthread_mutex_unlock(&se->lock);

	while ((o = dead) != NULL) {
		struct fuse_req req;

		dead = o->next;
		sfuse_req_init(&req, se);
		if (se->op.release != NULL)
			se->op.release(&req, o->ino, &o->fi);
		sfuse_req_done(&req);
		free(o);
	}
}

/* Arguments: the document portal passes only -o options this library has no use for. */

int
fuse_parse_cmdline(struct fuse_args *args, struct fuse_cmdline_opts *opts)
{
	(void) args;
	memset(opts, 0, sizeof (*opts));
	opts->max_idle_threads = 10;
	return (0);
}

void
fuse_opt_free_args(struct fuse_args *args)
{
	int i;

	if (args->allocated) {
		for (i = 0; i < args->argc; i++)
			free(args->argv[i]);
		free(args->argv);
	}
	args->argc = 0;
	args->argv = NULL;
	args->allocated = 0;
}

/* Sessions. */

struct fuse_session *
fuse_session_new(struct fuse_args *args, const struct fuse_lowlevel_ops *op, size_t op_size,
    void *userdata)
{
	struct fuse_session *se = calloc(1, sizeof (*se));

	(void) args;
	if (se == NULL)
		return (NULL);
	if (op_size > sizeof (se->op))
		op_size = sizeof (se->op);
	memcpy(&se->op, op, op_size);
	se->userdata = userdata;
	se->owner = getuid();
	se->cookie = arc4random();
	se->listen_fd = -1;
	pthread_mutex_init(&se->lock, NULL);
	pthread_cond_init(&se->exit_cv, NULL);
	return (se);
}

/* Run solnix-fuse-mount through pfexec with a clean environment; returns its exit status. */
static int
run_helper(const char *verb, int port, const char *mountpoint)
{
	char server[32];
	char *argv[] = { "/usr/bin/pfexec", SFUSE_MOUNT_HELPER, (char *)verb, server,
	    (char *)mountpoint, NULL };
	char *envp[2] = { NULL, NULL };
	char *rd = getenv("XDG_RUNTIME_DIR");
	char *envrd = NULL;
	pid_t pid;
	int status;

	(void) snprintf(server, sizeof (server), "127.0.0.1:%d", port);
	if (rd != NULL && asprintf(&envrd, "XDG_RUNTIME_DIR=%s", rd) > 0)
		envp[0] = envrd;
	if (posix_spawn(&pid, argv[0], NULL, NULL, argv, envp) != 0) {
		free(envrd);
		return (-1);
	}
	free(envrd);
	while (waitpid(pid, &status, 0) < 0) {
		if (errno != EINTR)
			return (-1);
	}
	return (WIFEXITED(status) ? WEXITSTATUS(status) : -1);
}

int
fuse_session_mount(struct fuse_session *se, const char *mountpoint)
{
	struct fuse_conn_info conn;

	if ((se->mountpoint = strdup(mountpoint)) == NULL)
		return (-1);
	memset(&conn, 0, sizeof (conn));
	conn.proto_major = 7;
	conn.proto_minor = 31;
	conn.max_write = conn.max_read = 65536;
	if (se->op.init != NULL)
		se->op.init(se->userdata, &conn);
	sfuse_ino_add(se, FUSE_ROOT_ID, FUSE_ROOT_ID);
	if (sfuse_nfs_listen(se) != 0)
		return (-1);
	if (pthread_create(&se->acceptor, NULL, sfuse_nfs_acceptor, se) != 0)
		return (-1);
	se->acceptor_started = 1;
	/* A mount left by a server that died answers nothing: take it down first (failure is normal). */
	(void) run_helper("umount", se->port, mountpoint);
	if (run_helper("mount", se->port, mountpoint) != 0)
		return (-1);
	return (0);
}

/* The server's threads do the work; the loop only waits for fuse_session_exit(). */
int
fuse_session_loop_mt(struct fuse_session *se, struct fuse_loop_config *config)
{
	(void) config;
	pthread_mutex_lock(&se->lock);
	while (!se->exited)
		pthread_cond_wait(&se->exit_cv, &se->lock);
	pthread_mutex_unlock(&se->lock);
	return (0);
}

int
fuse_session_loop(struct fuse_session *se)
{
	return (fuse_session_loop_mt(se, NULL));
}

void
fuse_session_exit(struct fuse_session *se)
{
	pthread_mutex_lock(&se->lock);
	se->exited = 1;
	pthread_cond_broadcast(&se->exit_cv);
	pthread_mutex_unlock(&se->lock);
}

int
fuse_session_exited(struct fuse_session *se)
{
	int exited;

	pthread_mutex_lock(&se->lock);
	exited = se->exited;
	pthread_mutex_unlock(&se->lock);
	return (exited);
}

void
fuse_session_unmount(struct fuse_session *se)
{
	if (se->mountpoint != NULL)
		(void) run_helper("umount", se->port, se->mountpoint);
}

void
fuse_session_destroy(struct fuse_session *se)
{
	fuse_session_exit(se);
	if (se->acceptor_started) {
		(void) shutdown(se->listen_fd, SHUT_RDWR);
		(void) pthread_join(se->acceptor, NULL);
	}
	if (se->listen_fd >= 0)
		(void) close(se->listen_fd);
	sfuse_open_reap(se, 1);
	if (se->op.destroy != NULL)
		se->op.destroy(se->userdata);
	free(se->mountpoint);
	/* shortcut: the inode table and live connection threads are left to process exit; fine for one session per process. */
	free(se);
}
