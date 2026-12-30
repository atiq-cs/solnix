#!/usr/bin/env python3
# xdg-desktop-portal-illumos.py <src> <xdp-sealed-fd-illumos.c>: build xdg-desktop-portal 1.20.4 and its bundled libglnx (subprojects/libglnx) on illumos.
#
# libglnx is GNOME's Linux helper library: it calls Linux system calls by number, through syscall(2). Its
# glnx-missing-syscall.h picks the numbers by CPU alone (`defined __x86_64__` -> renameat2 316, memfd_create 319,
# copy_file_range 326, close_range 436, statx 332, open_tree 428, openat2 437), so on illumos amd64 each call would run
# whatever illumos system call has that number. Each table here also asks for __linux__, so on illumos no __NR_ number
# is defined and every wrapper takes the ENOSYS path libglnx already has (renameat2, memfd_create and copy_file_range
# return ENOSYS; close_range, open_tree and openat2 are not declared, and the callers use their openat()/closefrom()
# fallbacks). statx has no fallback in libglnx, and the portal needs it (trash, document paths), so this script gives
# glnx_statx() an fstatat(2) implementation: the fields fstatat fills, the mask set to those fields, the mount id from
# st_dev (illumos has one file system per st_dev, which is what the portal compares mount ids for).
#
# The rest: O_PATH (Linux's path-only descriptor) becomes O_RDONLY where libglnx opens directories with it (illumos's
# O_SEARCH needs a directory, and these are directories or files), AT_EMPTY_PATH is emulated by glnx_statx (an empty
# path means fstat of the descriptor), fstatfs's autofs check becomes fstatvfs's f_basetype, the extended-attribute
# functions return no attributes (illumos's are named-attribute directories, not the Linux xattr calls; nothing in the
# portal uses them), the Linux getdents64 directory walk keeps its #ifdef __linux__ and closefrom(3C) is libc's, and
# the test helper's prctl() is Linux-only. The portal's own sources: <sys/vfs.h> statfs's f_type (flatpak/snap rootfs
# checks) becomes "not that kind". The FUSE document portal is switched off by the meson option that
# patches/xdg-desktop-portal-1.20.4-document-portal-option.patch adds, not here.
#
# Every anchor must match the expected number of times, or the script exits non-zero (FATAL), so a new upstream version
# fails here instead of building something different.
import os
import sys

root = sys.argv[1]
done = []


def edit(rel, old, new, count=1):
    """Replace old with new in root/rel; old must occur exactly count times."""
    p = os.path.join(root, rel)
    s = open(p).read()
    if s.count(old) != count:
        sys.exit("FATAL: %s: anchor x%d (want %d): %r" % (rel, s.count(old), count, old[:90]))
    open(p, "w").write(s.replace(old, new))
    done.append(rel)


G = "subprojects/libglnx/"

# 1. The syscall-number tables: Linux only.
edit(G + "glnx-missing-syscall.h", "#    if defined __x86_64__\n", "#    if defined __x86_64__ && defined __linux__\n", 2)
edit(G + "glnx-missing-syscall.h", "#    if defined(__x86_64__)\n", "#    if defined(__x86_64__) && defined(__linux__)\n", 1)
edit(G + "glnx-missing-syscall.h", "#  elif defined(__x86_64__)\n", "#  elif defined(__x86_64__) && defined(__linux__)\n", 4)

# 1b. open_tree, openat2 and close_range: glnx-chase.c and glnx-backports.c call them unconditionally, so on illumos the
# blocks that declare them (and open_how, the RESOLVE_* and OPEN_TREE_* flags) are kept, and each wrapper fails with ENOSYS,
# which the callers already treat as "not supported" and fall back to openat()/closefrom(). copy_file_range's wrapper
# takes loff_t, a glibc name: off_t on illumos (largefile, 64-bit).
for name in ("open_tree", "openat2", "close_range"):
    edit(G + "glnx-missing-syscall.h", "#if !defined(HAVE_%s) && defined(__NR_%s)\n" % (name.upper(), name),
         "#if !defined(HAVE_%s) && (defined(__NR_%s) || !defined(__linux__))\n" % (name.upper(), name))
