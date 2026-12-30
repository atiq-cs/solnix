/*
 * nfs3-procs.c -- the NFSv3 procedures of libfuse-solnix, each as calls of the FUSE operations.
 * Included by nfs3-server.c (it shares that file's statics); not compiled on its own.
 *
 * Every procedure answers with its own result type; the request and handle storage each result
 * points into live in the struct call until the reply is sent.
 */

/* What the file system answered for an entry-making call; fills the new handle and attributes. */
static nfsstat3
entry_result(struct call *k, fuse_ino_t parent, post_op_fh3 *fh, post_op_attr *attr)
{
	struct fuse_req *req = &k->req;
	nfsstat3 st;

	st = req_status(req, req->kind == SFUSE_CREATE ? SFUSE_CREATE : SFUSE_ENTRY);
	if (st != NFS3_OK)
		return (st);
	if (req->entry.ino == 0)
		return (NFS3ERR_NOENT);
	sfuse_ino_add(k->c->se, req->entry.ino, parent);
	fh->handle_follows = TRUE;
	fh_make(k->c->se, req->entry.ino, &fh->post_op_fh3_u.handle, k->fh[0]);
	attr->attributes_follow = TRUE;
	stat_to_fattr(k->c->se, req->entry.ino, &req->entry.attr, &attr->post_op_attr_u.attributes);
	return (NFS3_OK);
}

static void
dir_wcc(struct call *k, fuse_ino_t dir, wcc_data *w)
{
	w->before.attributes_follow = FALSE;
	post_attr(k->c->se, dir, &w->after);
}

static int
op_missing(const void *fn, nfsstat3 *status)
{
	if (fn != NULL)
		return (0);
	*status = NFS3ERR_NOTSUPP;
	return (1);
}

static void
p_getattr(struct call *k, GETATTR3args *a, GETATTR3res *r)
{
	fuse_ino_t ino = fh_ino(k->c->se, &a->object);

	r->status = ino == 0 ? NFS3ERR_STALE :
	    fuse_getattr(k->c->se, ino, &r->GETATTR3res_u.resok.obj_attributes);
}

/* The FUSE setattr arguments for an NFS sattr3. */
static int
sattr_to_fuse(const sattr3 *s, struct stat *st)
{
	int to_set = 0;

	memset(st, 0, sizeof (*st));
	if (s->mode.set_it) {
		to_set |= FUSE_SET_ATTR_MODE;
		st->st_mode = s->mode.set_mode3_u.mode;
	}
	if (s->uid.set_it) {
		to_set |= FUSE_SET_ATTR_UID;
		st->st_uid = s->uid.set_uid3_u.uid;
	}
	if (s->gid.set_it) {
		to_set |= FUSE_SET_ATTR_GID;
		st->st_gid = s->gid.set_gid3_u.gid;
	}
	if (s->size.set_it) {
		to_set |= FUSE_SET_ATTR_SIZE;
		st->st_size = (off_t)s->size.set_size3_u.size;
	}
	if (s->atime.set_it == SET_TO_SERVER_TIME) {
		to_set |= FUSE_SET_ATTR_ATIME | FUSE_SET_ATTR_ATIME_NOW;
	} else if (s->atime.set_it == SET_TO_CLIENT_TIME) {
		to_set |= FUSE_SET_ATTR_ATIME;
		st->st_atim.tv_sec = s->atime.set_atime_u.atime.seconds;
		st->st_atim.tv_nsec = s->atime.set_atime_u.atime.nseconds;
	}
	if (s->mtime.set_it == SET_TO_SERVER_TIME) {
		to_set |= FUSE_SET_ATTR_MTIME | FUSE_SET_ATTR_MTIME_NOW;
	} else if (s->mtime.set_it == SET_TO_CLIENT_TIME) {
		to_set |= FUSE_SET_ATTR_MTIME;
		st->st_mtim.tv_sec = s->mtime.set_mtime_u.mtime.seconds;
		st->st_mtim.tv_nsec = s->mtime.set_mtime_u.mtime.nseconds;
	}
	return (to_set);
}

