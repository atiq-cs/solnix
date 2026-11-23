/*
 * nfs3-server.c -- the NFS side of libfuse-solnix: an NFSv3 server (RFC 1813) on 127.0.0.1 whose
 * every procedure is a call of the FUSE file system's low-level operations.
 *
 * Transport.  ONC RPC over TCP with record marking (RFC 5531), one thread per connection.  The
 * call and reply headers go through libnsl's xdr_callmsg()/xdr_replymsg(); the NFS arguments and
 * results through the XDR routines rpcgen makes from the system's own rpcsvc/nfs_prot.x.  There is
 * no rpcbind and no MOUNT protocol: the client finds the root with a WebNFS public-handle LOOKUP
 * (mount -o public,port=N), which is the only call a zero-length handle may make.
 *
 * Trust.  The server answers only loopback connections from a reserved port (the kernel's NFS
 * client; an ordinary user can't bind one) or from the owner's own processes, and, past NULL,
 * only AUTH_SYS calls from the uid that made the session.  Anything else is refused at the RPC level.  That is what keeps the mount the
 * owner's own, as FUSE's default (no allow_other) does on Linux.
 *
 * File handles carry the session's random cookie and the FUSE inode number; a handle with another
 * cookie, or an inode the server never handed out, is stale (the document portal asserts on
 * inode numbers it doesn't know, so they never reach it).
 */
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <rpc/rpc.h>
#include <ucred.h>

#include "fuse-internal.h"
#include "nfs_prot.h"

#define REC_MAX		(1024 * 1024)	/* largest call record accepted */
#define REPLY_MAX	(256 * 1024)
#define IO_MAX		65536		/* rtmax, wtmax */
#define DIR_MAX		32768		/* cap on a READDIR reply's entries */
#define FH_LEN		16
#define FSID		0x736f6c66757365ULL	/* "solfuse" */

struct conn {
	struct fuse_session *se;
	int fd;
	char *in;
	char *out;
};

/*
 * A decoded call: who sent it, where its arguments start, and what its results point into (the
 * main request's reply bytes, the handles, a directory listing), all freed after the reply is sent.
 */
struct call {
	struct conn *c;
	uint32_t xid;
	uint32_t proc;
	uid_t uid;
	int authsys;
	XDR *args;
	struct fuse_req req;
	char fh[2][FH_LEN];
	void *keep;
};

static void
debug(const char *fmt, uint32_t a, uint64_t b)
{
	static int on = -1;

	if (on < 0)
		on = getenv("SFUSE_DEBUG") != NULL;
	if (on) {
		(void) fprintf(stderr, "sfuse: ");
		(void) fprintf(stderr, fmt, a, (unsigned long long)b);
		(void) fputc('\n', stderr);
	}
}

/* Errors and attributes. */

static nfsstat3
errno_to_nfs(int err)
{
	switch (err) {
	case 0: return (NFS3_OK);
	case EPERM: return (NFS3ERR_PERM);
	case ENOENT: return (NFS3ERR_NOENT);
	case ENXIO: return (NFS3ERR_NXIO);
	case EACCES: return (NFS3ERR_ACCES);
	case EEXIST: return (NFS3ERR_EXIST);
	case EXDEV: return (NFS3ERR_XDEV);
	case ENODEV: return (NFS3ERR_NODEV);
	case ENOTDIR: return (NFS3ERR_NOTDIR);
	case EISDIR: return (NFS3ERR_ISDIR);
	case EINVAL: return (NFS3ERR_INVAL);
	case EFBIG: return (NFS3ERR_FBIG);
	case ENOSPC: return (NFS3ERR_NOSPC);
	case EROFS: return (NFS3ERR_ROFS);
	case EMLINK: return (NFS3ERR_MLINK);
	case ENAMETOOLONG: return (NFS3ERR_NAMETOOLONG);
	case ENOTEMPTY: return (NFS3ERR_NOTEMPTY);
	case EDQUOT: return (NFS3ERR_DQUOT);
	case ESTALE: return (NFS3ERR_STALE);
	case ENOSYS: case ENOTSUP: return (NFS3ERR_NOTSUPP);
	default: return (NFS3ERR_IO);
	}
}

/* The request's status: its error, or EIO when the operation answered with the wrong reply. */
static nfsstat3
req_status(const struct fuse_req *req, enum sfuse_reply want)
{
	if (req->kind == SFUSE_ERR)
		return (req->err == 0 ? (want == SFUSE_ERR ? NFS3_OK : NFS3ERR_IO) :
		    errno_to_nfs(req->err));
	return (req->kind == want ? NFS3_OK : NFS3ERR_IO);
}