edit(G + "glnx-missing-syscall.h", "  return syscall(__NR_open_tree, dfd, filename, flags);\n",
     "#ifdef __linux__\n  return syscall(__NR_open_tree, dfd, filename, flags);\n#else\n  errno = ENOSYS;\n  return -1;\n#endif\n")
edit(G + "glnx-missing-syscall.h", "  return syscall(__NR_openat2, dfd, filename, buffer, size);\n",
     "#ifdef __linux__\n  return syscall(__NR_openat2, dfd, filename, buffer, size);\n#else\n  errno = ENOSYS;\n  return -1;\n#endif\n")
edit(G + "glnx-missing-syscall.h", "  return syscall (__NR_close_range, low, high, flags);\n",
     "#ifdef __linux__\n  return syscall (__NR_close_range, low, high, flags);\n#else\n  errno = ENOSYS;\n  return -1;\n#endif\n")
edit(G + "glnx-missing-syscall.h", "static inline ssize_t missing_copy_file_range(int fd_in, loff_t *off_in,\n"
     "                                              int fd_out, loff_t *off_out,\n",
     "#ifndef __linux__\ntypedef off_t loff_t;\n#endif\n"
     "static inline ssize_t missing_copy_file_range(int fd_in, loff_t *off_in,\n"
     "                                              int fd_out, loff_t *off_out,\n")

# 2. glnx_statx: an fstatat() implementation where there is no statx system call (the header's own struct and masks
# stay; they are libglnx's, not the kernel's, once the syscall is gone).
edit(G + "glnx-missing-syscall.h", "#if !defined(HAVE_GLNX_STATX) && defined(__NR_statx)\n",
     "#if !defined(HAVE_GLNX_STATX) && (defined(__NR_statx) || !defined(__linux__))\n")
edit(G + "glnx-missing-syscall.h",
     "\tmemset (buf, 0xbf, sizeof (*buf));\n\treturn syscall (__NR_statx, dfd, filename, flags, mask, buf);\n",
     """#ifdef __linux__
\tmemset (buf, 0xbf, sizeof (*buf));
\treturn syscall (__NR_statx, dfd, filename, flags, mask, buf);
#else
\t/* illumos: fstatat(2). An empty path (Linux's AT_EMPTY_PATH) is fstat of dfd. */
\tstruct stat st;
\tint r;
\t(void) mask;
\tif (filename[0] == '\\0')
\t  r = fstat (dfd, &st);
\telse
\t  r = fstatat (dfd, filename, &st, flags & AT_SYMLINK_NOFOLLOW);
\tif (r != 0)
\t  return -1;
\tmemset (buf, 0, sizeof (*buf));
\tbuf->stx_mask = GLNX_STATX_BASIC_STATS | GLNX_STATX_MNT_ID;
\tbuf->stx_blksize = st.st_blksize;
\tbuf->stx_nlink = st.st_nlink;
\tbuf->stx_uid = st.st_uid;
\tbuf->stx_gid = st.st_gid;
\tbuf->stx_mode = st.st_mode;
\tbuf->stx_ino = st.st_ino;
\tbuf->stx_size = st.st_size;
\tbuf->stx_blocks = st.st_blocks;
\tbuf->stx_atime.tv_sec = st.st_atim.tv_sec; buf->stx_atime.tv_nsec = st.st_atim.tv_nsec;
\tbuf->stx_mtime.tv_sec = st.st_mtim.tv_sec; buf->stx_mtime.tv_nsec = st.st_mtim.tv_nsec;
\tbuf->stx_ctime.tv_sec = st.st_ctim.tv_sec; buf->stx_ctime.tv_nsec = st.st_ctim.tv_nsec;
\tbuf->stx_dev_major = major (st.st_dev);
\tbuf->stx_dev_minor = minor (st.st_dev);
\tbuf->stx_rdev_major = major (st.st_rdev);
\tbuf->stx_rdev_minor = minor (st.st_rdev);
\tbuf->stx_mnt_id = (uint64_t) st.st_dev;
\treturn 0;
#endif
""")
edit(G + "glnx-missing-syscall.h", '#include "libglnx-config.h"\n#include <glib.h>\n#include <stdint.h>\n',
     '#include "libglnx-config.h"\n#include <glib.h>\n#include <stdint.h>\n'
     '#ifndef __linux__\n#include <fcntl.h>\n#include <string.h>\n#include <sys/stat.h>\n#include <sys/mkdev.h>\n#endif\n')