static void
p_setattr(struct call *k, SETATTR3args *a, SETATTR3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->object);
	struct fuse_file_info fi;
	struct stat st;
	int to_set;

	r->SETATTR3res_u.resok.obj_wcc.before.attributes_follow = FALSE;
	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.setattr, &r->status))
		return;
	to_set = sattr_to_fuse(&a->new_attributes, &st);
	/* No open file: the file system works on the inode itself (truncate(2), not ftruncate(2)). */
	memset(&fi, 0, sizeof (fi));
	if (to_set != 0) {
		se->op.setattr(&k->req, ino, &st, to_set, &fi);
		r->status = req_status(&k->req, SFUSE_ATTR);
	}
	if (to_set & FUSE_SET_ATTR_SIZE)
		(void) fuse_lowlevel_notify_inval_inode(se, ino, 0, 0);
	post_attr(se, ino, &r->SETATTR3res_u.resok.obj_wcc.after);
}

/* The WebNFS public-handle root lookup: the native path "/" (or none) names the root. */
static int
is_public_root(const LOOKUP3args *a)
{
	const char *n = a->what.name;

	if (a->what.dir.data.data_len != 0)
		return (0);
	if ((unsigned char)n[0] == 0x80)
		n++;
	return (strcmp(n, "/") == 0 || strcmp(n, "") == 0);
}

static void
p_lookup(struct call *k, LOOKUP3args *a, LOOKUP3res *r)
{
	struct fuse_session *se = k->c->se;
	LOOKUP3resok *ok = &r->LOOKUP3res_u.resok;
	fuse_ino_t dir, ino, parent = FUSE_ROOT_ID;
	post_op_fh3 fh;

	if (is_public_root(a)) {
		dir = ino = FUSE_ROOT_ID;
	} else if (a->what.dir.data.data_len == 0) {
		r->status = NFS3ERR_ACCES;
		return;
	} else if ((dir = fh_ino(se, &a->what.dir)) == 0) {
		r->status = NFS3ERR_STALE;
		return;
	} else if (strcmp(a->what.name, ".") == 0) {
		ino = dir;
	} else if (strcmp(a->what.name, "..") == 0) {
		(void) sfuse_ino_known(se, dir, &parent, NULL);
		ino = parent;
	} else {
		if (op_missing((const void *)se->op.lookup, &r->status))
			return;
		se->op.lookup(&k->req, dir, a->what.name);
		r->status = entry_result(k, dir, &fh, &ok->obj_attributes);
		if (r->status == NFS3_OK)
			ok->object = fh.post_op_fh3_u.handle;
		post_attr(se, dir, r->status == NFS3_OK ? &ok->dir_attributes :
		    &r->LOOKUP3res_u.resfail.dir_attributes);
		return;
	}
	fh_make(se, ino, &ok->object, k->fh[0]);
	r->status = fuse_getattr(se, ino, &ok->obj_attributes.post_op_attr_u.attributes);
	ok->obj_attributes.attributes_follow = r->status == NFS3_OK;
	post_attr(se, dir, &ok->dir_attributes);
}

/* One access(2) check through the file system; 1 when it allows mask. */
static int
access_ok(struct call *k, fuse_ino_t ino, int mask)
{
	struct fuse_req req;
	int ok;

	sfuse_req_init(&req, k->c->se);
	k->c->se->op.access(&req, ino, mask);
	ok = req.kind == SFUSE_ERR && req.err == 0;
	sfuse_req_done(&req);
	return (ok);
}

