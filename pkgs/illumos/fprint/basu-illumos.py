#!/usr/bin/env python3
# basu-illumos.py <basu-src>: make the basu 0.2.1 tree build on illumos.  Each edit is guarded: a missing anchor FAILS.
import os
import sys

root = sys.argv[1]


def edit(path, old, new, count=1):
    p = os.path.join(root, path)
    s = open(p).read()
    if s.count(old) != count:
        sys.exit("FATAL: basu %s: anchor x%d (want %d): %r" % (path, s.count(old), count, old[:80]))
    open(p, "w").write(s.replace(old, new))


# illumos headers: _XOPEN_SOURCE 600 gives struct msghdr its msg_control (XPG4.2 sockets) and getpwuid_r() its POSIX
# argument list, and __EXTENSIONS__ exposes the rest of what _GNU_SOURCE exposes on glibc.  config.h is force-included
# into every unit.
edit("meson.build", "conf.set('_GNU_SOURCE', true)\n",
     "conf.set('_GNU_SOURCE', true)\n"
     "if host_machine.system() == 'sunos'\n"
     "        conf.set('_XOPEN_SOURCE', 600)\n"
     "        conf.set('__EXTENSIONS__', true)\n"
     "endif\n")
# The socket calls live in libsocket (the XPG4.2 __xnet_* ones there too) and getaddrinfo() in libnsl's neighbour libsocket.
edit("meson.build", "librt = cc.find_library('rt')\n",
     "librt = cc.find_library('rt')\n"
     "if host_machine.system() == 'sunos'\n"
     "        librt = [librt, cc.find_library('socket'), cc.find_library('nsl')]\n"
     "endif\n")
for h in ("src/basic/alloc-util.h", "src/basic/process-util.h", "src/basic/string-util.h"):
    edit(h, "#ifdef __linux__\n#include <alloca.h>\n#endif\n", "#if defined(__linux__) || defined(__sun)\n#include <alloca.h>\n#endif\n")
# illumos libc has no mempcpy().
edit("src/basic/alloc-util.h", "#ifdef __FreeBSD__\n#define mempcpy __builtin_mempcpy\n#endif\n",
     "#ifdef __FreeBSD__\n#define mempcpy __builtin_mempcpy\n#endif\n"
     "#ifdef __sun\n"
     "static inline void *basu_mempcpy(void *dst, const void *src, size_t n) {\n"
     "        return (char *) memcpy(dst, src, n) + n;\n"
     "}\n#define mempcpy basu_mempcpy\n#endif\n")
edit("src/basic/terminal-util.c", "#ifdef __linux__\n#include <sys/sysmacros.h>\n", "#if defined(__linux__) || defined(__sun)\n#include <sys/sysmacros.h>\n")
edit("src/basic/log.h", "#include <syslog.h>\n",
     "#include <syslog.h>\n\n#ifndef LOG_PRI\n#define LOG_PRI(p) ((p) & LOG_PRIMASK)\n#endif\n")
edit("src/basic/missing.h", "#ifdef __FreeBSD__\n#define ENOMEDIUM",
     "#if defined(__sun) && !defined(ENOMEDIUM)\n#include <limits.h>\n#define ENOMEDIUM       (INT_MAX - 1)\n#endif\n\n"
     "#ifdef __FreeBSD__\n#define ENOMEDIUM")
edit("src/basic/fileio.c", '#include "alloc-util.h"\n',
     '#include "alloc-util.h"\n\n#ifdef __sun\n#define ferror_unlocked(f) ferror(f)\n#endif\n')
# illumos has no file sealing: say so, rather than pretend the memfd is sealed.
edit("src/basic/memfd-util.c", "#if defined(__FreeBSD__) && __FreeBSD__ < 13\n        return 0;\n#else",
     "#if defined(__FreeBSD__) && __FreeBSD__ < 13\n        return 0;\n#elif defined(__sun)\n        return -EOPNOTSUPP;\n#else")