# 3. Linux-only flags and headers.
edit(G + "glnx-missing.h", '#include "glnx-missing-syscall.h"\n',
     '#ifndef __linux__\n#ifndef O_PATH\n#define O_PATH 0\n#endif\n#ifndef AT_EMPTY_PATH\n#define AT_EMPTY_PATH 0\n#endif\n'
     '#ifndef AT_NO_AUTOMOUNT\n#define AT_NO_AUTOMOUNT 0\n#endif\n#ifndef TEMP_FAILURE_RETRY\n'
     '#define TEMP_FAILURE_RETRY(expression) ({ long int __r; do __r = (long int) (expression); '
     'while (__r == -1L && errno == EINTR); __r; })\n#endif\n#endif\n#include "glnx-missing-syscall.h"\n')
edit(G + "glnx-chase.c", "#include <sys/statfs.h>\n#include <sys/syscall.h>\n#include <sys/vfs.h>\n",
     "#ifdef __linux__\n#include <sys/statfs.h>\n#include <sys/vfs.h>\n#else\n#include <sys/statvfs.h>\n#endif\n"
     "#include <sys/syscall.h>\n")
# the autofs check of open_tree's fallback: fstatvfs's f_basetype names the file system type on illumos
edit(G + "glnx-chase.c", "      struct statfs stfs;\n",
     "#ifdef __linux__\n      struct statfs stfs;\n#else\n      struct statvfs stfs;\n"
     "#define fstatfs fstatvfs\n#define GLNX_IS_AUTOFS(s) (strcmp ((s).f_basetype, \"autofs\") == 0)\n#endif\n")
edit(G + "glnx-chase.c", "stfs.f_type == AUTOFS_SUPER_MAGIC", "GLNX_IS_AUTOFS (stfs)", 2)
edit(G + "glnx-chase.c", '#define AUTOFS_SUPER_MAGIC 0x0187 /* man fstatfs */\n',
     '#define AUTOFS_SUPER_MAGIC 0x0187 /* man fstatfs */\n#ifdef __linux__\n'
     '#define GLNX_IS_AUTOFS(s) ((s).f_type == AUTOFS_SUPER_MAGIC)\n#endif\n')
edit(G + "glnx-fdio.h", "#include <sys/xattr.h>\n", "#ifdef __linux__\n#include <sys/xattr.h>\n#endif\n")
edit(G + "glnx-xattrs.h", "#include <sys/xattr.h>\n", "#ifdef __linux__\n#include <sys/xattr.h>\n#endif\n")
edit(G + "glnx-backport-testutils.c", "#include <sys/prctl.h>\n", "#ifdef __linux__\n#include <sys/prctl.h>\n#endif\n")
edit(G + "glnx-backport-testutils.c", "  (void) prctl (PR_SET_DUMPABLE, 0, 0, 0, 0);\n",
     "#ifdef __linux__\n  (void) prctl (PR_SET_DUMPABLE, 0, 0, 0, 0);\n#endif\n")