static void
p_access(struct call *k, ACCESS3args *a, ACCESS3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->object);
	uint32 want = a->access, got = 0;
	const uint32 rd = ACCESS3_READ, wr = ACCESS3_MODIFY | ACCESS3_EXTEND | ACCESS3_DELETE;
	const uint32 ex = ACCESS3_LOOKUP | ACCESS3_EXECUTE;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (se->op.access == NULL) {
		got = want;
	} else {
		if ((want & rd) && access_ok(k, ino, R_OK))
			got |= want & rd;
		if ((want & wr) && access_ok(k, ino, W_OK))
			got |= want & wr;
		if ((want & ex) && access_ok(k, ino, X_OK))
			got |= want & ex;
	}
	r->status = NFS3_OK;
	r->ACCESS3res_u.resok.access = got;
	post_attr(se, ino, &r->ACCESS3res_u.resok.obj_attributes);
}

static void
p_readlink(struct call *k, READLINK3args *a, READLINK3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->symlink);

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.readlink, &r->status))
		return;
	se->op.readlink(&k->req, ino);
	r->status = req_status(&k->req, SFUSE_READLINK);
	if (r->status == NFS3_OK)
		r->READLINK3res_u.resok.data = k->req.data;
	post_attr(se, ino, &r->READLINK3res_u.resok.symlink_attributes);
}

static void
p_read(struct call *k, READ3args *a, READ3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->file);
	count3 count = a->count > IO_MAX ? IO_MAX : a->count;
	struct sfuse_open *o;
	int err = 0;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.read, &r->status))
		return;
	if ((o = sfuse_open_get(se, ino, O_RDONLY, &err)) == NULL) {
		r->status = errno_to_nfs(err);
		return;
	}
	se->op.read(&k->req, ino, count, (off_t)a->offset, &o->fi);
	sfuse_open_put(se, o);
	r->status = req_status(&k->req, SFUSE_BUF);
	post_attr(se, ino, &r->READ3res_u.resok.file_attributes);
	if (r->status != NFS3_OK)
		return;
	r->READ3res_u.resok.count = (count3)k->req.len;
	r->READ3res_u.resok.data.data_len = (u_int)k->req.len;
	r->READ3res_u.resok.data.data_val = k->req.data;
	r->READ3res_u.resok.eof = k->req.len < count;
}

static void
p_write(struct call *k, WRITE3args *a, WRITE3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->file);
	struct sfuse_open *o;
	int err = 0;

	r->WRITE3res_u.resok.file_wcc.before.attributes_follow = FALSE;
	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (se->op.write == NULL && se->op.write_buf == NULL) {
		r->status = NFS3ERR_NOTSUPP;
		return;
	}
	if ((o = sfuse_open_get(se, ino, O_WRONLY, &err)) == NULL) {
		r->status = errno_to_nfs(err);
		return;
	}
	if (se->op.write != NULL) {
		se->op.write(&k->req, ino, a->data.data_val, a->data.data_len, (off_t)a->offset,
		    &o->fi);
	} else {
		struct fuse_bufvec bv = FUSE_BUFVEC_INIT(a->data.data_len);

		bv.buf[0].mem = a->data.data_val;
		se->op.write_buf(&k->req, ino, &bv, (off_t)a->offset, &o->fi);
	}
	sfuse_open_put(se, o);
	r->status = req_status(&k->req, SFUSE_WRITE);
	if (r->status == NFS3_OK) {
		uint32_t v = htonl(se->cookie);

		r->WRITE3res_u.resok.count = (count3)k->req.count;
		r->WRITE3res_u.resok.committed = UNSTABLE;
		memset(r->WRITE3res_u.resok.verf, 0, NFS3_WRITEVERFSIZE);
		memcpy(r->WRITE3res_u.resok.verf, &v, 4);
	}
	post_attr(se, ino, &r->WRITE3res_u.resok.file_wcc.after);
}

