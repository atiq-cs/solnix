/*
 * fuse-internal.h -- what the FUSE side (fuse-session.c) and the NFS side (nfs3-server.c) of
 * libfuse-solnix share.  Not installed.
 */
#ifndef SOLNIX_FUSE_INTERNAL_H
#define SOLNIX_FUSE_INTERNAL_H

#include <pthread.h>
#include <stdint.h>
#include <sys/types.h>

#include "fuse_lowlevel.h"

/* Which reply call answered a request; each NFS procedure expects one (or an error). */
enum sfuse_reply {
	SFUSE_NONE = 0,
	SFUSE_ERR,
	SFUSE_ENTRY,
	SFUSE_CREATE,
	SFUSE_ATTR,
	SFUSE_READLINK,
	SFUSE_OPEN,
	SFUSE_WRITE,
	SFUSE_BUF,
	SFUSE_STATFS,
	SFUSE_XATTR,
};

/*
 * One FUSE request.  The NFS side builds it on its stack, calls the file system's operation, and
 * reads the reply out of it afterwards.  NB: the operation must reply before it returns (the
 * document portal always does); a request left unanswered fails with EIO.
 */
struct fuse_req {
	struct fuse_session *se;
	enum sfuse_reply kind;
	int err;			/* errno from fuse_reply_err, 0 for success */
	struct fuse_entry_param entry;
	struct stat attr;
	struct fuse_file_info fi;
	struct statvfs stv;
	size_t count;			/* fuse_reply_write */
	char *data;			/* fuse_reply_buf/_data/_readlink, malloc'd */
	size_t len;
};

/* An inode the server has handed out a file handle for. */
struct sfuse_ino {
	fuse_ino_t ino;
	fuse_ino_t parent;		/* for LOOKUP of "..", which FUSE file systems don't answer */
	uint64_t inval_ns;		/* last fuse_lowlevel_notify_inval_*, as a time */
	struct sfuse_ino *next;
};

/* A FUSE open, kept across NFS READs and WRITEs (NFS has no open), released when idle. */
struct sfuse_open {
	fuse_ino_t ino;
	int accmode;			/* O_RDONLY, O_WRONLY or O_RDWR */
	struct fuse_file_info fi;
	int busy;
	time_t last_used;
	struct sfuse_open *next;
};

#define SFUSE_INO_BUCKETS 4096

struct fuse_session {
	struct fuse_lowlevel_ops op;
	void *userdata;
	uid_t owner;			/* the only uid whose calls are served */
	uint32_t cookie;		/* in every file handle: handles from another server are stale */
	int listen_fd;
	int port;
	char *mountpoint;
	pthread_t acceptor;
	int acceptor_started;
	pthread_mutex_t lock;		/* inodes, opens, exited */
	pthread_cond_t exit_cv;
	int exited;
	uint64_t last_inval_ns;
	struct sfuse_ino *inodes[SFUSE_INO_BUCKETS];
	struct sfuse_open *opens;
};

/* fuse-session.c */
void sfuse_req_init(struct fuse_req *req, struct fuse_session *se);
void sfuse_req_done(struct fuse_req *req);
int sfuse_ino_known(struct fuse_session *se, fuse_ino_t ino, fuse_ino_t *parent, uint64_t *inval);
void sfuse_ino_add(struct fuse_session *se, fuse_ino_t ino, fuse_ino_t parent);
struct sfuse_open *sfuse_open_get(struct fuse_session *se, fuse_ino_t ino, int accmode, int *err);
void sfuse_open_put(struct fuse_session *se, struct sfuse_open *o);
void sfuse_open_add(struct fuse_session *se, fuse_ino_t ino, const struct fuse_file_info *fi);
void sfuse_open_reap(struct fuse_session *se, int all);

/* nfs3-server.c */
int sfuse_nfs_listen(struct fuse_session *se);
void *sfuse_nfs_acceptor(void *arg);

/* The fixed size of a fuse_add_direntry record's header; the name follows, padded to 8. */
struct sfuse_dirent {
	uint64_t ino;
	uint64_t off;
	uint32_t namelen;
	uint32_t type;
};

#endif /* SOLNIX_FUSE_INTERNAL_H */