# 3b. struct dirent has no d_type on illumos. Every d_type read in libglnx and the portal comes after
# glnx_dirfd_iterator_next_dent_ensure_dtype() (or, in xdp_map_pids_full, after readdir of /proc), so those reads
# become a type looked up with fstatat: GLNX_DT(dfd, dent) is DT_DIR/DT_REG/... on illumos and d_type on Linux.
edit(G + "glnx-dirfd.h", "G_BEGIN_DECLS\n",
     "G_BEGIN_DECLS\n#ifndef __linux__\n#ifndef DT_UNKNOWN\n#define DT_UNKNOWN 0\n#define DT_FIFO 1\n#define DT_CHR 2\n"
     "#define DT_DIR 4\n#define DT_BLK 6\n#define DT_REG 8\n#define DT_LNK 10\n#define DT_SOCK 12\n#endif\n"
     "#define IFTODT(mode) (((mode) & 0170000) >> 12)\n"
     "static inline unsigned char glnx_dent_type (int dfd, const char *name)\n"
     "{ struct stat st; return fstatat (dfd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 ? IFTODT (st.st_mode) : DT_UNKNOWN; }\n"
     "#define GLNX_DT(dfd, dent) glnx_dent_type ((dfd), (dent)->d_name)\n"
     "#else\n#define GLNX_DT(dfd, dent) ((dent)->d_type)\n#endif\n")
# ensure_dtype: on illumos there is nothing to fill in
edit(G + "glnx-dirfd.c", "      if (ret_dent->d_type == DT_UNKNOWN)\n",
     "#ifdef __linux__\n      if (ret_dent->d_type == DT_UNKNOWN)\n")
edit(G + "glnx-dirfd.c", "          ret_dent->d_type = IFTODT (stbuf.st_mode);\n        }\n",
     "          ret_dent->d_type = IFTODT (stbuf.st_mode);\n        }\n#endif\n")
edit(G + "glnx-shutil.c", "      if (dent->d_type == DT_DIR)\n", "      if (GLNX_DT (dfd_iter->fd, dent) == DT_DIR)\n")
edit("src/trash.c", "      if (dent->d_type == DT_DIR)\n", "      if (GLNX_DT (dfd_iter.fd, dent) == DT_DIR)\n")
edit("src/xdp-utils.c", "      if (de->d_type != DT_DIR)\n", "      if (GLNX_DT (dirfd (proc), de) != DT_DIR)\n")
# the two portal files that use these without libglnx's headers get them (O_PATH, GLNX_DT, DT_DIR)
edit("src/xdp-utils.c", '#include "xdp-utils.h"\n', '#include "xdp-utils.h"\n#include <libglnx.h>\n')
edit("src/xdp-documents.c", '#include "xdp-utils.h"\n', '#include "xdp-utils.h"\n#include <libglnx.h>\n')

# 3c. glnx-fdio: FICLONE (a Linux ioctl number; its ioctl() fails with ENOTTY/EINVAL on illumos and the copy falls back),
# fallocate (posix_fallocate on illumos, the same space reservation), and the console's TIOCGWINSZ (<sys/termios.h>).
edit(G + "glnx-fdio.c", "#ifndef FICLONE\n#define FICLONE _IOW(0x94, 9, int)\n#endif\n",
     "#ifndef FICLONE\n#ifdef __linux__\n#define FICLONE _IOW(0x94, 9, int)\n#else\n#define FICLONE (-1)\n#endif\n#endif\n")
edit(G + "glnx-fdio.h", "  if (fallocate (fd, 0, offset, size) < 0)\n",
     "#ifdef __linux__\n  if (fallocate (fd, 0, offset, size) < 0)\n#else\n  if ((errno = posix_fallocate (fd, offset, size)) != 0)\n#endif\n")
edit(G + "glnx-console.c", "#include <sys/ioctl.h>\n", "#include <sys/ioctl.h>\n#ifndef __linux__\n#include <sys/termios.h>\n#endif\n")

# 3d. Sealed fds (validated icons and sounds): no memfd or file seals on illumos. ./xdp-sealed-fd-illumos.c (argv[2]) has
# the replacement and says why it keeps the guarantee: take_memfd copies the caller's fd into a private shm object,
# from_bytes writes into one, and no seal is added or checked.
SF = "src/xdp-sealed-fd.c"
shim = open(sys.argv[2]).read()
edit(SF, '#include "xdp-sealed-fd.h"\n', '#include "xdp-sealed-fd.h"\n#ifndef __linux__\n' + shim + '#endif\n')
edit(SF, "#define REQUIRED_SEALS (F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SHRINK)\n",
     "#ifdef __linux__\n#define REQUIRED_SEALS (F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SHRINK)\n#endif\n")