static void
p_create(struct call *k, CREATE3args *a, CREATE3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t dir = fh_ino(se, &a->where.dir);
	CREATE3resok *ok = &r->CREATE3res_u.resok;
	const sattr3 *s = &a->how.createhow3_u.obj_attributes;
	mode_t mode = 0644;

	if (dir == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.create, &r->status))
		return;
	k->req.fi.flags = O_CREAT | O_RDWR;
	if (a->how.mode != UNCHECKED)
		k->req.fi.flags |= O_EXCL;
	if (a->how.mode != EXCLUSIVE && s->mode.set_it)
		mode = s->mode.set_mode3_u.mode;
	if (a->how.mode == UNCHECKED && s->size.set_it && s->size.set_size3_u.size == 0)
		k->req.fi.flags |= O_TRUNC;
	se->op.create(&k->req, dir, a->where.name, mode, &k->req.fi);
	r->status = entry_result(k, dir, &ok->obj, &ok->obj_attributes);
	if (r->status == NFS3_OK) {
		k->req.fi.flags = O_RDWR;
		sfuse_open_add(se, k->req.entry.ino, &k->req.fi);
	}
	(void) fuse_lowlevel_notify_inval_inode(se, dir, 0, 0);
	dir_wcc(k, dir, &ok->dir_wcc);
}

static void
p_mkdir(struct call *k, MKDIR3args *a, MKDIR3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t dir = fh_ino(se, &a->where.dir);
	MKDIR3resok *ok = &r->MKDIR3res_u.resok;
	mode_t mode = a->attributes.mode.set_it ? a->attributes.mode.set_mode3_u.mode : 0755;

	if (dir == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.mkdir, &r->status))
		return;
	se->op.mkdir(&k->req, dir, a->where.name, mode);
	r->status = entry_result(k, dir, &ok->obj, &ok->obj_attributes);
	(void) fuse_lowlevel_notify_inval_inode(se, dir, 0, 0);
	dir_wcc(k, dir, &ok->dir_wcc);
}

static void
p_symlink(struct call *k, SYMLINK3args *a, SYMLINK3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t dir = fh_ino(se, &a->where.dir);
	SYMLINK3resok *ok = &r->SYMLINK3res_u.resok;

	if (dir == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.symlink, &r->status))
		return;
	se->op.symlink(&k->req, a->symlink.symlink_data, dir, a->where.name);
	r->status = entry_result(k, dir, &ok->obj, &ok->obj_attributes);
	(void) fuse_lowlevel_notify_inval_inode(se, dir, 0, 0);
	dir_wcc(k, dir, &ok->dir_wcc);
}

/* REMOVE and RMDIR: the same shape, a name in a directory. */
static void
remove_common(struct call *k, diropargs3 *o, int is_dir, nfsstat3 *status, wcc_data *w)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t dir = fh_ino(se, &o->dir);
	void (*fn)(fuse_req_t, fuse_ino_t, const char *) = is_dir ? se->op.rmdir : se->op.unlink;

	if (dir == 0) {
		*status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)fn, status))
		return;
	fn(&k->req, dir, o->name);
	*status = req_status(&k->req, SFUSE_ERR);
	(void) fuse_lowlevel_notify_inval_inode(se, dir, 0, 0);
	dir_wcc(k, dir, w);
}

static void
p_remove(struct call *k, REMOVE3args *a, REMOVE3res *r)
{
	remove_common(k, &a->object, 0, &r->status, &r->REMOVE3res_u.resok.dir_wcc);
}

static void
p_rmdir(struct call *k, RMDIR3args *a, RMDIR3res *r)
{
	remove_common(k, &a->object, 1, &r->status, &r->RMDIR3res_u.resok.dir_wcc);
}

static void
p_rename(struct call *k, RENAME3args *a, RENAME3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t from = fh_ino(se, &a->from.dir), to = fh_ino(se, &a->to.dir);

	if (from == 0 || to == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.rename, &r->status))
		return;
	se->op.rename(&k->req, from, a->from.name, to, a->to.name, 0);
	r->status = req_status(&k->req, SFUSE_ERR);
	(void) fuse_lowlevel_notify_inval_inode(se, from, 0, 0);
	(void) fuse_lowlevel_notify_inval_inode(se, to, 0, 0);
	dir_wcc(k, from, &r->RENAME3res_u.resok.fromdir_wcc);
	dir_wcc(k, to, &r->RENAME3res_u.resok.todir_wcc);
}