static ftype3
mode_to_type(mode_t mode)
{
	switch (mode & S_IFMT) {
	case S_IFDIR: return (NF3DIR);
	case S_IFLNK: return (NF3LNK);
	case S_IFBLK: return (NF3BLK);
	case S_IFCHR: return (NF3CHR);
	case S_IFSOCK: return (NF3SOCK);
	case S_IFIFO: return (NF3FIFO);
	default: return (NF3REG);
	}
}

static void
ts_to_nfs(nfstime3 *t, const timespec_t *ts)
{
	t->seconds = (uint32)ts->tv_sec;
	t->nseconds = (uint32)ts->tv_nsec;
}

/*
 * NFS attributes from a FUSE stat.  An invalidated inode reports the invalidation's time as its
 * mtime when that is later, which is how the client learns to drop what it cached about it.
 */
static void
stat_to_fattr(struct fuse_session *se, fuse_ino_t ino, const struct stat *st, fattr3 *a)
{
	uint64_t inval = 0;
	timespec_t m = st->st_mtim;

	(void) sfuse_ino_known(se, ino, NULL, &inval);
	if (inval > (uint64_t)m.tv_sec * 1000000000ULL + (uint64_t)m.tv_nsec) {
		m.tv_sec = (time_t)(inval / 1000000000ULL);
		m.tv_nsec = (long)(inval % 1000000000ULL);
	}
	memset(a, 0, sizeof (*a));
	a->type = mode_to_type(st->st_mode);
	a->mode = st->st_mode & 07777;
	a->nlink = (uint32)st->st_nlink;
	a->uid = st->st_uid;
	a->gid = st->st_gid;
	a->size = (size3)st->st_size;
	a->used = (size3)st->st_blocks * 512;
	a->fsid = FSID;
	a->fileid = ino;
	ts_to_nfs(&a->atime, &st->st_atim);
	ts_to_nfs(&a->mtime, &m);
	ts_to_nfs(&a->ctime, &st->st_ctim);
}

/* GETATTR through the file system; 0 or an NFS status. */
static nfsstat3
fuse_getattr(struct fuse_session *se, fuse_ino_t ino, fattr3 *a)
{
	struct fuse_req req;
	nfsstat3 st;

	if (se->op.getattr == NULL)
		return (NFS3ERR_NOTSUPP);
	sfuse_req_init(&req, se);
	se->op.getattr(&req, ino, NULL);
	st = req_status(&req, SFUSE_ATTR);
	if (st == NFS3_OK)
		stat_to_fattr(se, ino, &req.attr, a);
	sfuse_req_done(&req);
	return (st);
}

static void
post_attr(struct fuse_session *se, fuse_ino_t ino, post_op_attr *p)
{
	p->attributes_follow = fuse_getattr(se, ino, &p->post_op_attr_u.attributes) == NFS3_OK;
}

/* File handles. */

static void
fh_make(struct fuse_session *se, fuse_ino_t ino, nfs_fh3 *fh, char *buf)
{
	uint32_t cookie = htonl(se->cookie);
	uint32_t hi = htonl((uint32_t)(ino >> 32)), lo = htonl((uint32_t)ino);

	memset(buf, 0, FH_LEN);
	memcpy(buf, &cookie, 4);
	memcpy(buf + 8, &hi, 4);
	memcpy(buf + 12, &lo, 4);
	fh->data.data_len = FH_LEN;
	fh->data.data_val = buf;
}

/* The inode a handle names, or 0 when the handle is stale. */
static fuse_ino_t
fh_ino(struct fuse_session *se, const nfs_fh3 *fh)
{
	uint32_t cookie, hi, lo;
	fuse_ino_t ino;

	if (fh->data.data_len != FH_LEN)
		return (0);
	memcpy(&cookie, fh->data.data_val, 4);
	memcpy(&hi, fh->data.data_val + 8, 4);
	memcpy(&lo, fh->data.data_val + 12, 4);
	if (ntohl(cookie) != se->cookie)
		return (0);
	ino = ((fuse_ino_t)ntohl(hi) << 32) | ntohl(lo);
	return (sfuse_ino_known(se, ino, NULL, NULL) ? ino : 0);
}

/*
 * An XDR routine with its real signature.  NB: illumos declares xdrproc_t as bool_t (*)(), which
 * C23 (gcc 15's default) reads as taking no arguments, so calls go through this type instead.
 */
typedef bool_t (*xdr_fn)(XDR *, void *);

static int send_reply(struct conn *c, struct rpc_msg *rm, xdr_fn xres, void *res);

#include "nfs3-procs.c"

/* RPC. */

/* Read exactly len bytes; 0 at a clean end of stream, -1 on error. */
static int
read_full(int fd, char *buf, size_t len)
{
	size_t got = 0;
	ssize_t n;

	while (got < len) {
		n = read(fd, buf + got, len - got);
		if (n == 0)
			return (got == 0 ? 0 : -1);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return (-1);
		}
		got += (size_t)n;
	}
	return (1);
}

