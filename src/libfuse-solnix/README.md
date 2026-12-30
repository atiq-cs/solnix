# libfuse-solnix

The FUSE 3 low-level API (`<fuse_lowlevel.h>`, pkg-config `fuse3`, version 3.10.0) on illumos, which
has no FUSE kernel module.  A file system written against libfuse's `struct fuse_lowlevel_ops` runs
unchanged; `fuse_session_mount()` starts an NFSv3 server inside the process on 127.0.0.1, and
`solnix-fuse-mount` mounts it with the kernel's own NFS client.  That is the FUSE-T design (macOS),
written from the FUSE 3 interface and RFC 1813.  The package is `pkgs/illumos/libfuse-solnix.nix`,
and the module that grants the helper its privileges is `modules/config/solnix-document-portal.nix`.

## Pieces

- `fuse_lowlevel.h`, `fuse-session.c`: the API: sessions, replies, buffer vectors, the inode and open
  tables, and invalidation.
- `nfs3-server.c`, `nfs3-procs.c`: NFSv3 over TCP (record marking, `xdr_callmsg`/`xdr_replymsg` from
  libnsl, XDR from `rpcgen` of the system's `nfs_prot.x` and `rpc_sztypes.x`).  Each NFS procedure
  becomes the matching FUSE operation.
- `fuse-mount.c`: `solnix-fuse-mount mount|umount 127.0.0.1:PORT MOUNTPOINT`, run by the library
  through `pfexec(1)`.  It holds `sys_mount` and `net_privaddr` and spends them only on the caller's
  own loopback server (checked with `getpeerucred(3C)`), mounted on the caller's own
  `$XDG_RUNTIME_DIR/doc`; the comment at its top lists what it refuses.
- `grantfs.c`: a test file system (a read-only view of the files a GRANTS list names), used by
  `scripts/test-libfuse-solnix.sh`.

## Security model

The server answers only connections from 127.0.0.1 that come from a reserved port (the kernel's
NFS client) or from a process of the owner (mount(8)'s user-space WebNFS lookup), and every call
other than NULL must carry AUTH_SYS with the owner's uid.  Another user, root included, gets
EACCES.  The mount is `nosuid` (the kernel forces it: with `sys_mount` alone, a user may mount only
on a directory they own).

## What NFS can't carry

- Invalidation.  `fuse_lowlevel_notify_inval_entry()` and `_inode()` bump the directory's (or
  file's) mtime, and the mount uses `noac`, so the client revalidates at the next lookup.  The cost
  of `noac` is measured in docs/xdg-desktop-portal-illumos.md.
- `forget`.  NFS file handles have no lifetime, so the inode table never shrinks while the session
  lives.  A handle carries the session's random cookie and the inode number; one from an earlier
  session, or for an inode never handed out, is `NFS3ERR_STALE`.
- Extended attributes and locks: the mount is `noxattr`, and NFSv3 locking goes through NLM, which
  this server doesn't speak; a WebNFS (`public`) mount locks locally on the client.
- Interrupts: an NFS call can't be cancelled, so the library has no `fuse_req_interrupted()`.