static void
p_link(struct call *k, LINK3args *a, LINK3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->file), dir = fh_ino(se, &a->link.dir);
	post_op_fh3 fh;
	post_op_attr attr;

	if (ino == 0 || dir == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.link, &r->status))
		return;
	se->op.link(&k->req, ino, dir, a->link.name);
	r->status = entry_result(k, dir, &fh, &attr);
	(void) fuse_lowlevel_notify_inval_inode(se, dir, 0, 0);
	post_attr(se, ino, &r->LINK3res_u.resok.file_attributes);
	dir_wcc(k, dir, &r->LINK3res_u.resok.linkdir_wcc);
}

/*
 * Read one batch of directory entries from cookie on, at most budget bytes of FUSE records, into
 * a malloc'd buffer (kept in k->keep) of *len bytes; an NFS status.  NFS has no open directory,
 * so each batch is its own opendir/readdir/releasedir; cookies are the file system's offsets.
 */
static nfsstat3
dir_batch(struct call *k, fuse_ino_t ino, cookie3 cookie, size_t budget, size_t *len)
{
	struct fuse_session *se = k->c->se;
	struct fuse_req req;
	struct fuse_file_info fi;
	nfsstat3 st;

	if (se->op.readdir == NULL)
		return (NFS3ERR_NOTSUPP);
	memset(&fi, 0, sizeof (fi));
	if (se->op.opendir != NULL) {
		sfuse_req_init(&req, se);
		se->op.opendir(&req, ino, &fi);
		st = req_status(&req, SFUSE_OPEN);
		fi = req.fi;
		sfuse_req_done(&req);
		if (st != NFS3_OK)
			return (st);
	}
	sfuse_req_init(&req, se);
	se->op.readdir(&req, ino, budget, (off_t)cookie, &fi);
	st = req_status(&req, SFUSE_BUF);
	if (st == NFS3_OK) {
		k->keep = req.data;
		*len = req.len;
		req.data = NULL;
	}
	sfuse_req_done(&req);
	if (se->op.releasedir != NULL) {
		sfuse_req_init(&req, se);
		se->op.releasedir(&req, ino, &fi);
		sfuse_req_done(&req);
	}
	return (st);
}

/* The next FUSE directory record in buf, or NULL at the end (or at a malformed one). */
static const struct sfuse_dirent *
dir_next(const char *buf, size_t len, size_t *pos, char *name, size_t namemax)
{
	struct sfuse_dirent d;
	size_t size;

	if (*pos + sizeof (d) > len)
		return (NULL);
	memcpy(&d, buf + *pos, sizeof (d));
	size = (sizeof (d) + d.namelen + 7) & ~(size_t)7;
	if (d.namelen >= namemax || *pos + size > len)
		return (NULL);
	memcpy(name, buf + *pos + sizeof (d), d.namelen);
	name[d.namelen] = '\0';
	*pos += size;
	return ((const struct sfuse_dirent *)(buf + *pos - size));
}

/*
 * A READDIR (or, with plus set, READDIRPLUS) reply.  The plus form carries no attributes or
 * handles (RFC 1813 lets each be absent): the client looks names up as it needs them, so a
 * listing pins no inodes in the file system.  Entries and names go in one block (k->keep's
 * successor), freed with the call.
 */
struct dirent_out {
	entryplus3 plus;
	entry3 e;
	char name[256];
};