static int
write_full(int fd, const char *buf, size_t len)
{
	ssize_t n;

	while (len > 0) {
		n = write(fd, buf, len);
		if (n < 0) {
			if (errno == EINTR)
				continue;
			return (-1);
		}
		buf += n;
		len -= (size_t)n;
	}
	return (0);
}

/* One call record (all its fragments) into c->in; its length, 0 at end of stream, -1 on error. */
static ssize_t
read_record(struct conn *c)
{
	size_t total = 0;
	uint32_t mark;
	int last = 0, r;

	while (!last) {
		if ((r = read_full(c->fd, (char *)&mark, 4)) <= 0)
			return (r == 0 && total == 0 ? 0 : -1);
		mark = ntohl(mark);
		last = (mark & 0x80000000U) != 0;
		mark &= 0x7fffffffU;
		if (mark > REC_MAX - total)
			return (-1);
		if (read_full(c->fd, c->in + total, mark) != 1)
			return (-1);
		total += mark;
	}
	return ((ssize_t)total);
}

/* Encode and send a reply; res is NULL for replies without results. */
static int
send_reply(struct conn *c, struct rpc_msg *rm, xdr_fn xres, void *res)
{
	XDR x;
	uint32_t mark;
	u_int len;

	if (rm->rm_reply.rp_stat == MSG_ACCEPTED && rm->acpted_rply.ar_stat == SUCCESS) {
		rm->acpted_rply.ar_results.where = res;
		rm->acpted_rply.ar_results.proc = (xdrproc_t)xres;
	}
	xdrmem_create(&x, c->out + 4, REPLY_MAX - 4, XDR_ENCODE);
	if (!xdr_replymsg(&x, rm))
		return (-1);
	len = xdr_getpos(&x);
	mark = htonl(0x80000000U | len);
	memcpy(c->out, &mark, 4);
	return (write_full(c->fd, c->out, len + 4));
}

static void
reply_init(struct rpc_msg *rm, uint32_t xid, enum accept_stat st)
{
	memset(rm, 0, sizeof (*rm));
	rm->rm_xid = xid;
	rm->rm_direction = REPLY;
	rm->rm_reply.rp_stat = MSG_ACCEPTED;
	rm->acpted_rply.ar_verf = _null_auth;
	rm->acpted_rply.ar_stat = st;
}

/* The uid in an AUTH_SYS credential body; -1 when it's malformed. */
static int
authsys_uid(const struct opaque_auth *cred, uid_t *uid)
{
	const unsigned char *p = (const unsigned char *)cred->oa_base;
	uint32_t namelen, v;
	size_t off;

	if (cred->oa_length < 8)
		return (-1);
	memcpy(&v, p + 4, 4);
	namelen = ntohl(v);
	if (namelen > 255)
		return (-1);
	off = 8 + ((namelen + 3) & ~3U);
	if (off + 8 > cred->oa_length)
		return (-1);
	memcpy(&v, p + off, 4);
	*uid = (uid_t)ntohl(v);
	return (0);
}

/* Decode a call header and check who sent it; the reply status to send, SUCCESS to go on. */
static enum accept_stat
call_check(struct call *k, struct rpc_msg *cm, struct rpc_msg *rm)
{
	if (cm->rm_direction != CALL || cm->rm_call.cb_rpcvers != RPC_MSG_VERSION)
		return (GARBAGE_ARGS);
	if (cm->rm_call.cb_prog != NFS3_PROGRAM)
		return (PROG_UNAVAIL);
	if (cm->rm_call.cb_vers != NFS_V3) {
		rm->acpted_rply.ar_vers.low = NFS_V3;
		rm->acpted_rply.ar_vers.high = NFS_V3;
		return (PROG_MISMATCH);
	}
	k->proc = (uint32_t)cm->rm_call.cb_proc;
	k->authsys = cm->rm_call.cb_cred.oa_flavor == AUTH_SYS &&
	    authsys_uid(&cm->rm_call.cb_cred, &k->uid) == 0;
	return (SUCCESS);
}