# Peer credentials: illumos has getpeerucred(3C) in place of SO_PEERCRED, and no SO_PEERSEC.
edit("src/basic/socket-util.h", "#ifdef __FreeBSD__\nstruct ucred {", "#if defined(__FreeBSD__) || defined(__sun)\nstruct ucred {")
edit("src/basic/socket-util.c", "#ifdef __FreeBSD__\n#include <sys/ucred.h>\n#include <sys/un.h>\n#endif\n",
     "#ifdef __FreeBSD__\n#include <sys/ucred.h>\n#include <sys/un.h>\n#endif\n#ifdef __sun\n#include <ucred.h>\n#endif\n")
edit("src/basic/socket-util.c", "        *ucred = u;\n#else\n        socklen_t n = sizeof(struct ucred);",
     "        *ucred = u;\n#elif defined(__sun)\n"
     "        ucred_t *uc = NULL;\n\n"
     "        assert(fd >= 0);\n"
     "        assert(ucred);\n\n"
     "        if (getpeerucred(fd, &uc) < 0)\n"
     "                return -errno;\n\n"
     "        ucred->pid = ucred_getpid(uc);\n"
     "        ucred->uid = ucred_geteuid(uc);\n"
     "        ucred->gid = ucred_getegid(uc);\n"
     "        ucred_free(uc);\n"
     "#else\n        socklen_t n = sizeof(struct ucred);")
edit("src/basic/socket-util.c", "int getpeersec(int fd, char **ret) {\n#ifdef __FreeBSD__\n",
     "int getpeersec(int fd, char **ret) {\n#if defined(__FreeBSD__) || defined(__sun)\n")
# Byte order: no <byteswap.h>; the gcc builtins.  <endian.h> declares le64toh() and friends.
edit("src/libsystemd/sd-bus/bus-message.h", "#ifdef __FreeBSD__\n#include <sys/endian.h>\n#else\n#include <byteswap.h>\n#endif\n",
     "#ifdef __FreeBSD__\n#include <sys/endian.h>\n#elif defined(__sun)\n#include <endian.h>\n#else\n#include <byteswap.h>\n#endif\n")
edit("src/libsystemd/sd-bus/bus-message.h", "#ifdef __FreeBSD__\n#define bswap_16 bswap16\n",
     "#ifdef __sun\n#define bswap_16 __builtin_bswap16\n#define bswap_32 __builtin_bswap32\n#define bswap_64 __builtin_bswap64\n#endif\n\n"
     "#ifdef __FreeBSD__\n#define bswap_16 bswap16\n")
edit("src/libsystemd/sd-bus/bus-gvariant.c", "#ifdef __FreeBSD__\n#include <sys/endian.h>\n#endif\n",
     "#ifdef __FreeBSD__\n#include <sys/endian.h>\n#elif defined(__sun)\n#include <endian.h>\n#endif\n")
# The auth nul byte: a client passes no in-band credentials on illumos (as libdbus there); dbus-daemon reads the
# peer's with getpeerucred().
edit("src/libsystemd/sd-bus/bus-socket.c", "static int bus_socket_write_null_byte(sd_bus *b) {\n#if defined(__linux__)\n",
     "static int bus_socket_write_null_byte(sd_bus *b) {\n#if defined(__sun)\n"
     "        ssize_t k = send(b->output_fd, \"\", 1, MSG_DONTWAIT|MSG_NOSIGNAL);\n"
     "        if (k < 0)\n"
     "                return errno == EAGAIN ? 0 : -errno;\n"
     "        b->send_null_byte = false;\n"
     "        return 1;\n"
     "#else\n#if defined(__linux__)\n")
edit("src/libsystemd/sd-bus/bus-socket.c",
     "        b->send_null_byte = false;\n        return 1;\n}\n\nstatic int bus_socket_write_auth(",
     "        b->send_null_byte = false;\n        return 1;\n#endif\n}\n\nstatic int bus_socket_write_auth(")
edit("src/test/tests.c", "#ifdef __FreeBSD__\n#define program_invocation_short_name", "#if defined(__FreeBSD__) || defined(__sun)\n#define program_invocation_short_name")