static nfsstat3
dir_list(struct call *k, fuse_ino_t ino, cookie3 cookie, size_t count, int plus, void **head,
    bool_t *eof)
{
	const struct sfuse_dirent *d;
	struct dirent_out *out;
	size_t len = 0, pos = 0, n = 0, max;
	char name[256];
	nfsstat3 st;
	char *raw;

	*head = NULL;
	st = dir_batch(k, ino, cookie, count / 2 > DIR_MAX ? DIR_MAX : count / 2, &len);
	if (st != NFS3_OK)
		return (st);
	raw = k->keep;
	max = len / sizeof (struct sfuse_dirent) + 1;
	if ((out = calloc(max, sizeof (*out))) == NULL)
		return (NFS3ERR_SERVERFAULT);
	while (n < max && (d = dir_next(raw, len, &pos, name, sizeof (name))) != NULL) {
		struct dirent_out *o = &out[n];

		(void) strcpy(o->name, name);
		o->e.fileid = o->plus.fileid = d->ino != 0 ? d->ino : n + 2;
		o->e.name = o->plus.name = o->name;
		o->e.cookie = o->plus.cookie = d->off;
		if (n > 0) {
			out[n - 1].e.nextentry = &o->e;
			out[n - 1].plus.nextentry = &o->plus;
		}
		n++;
	}
	free(raw);
	k->keep = out;
	if (n > 0)
		*head = plus ? (void *)&out[0].plus : (void *)&out[0].e;
	*eof = n == 0;
	return (NFS3_OK);
}

static void
p_readdir(struct call *k, READDIR3args *a, READDIR3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->dir);
	READDIR3resok *ok = &r->READDIR3res_u.resok;
	void *head;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	r->status = dir_list(k, ino, a->cookie, a->count, 0, &head, &ok->reply.eof);
	ok->reply.entries = head;
	memset(ok->cookieverf, 0, NFS3_COOKIEVERFSIZE);
	post_attr(se, ino, &ok->dir_attributes);
}

static void
p_readdirplus(struct call *k, READDIRPLUS3args *a, READDIRPLUS3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->dir);
	READDIRPLUS3resok *ok = &r->READDIRPLUS3res_u.resok;
	void *head;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	r->status = dir_list(k, ino, a->cookie, a->dircount < a->maxcount ? a->dircount :
	    a->maxcount, 1, &head, &ok->reply.eof);
	ok->reply.entries = head;
	memset(ok->cookieverf, 0, NFS3_COOKIEVERFSIZE);
	post_attr(se, ino, &ok->dir_attributes);
}

static void
p_fsstat(struct call *k, FSSTAT3args *a, FSSTAT3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->fsroot);
	FSSTAT3resok *ok = &r->FSSTAT3res_u.resok;
	const struct statvfs *v = &k->req.stv;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	if (op_missing((const void *)se->op.statfs, &r->status))
		return;
	se->op.statfs(&k->req, ino);
	r->status = req_status(&k->req, SFUSE_STATFS);
	if (r->status == NFS3_OK) {
		ok->tbytes = (size3)v->f_blocks * v->f_frsize;
		ok->fbytes = (size3)v->f_bfree * v->f_frsize;
		ok->abytes = (size3)v->f_bavail * v->f_frsize;
		ok->tfiles = v->f_files;
		ok->ffiles = v->f_ffree;
		ok->afiles = v->f_favail;
		ok->invarsec = 0;
	}
	post_attr(se, ino, &ok->obj_attributes);
}

static void
p_fsinfo(struct call *k, FSINFO3args *a, FSINFO3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->fsroot);
	FSINFO3resok *ok = &r->FSINFO3res_u.resok;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	r->status = NFS3_OK;
	ok->rtmax = ok->rtpref = ok->wtmax = ok->wtpref = IO_MAX;
	ok->rtmult = ok->wtmult = 4096;
	ok->dtpref = 8192;
	ok->maxfilesize = (size3)INT64_MAX;
	ok->time_delta.seconds = 0;
	ok->time_delta.nseconds = 1;
	ok->properties = FSF3_LINK | FSF3_SYMLINK | FSF3_HOMOGENEOUS | FSF3_CANSETTIME;
	post_attr(se, ino, &ok->obj_attributes);
}

static void
p_pathconf(struct call *k, PATHCONF3args *a, PATHCONF3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->object);
	PATHCONF3resok *ok = &r->PATHCONF3res_u.resok;

	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	r->status = NFS3_OK;
	ok->linkmax = 32767;
	ok->name_max = 255;
	ok->no_trunc = TRUE;
	ok->chown_restricted = TRUE;
	ok->case_insensitive = FALSE;
	ok->case_preserving = TRUE;
	post_attr(se, ino, &ok->obj_attributes);
}