edit(SF, "  g_return_val_if_fail (fd != -1, NULL);\n\n  seals = fcntl (fd, F_GET_SEALS);\n",
     "  g_return_val_if_fail (fd != -1, NULL);\n\n"
     "#ifndef __linux__\n"
     "  (void) seals;\n"
     "  {\n"
     "    int copy = xdp_private_copy (fd);\n"
     "    if (copy == -1)\n"
     "      {\n"
     "        saved_errno = errno;\n"
     "        g_set_error (error, G_IO_ERROR, g_io_error_from_errno (saved_errno),\n"
     "                     \"copying the fd: %s\", g_strerror (saved_errno));\n"
     "        return NULL;\n"
     "      }\n"
     "    sealed_fd = g_object_new (XDP_TYPE_SEALED_FD, NULL);\n"
     "    sealed_fd->fd = copy;\n"
     "    return g_steal_pointer (&sealed_fd);\n"
     "  }\n"
     "#else\n"
     "  seals = fcntl (fd, F_GET_SEALS);\n")
edit(SF, "  else if (fcntl (fd, F_ADD_SEALS, REQUIRED_SEALS) == -1)\n    saved_errno = errno;\n",
     "  else if (fcntl (fd, F_ADD_SEALS, REQUIRED_SEALS) == -1)\n    saved_errno = errno;\n#endif\n")
edit(SF, "  if (fcntl (fd, F_ADD_SEALS, REQUIRED_SEALS) == -1)\n    {\n      saved_errno = errno;\n",
     "#ifdef __linux__\n  if (fcntl (fd, F_ADD_SEALS, REQUIRED_SEALS) == -1)\n#else\n  if (0)\n#endif\n    {\n      saved_errno = errno;\n")

# 3e. O_PATH (a descriptor that names a file without opening it) is 0 on illumos (glnx-missing.h above), so the document
# opens are plain read-only opens, and xdp-app-info.c's "(fd_flags & O_PATH) == O_PATH", always true with 0, is false:
# a passed fd takes the regular-file path.
edit("src/xdp-app-info.c", "  if ((fd_flags & O_PATH) == O_PATH)\n",
     "#ifdef __linux__\n  if ((fd_flags & O_PATH) == O_PATH)\n#else\n  if (0)\n#endif\n")

# 3f. sendfile(3EXT) is in libsendfile on illumos (glibc has it in libc): a dependency of libglnx, so every program that
# links libglnx.a gets it.
edit(G + "meson.build", "libglnx_deps = [\n  dependency('gio-2.0'),\n  dependency('gio-unix-2.0'),\n]\n",
     "libglnx_deps = [\n  dependency('gio-2.0'),\n  dependency('gio-unix-2.0'),\n]\n"
     "if host_machine.system() != 'linux'\n  libglnx_deps += cc.find_library('sendfile')\nendif\n")

# 4. Extended attributes: no attributes on illumos (see the header comment). The whole file's Linux body is kept for
# Linux; illumos gets the eight entry points with the same signatures.
X = G + "glnx-xattrs.c"
s = open(os.path.join(root, X)).read()
if s.count("#include <glnx-local-alloc.h>\n") != 1:
    sys.exit("FATAL: %s: include anchor" % X)