/* Serve one call record; -1 ends the connection. */
static int
serve_record(struct conn *c, size_t len)
{
	char credbuf[MAX_AUTH_BYTES], verfbuf[MAX_AUTH_BYTES];
	struct rpc_msg cm, rm;
	struct call k;
	enum accept_stat st;
	XDR x;

	memset(&cm, 0, sizeof (cm));
	cm.rm_call.cb_cred.oa_base = credbuf;
	cm.rm_call.cb_verf.oa_base = verfbuf;
	xdrmem_create(&x, c->in, (u_int)len, XDR_DECODE);
	if (!xdr_callmsg(&x, &cm))
		return (-1);
	memset(&k, 0, sizeof (k));
	k.c = c;
	k.xid = cm.rm_xid;
	k.args = &x;
	reply_init(&rm, cm.rm_xid, SUCCESS);
	if ((st = call_check(&k, &cm, &rm)) != SUCCESS) {
		rm.acpted_rply.ar_stat = st;
		return (send_reply(c, &rm, NULL, NULL));
	}
	if (k.proc != NFSPROC3_NULL && (!k.authsys || k.uid != c->se->owner)) {
		debug("refused proc %u from uid %llu", k.proc, k.authsys ? k.uid : (uint64_t)-1);
		rm.rm_reply.rp_stat = MSG_DENIED;
		rm.rjcted_rply.rj_stat = AUTH_ERROR;
		rm.rjcted_rply.rj_why = AUTH_TOOWEAK;
		return (send_reply(c, &rm, NULL, NULL));
	}
	return (dispatch(&k, &rm));
}

static void *
conn_thread(void *arg)
{
	struct conn *c = arg;
	ssize_t len;

	while ((len = read_record(c)) > 0) {
		if (serve_record(c, (size_t)len) != 0)
			break;
	}
	(void) close(c->fd);
	free(c->in);
	free(c->out);
	free(c);
	return (NULL);
}

/*
 * The only peers served: loopback connections from the kernel's NFS client (a reserved port, which
 * an ordinary user can't bind) or from a process of the owner's (mount(8)'s own root lookup runs
 * in user space, as the caller).
 */
static int
peer_ok(struct fuse_session *se, int fd, const struct sockaddr_in *sin)
{
	ucred_t *uc = NULL;
	int ok;

	if (sin->sin_family != AF_INET || ntohl(sin->sin_addr.s_addr) != INADDR_LOOPBACK)
		return (0);
	if (ntohs(sin->sin_port) < IPPORT_RESERVED)
		return (1);
	if (getpeerucred(fd, &uc) != 0)
		return (0);
	ok = ucred_geteuid(uc) == se->owner;
	ucred_free(uc);
	return (ok);
}

int
sfuse_nfs_listen(struct fuse_session *se)
{
	struct sockaddr_in sin;
	socklen_t sl = sizeof (sin);
	int fd;

	if ((fd = socket(AF_INET, SOCK_STREAM, 0)) < 0)
		return (-1);
	(void) fcntl(fd, F_SETFD, FD_CLOEXEC);
	memset(&sin, 0, sizeof (sin));
	sin.sin_family = AF_INET;
	sin.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(fd, (struct sockaddr *)&sin, sizeof (sin)) != 0 || listen(fd, 16) != 0 ||
	    getsockname(fd, (struct sockaddr *)&sin, &sl) != 0) {
		(void) close(fd);
		return (-1);
	}
	se->listen_fd = fd;
	se->port = ntohs(sin.sin_port);
	return (0);
}

static void
start_conn(struct fuse_session *se, int fd)
{
	struct conn *c = calloc(1, sizeof (*c));
	pthread_attr_t attr;
	pthread_t t;

	if (c != NULL) {
		c->se = se;
		c->fd = fd;
		c->in = malloc(REC_MAX);
		c->out = malloc(REPLY_MAX);
	}
	if (c == NULL || c->in == NULL || c->out == NULL) {
		(void) close(fd);
		if (c != NULL) {
			free(c->in);
			free(c->out);
			free(c);
		}
		return;
	}
	(void) pthread_attr_init(&attr);
	(void) pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
	if (pthread_create(&t, &attr, conn_thread, c) != 0) {
		(void) close(fd);
		free(c->in);
		free(c->out);
		free(c);
	}
	(void) pthread_attr_destroy(&attr);
}

/* Accept connections until the session exits, releasing idle opens once a second. */
void *
sfuse_nfs_acceptor(void *arg)
{
	struct fuse_session *se = arg;
	struct pollfd p = { se->listen_fd, POLLIN, 0 };
	struct sockaddr_in sin;
	socklen_t sl;
	int fd;

	while (!fuse_session_exited(se)) {
		sfuse_open_reap(se, 0);
		if (poll(&p, 1, 1000) <= 0)
			continue;
		sl = sizeof (sin);
		if ((fd = accept(se->listen_fd, (struct sockaddr *)&sin, &sl)) < 0)
			continue;
		if (!peer_ok(se, fd, &sin)) {
			debug("refused peer port %u%llu", ntohs(sin.sin_port), 0);
			(void) close(fd);
			continue;
		}
		(void) fcntl(fd, F_SETFD, FD_CLOEXEC);
		start_conn(se, fd);
	}
	return (NULL);
}