static void
p_commit(struct call *k, COMMIT3args *a, COMMIT3res *r)
{
	struct fuse_session *se = k->c->se;
	fuse_ino_t ino = fh_ino(se, &a->file);
	struct sfuse_open *o;
	uint32_t v = htonl(se->cookie);
	int err = 0;

	r->COMMIT3res_u.resok.file_wcc.before.attributes_follow = FALSE;
	if (ino == 0) {
		r->status = NFS3ERR_STALE;
		return;
	}
	r->status = NFS3_OK;
	if (se->op.fsync != NULL && (o = sfuse_open_get(se, ino, O_WRONLY, &err)) != NULL) {
		se->op.fsync(&k->req, ino, 0, &o->fi);
		sfuse_open_put(se, o);
		r->status = req_status(&k->req, SFUSE_ERR);
	} else if (se->op.fsync != NULL) {
		r->status = errno_to_nfs(err);
	}
	memset(r->COMMIT3res_u.resok.verf, 0, NFS3_WRITEVERFSIZE);
	memcpy(r->COMMIT3res_u.resok.verf, &v, 4);
	post_attr(se, ino, &r->COMMIT3res_u.resok.file_wcc.after);
}

/* The procedure table: argument and result XDR routines and the handler, by procedure number. */
typedef void (*proc_fn)(struct call *, void *, void *);
static const struct {
	xdr_fn xargs;
	xdr_fn xres;
	proc_fn fn;
} procs[] = {
	[NFSPROC3_GETATTR] = { (xdr_fn)xdr_GETATTR3args, (xdr_fn)xdr_GETATTR3res,
	    (proc_fn)p_getattr },
	[NFSPROC3_SETATTR] = { (xdr_fn)xdr_SETATTR3args, (xdr_fn)xdr_SETATTR3res,
	    (proc_fn)p_setattr },
	[NFSPROC3_LOOKUP] = { (xdr_fn)xdr_LOOKUP3args, (xdr_fn)xdr_LOOKUP3res,
	    (proc_fn)p_lookup },
	[NFSPROC3_ACCESS] = { (xdr_fn)xdr_ACCESS3args, (xdr_fn)xdr_ACCESS3res,
	    (proc_fn)p_access },
	[NFSPROC3_READLINK] = { (xdr_fn)xdr_READLINK3args, (xdr_fn)xdr_READLINK3res,
	    (proc_fn)p_readlink },
	[NFSPROC3_READ] = { (xdr_fn)xdr_READ3args, (xdr_fn)xdr_READ3res, (proc_fn)p_read },
	[NFSPROC3_WRITE] = { (xdr_fn)xdr_WRITE3args, (xdr_fn)xdr_WRITE3res,
	    (proc_fn)p_write },
	[NFSPROC3_CREATE] = { (xdr_fn)xdr_CREATE3args, (xdr_fn)xdr_CREATE3res,
	    (proc_fn)p_create },
	[NFSPROC3_MKDIR] = { (xdr_fn)xdr_MKDIR3args, (xdr_fn)xdr_MKDIR3res,
	    (proc_fn)p_mkdir },
	[NFSPROC3_SYMLINK] = { (xdr_fn)xdr_SYMLINK3args, (xdr_fn)xdr_SYMLINK3res,
	    (proc_fn)p_symlink },
	[NFSPROC3_REMOVE] = { (xdr_fn)xdr_REMOVE3args, (xdr_fn)xdr_REMOVE3res,
	    (proc_fn)p_remove },
	[NFSPROC3_RMDIR] = { (xdr_fn)xdr_RMDIR3args, (xdr_fn)xdr_RMDIR3res,
	    (proc_fn)p_rmdir },
	[NFSPROC3_RENAME] = { (xdr_fn)xdr_RENAME3args, (xdr_fn)xdr_RENAME3res,
	    (proc_fn)p_rename },
	[NFSPROC3_LINK] = { (xdr_fn)xdr_LINK3args, (xdr_fn)xdr_LINK3res, (proc_fn)p_link },
	[NFSPROC3_READDIR] = { (xdr_fn)xdr_READDIR3args, (xdr_fn)xdr_READDIR3res,
	    (proc_fn)p_readdir },
	[NFSPROC3_READDIRPLUS] = { (xdr_fn)xdr_READDIRPLUS3args,
	    (xdr_fn)xdr_READDIRPLUS3res, (proc_fn)p_readdirplus },
	[NFSPROC3_FSSTAT] = { (xdr_fn)xdr_FSSTAT3args, (xdr_fn)xdr_FSSTAT3res,
	    (proc_fn)p_fsstat },
	[NFSPROC3_FSINFO] = { (xdr_fn)xdr_FSINFO3args, (xdr_fn)xdr_FSINFO3res,
	    (proc_fn)p_fsinfo },
	[NFSPROC3_PATHCONF] = { (xdr_fn)xdr_PATHCONF3args, (xdr_fn)xdr_PATHCONF3res,
	    (proc_fn)p_pathconf },
	[NFSPROC3_COMMIT] = { (xdr_fn)xdr_COMMIT3args, (xdr_fn)xdr_COMMIT3res,
	    (proc_fn)p_commit },
};