head, body = s.split("#include <glnx-local-alloc.h>\n")
open(os.path.join(root, X), "w").write(head + "#include <glnx-local-alloc.h>\n#ifdef __linux__\n" + body + """#else
/* illumos: no Linux extended attributes. Reading gives an empty set, writing an empty set succeeds, anything else
 * fails with ENOTSUP, as a Linux file system without xattr support answers. */
#include <errno.h>
static GVariant *
glnx_empty_xattrs (void)
{
  return g_variant_ref_sink (g_variant_new_array (G_VARIANT_TYPE ("(ayay)"), NULL, 0));
}
gboolean
glnx_dfd_name_get_all_xattrs (int dfd, const char *name, GVariant **out_xattrs, GCancellable *cancellable, GError **error)
{
  if (out_xattrs) *out_xattrs = glnx_empty_xattrs ();
  return TRUE;
}
gboolean
glnx_fd_get_all_xattrs (int fd, GVariant **out_xattrs, GCancellable *cancellable, GError **error)
{
  if (out_xattrs) *out_xattrs = glnx_empty_xattrs ();
  return TRUE;
}
gboolean
glnx_dfd_name_set_all_xattrs (int dfd, const char *name, GVariant *xattrs, GCancellable *cancellable, GError **error)
{
  if (xattrs == NULL || g_variant_n_children (xattrs) == 0) return TRUE;
  errno = ENOTSUP;
  return glnx_throw_errno_prefix (error, "setting xattrs");
}
gboolean
glnx_fd_set_all_xattrs (int fd, GVariant *xattrs, GCancellable *cancellable, GError **error)
{
  return glnx_dfd_name_set_all_xattrs (fd, "", xattrs, cancellable, error);
}
GBytes *
glnx_lgetxattrat (int dfd, const char *subpath, const char *attribute, GError **error)
{
  errno = ENOTSUP;
  return glnx_null_throw_errno_prefix (error, "lgetxattr(%s)", attribute);
}
GBytes *
glnx_fgetxattr_bytes (int fd, const char *attribute, GError **error)
{
  errno = ENOTSUP;
  return glnx_null_throw_errno_prefix (error, "fgetxattr(%s)", attribute);
}
gboolean
glnx_lsetxattrat (int dfd, const char *subpath, const char *attribute, const guint8 *value, gsize len, int flags,
                  GError **error)
{
  errno = ENOTSUP;
  return glnx_throw_errno_prefix (error, "lsetxattr(%s)", attribute);
}
#endif
""")
done.append(X)

# 5. The portal: statfs f_type checks (the caller is on a FUSE rootfs: flatpak/snap detection) answer "no" on illumos.
for f in ("src/xdp-app-info.c", "src/xdp-app-info-flatpak.c", "src/xdp-app-info-snap.c"):
    edit(f, "#include <sys/vfs.h>\n", "#ifdef __linux__\n#include <sys/vfs.h>\n#endif\n")
edit("src/xdp-app-info-flatpak.c",
     "          if (statfs (root_path, &buf) == 0 &&\n              buf.f_type == 0x65735546) /* FUSE_SUPER_MAGIC */\n",
     "#ifdef __linux__\n          if (statfs (root_path, &buf) == 0 &&\n              buf.f_type == 0x65735546) /* FUSE_SUPER_MAGIC */\n"
     "#else\n          if (0)\n#endif\n")
edit("src/xdp-app-info-flatpak.c", "          struct statfs buf;\n", "#ifdef __linux__\n          struct statfs buf;\n#endif\n")

# The permission store asks whether its database is on NFS (statfs f_type 0x6969) to pick how gvdb writes it:
# statvfs's f_basetype on illumos.
edit("document-portal/permission-db.c", "#include <sys/statfs.h>\n",
     "#ifdef __linux__\n#include <sys/statfs.h>\n#else\n#include <sys/statvfs.h>\n#endif\n")
edit("document-portal/permission-db.c", "  struct statfs statfs_buffer;\n",
     "#ifdef __linux__\n  struct statfs statfs_buffer;\n#else\n  struct statvfs statfs_buffer;\n#endif\n")
edit("document-portal/permission-db.c", "  statfs_result = statfs (dirname, &statfs_buffer);\n",
     "#ifdef __linux__\n  statfs_result = statfs (dirname, &statfs_buffer);\n#else\n"
     "  statfs_result = statvfs (dirname, &statfs_buffer);\n#endif\n")
edit("document-portal/permission-db.c", "  return statfs_buffer.f_type == 0x6969;\n",
     "#ifdef __linux__\n  return statfs_buffer.f_type == 0x6969;\n#else\n"
     "  return strcmp (statfs_buffer.f_basetype, \"nfs\") == 0;\n#endif\n")

print("xdg-desktop-portal-illumos: edited %d places in %s" % (len(done), ", ".join(sorted(set(done)))))