/* Room for any procedure's arguments or results. */
union nfs_args {
	GETATTR3args getattr; SETATTR3args setattr; LOOKUP3args lookup; ACCESS3args access;
	READLINK3args readlink; READ3args read; WRITE3args write; CREATE3args create;
	MKDIR3args mkdir; SYMLINK3args symlink; REMOVE3args remove; RMDIR3args rmdir;
	RENAME3args rename; LINK3args link; READDIR3args readdir; READDIRPLUS3args readdirplus;
	FSSTAT3args fsstat; FSINFO3args fsinfo; PATHCONF3args pathconf; COMMIT3args commit;
};
union nfs_res {
	GETATTR3res getattr; SETATTR3res setattr; LOOKUP3res lookup; ACCESS3res access;
	READLINK3res readlink; READ3res read; WRITE3res write; CREATE3res create;
	MKDIR3res mkdir; SYMLINK3res symlink; REMOVE3res remove; RMDIR3res rmdir;
	RENAME3res rename; LINK3res link; READDIR3res readdir; READDIRPLUS3res readdirplus;
	FSSTAT3res fsstat; FSINFO3res fsinfo; PATHCONF3res pathconf; COMMIT3res commit;
};

/* Decode the arguments, run the procedure, send its result; -1 ends the connection. */
static int
dispatch(struct call *k, struct rpc_msg *rm)
{
	union nfs_args args;
	union nfs_res res;
	int rc;

	if (k->proc == NFSPROC3_NULL)
		return (send_reply(k->c, rm, (xdr_fn)xdr_void, NULL));
	if (k->proc >= sizeof (procs) / sizeof (procs[0]) || procs[k->proc].fn == NULL) {
		rm->acpted_rply.ar_stat = PROC_UNAVAIL;
		return (send_reply(k->c, rm, NULL, NULL));
	}
	memset(&args, 0, sizeof (args));
	memset(&res, 0, sizeof (res));
	if (!procs[k->proc].xargs(k->args, &args)) {
		rm->acpted_rply.ar_stat = GARBAGE_ARGS;
		rc = send_reply(k->c, rm, NULL, NULL);
	} else {
		debug("proc %u%llu", k->proc, 0);
		sfuse_req_init(&k->req, k->c->se);
		procs[k->proc].fn(k, &args, &res);
		rc = send_reply(k->c, rm, procs[k->proc].xres, &res);
		sfuse_req_done(&k->req);
		free(k->keep);
		k->keep = NULL;
	}
	xdr_free((xdrproc_t)procs[k->proc].xargs, (char *)&args);
	return (rc);
}
