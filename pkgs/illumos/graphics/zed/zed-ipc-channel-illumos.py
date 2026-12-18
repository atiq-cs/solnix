#!/usr/bin/env python3
"""zed-ipc-channel-illumos.py <vendordir> -- let the vendored ipc-channel crate build and work on
illumos/Solaris.

ipc-channel selects its OS backend in src/platform/mod.rs: a unix backend for
any(linux, openbsd, freebsd), a macos backend, a windows backend, and an in-process fallback for
android/ios/wasi/unknown.  illumos matches none, so the `os` module is undefined and three
re-exports fail E0432.

illumos has the AF_UNIX + SOCK_SEQPACKET sockets, SCM_RIGHTS fd passing and POSIX shm_open the unix
backend uses (all present in illumos libc and the libc crate's solarish bindings), and the backend
already has non-linux fallbacks for the Linux-only bits (SOCK_CLOEXEC/MSG_CMSG_CLOEXEC default to 0,
memfd_create falls back to shm_open, IovLen/MsgControlLen are the non-gnu i32/socklen_t).  So add
illumos+solaris to the two unix-backend gates.

One correctness fix: the backend hardcodes `const SCM_RIGHTS: c_int = 0x01`, which is right for
Linux/FreeBSD/OpenBSD but wrong on illumos, where SCM_RIGHTS is 0x1010 (verified in the libc crate's
solarish bindings and sys/socket.h).  Using the wrong control-message type would break fd passing at
run time, so define it per-target.

Each edit asserts its anchor count and dies otherwise.  ipc-channel is vendored, so the caller
re-stamps its .cargo-checksum.json after this runs.
"""
import sys

VENDOR = sys.argv[1]
CRATE = f"{VENDOR}/ipc-channel"


def edit(path, old, new, count=1):
    """Replace exactly `count` occurrences of `old` with `new` in CRATE/path, or die."""
    p = f"{CRATE}/{path}"
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != count:
        sys.exit(f"FATAL: zed-ipc-channel-illumos anchor in {path} found {n} times "
                 f"(want {count}): {old[:70]!r}")
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print(f"zed-ipc-channel-illumos {path}: {count} edit(s)", file=sys.stderr)


# 1. Route illumos/solaris to the unix backend (the `mod unix` and `mod os` gates, two occurrences
# of the same any(...) list).  illumos runs the same AF_UNIX/SOCK_SEQPACKET/shm_open path freebsd
# and openbsd use.
edit("src/platform/mod.rs",
     'any(target_os = "linux", target_os = "openbsd", target_os = "freebsd")',
     'any(target_os = "linux", target_os = "openbsd", target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris")',
     count=2)

# 2. SCM_RIGHTS: 0x01 on Linux/BSD, 0x1010 on illumos/Solaris.  A wrong cmsg_type silently breaks
# fd passing, so set the illumos value rather than inherit the BSD one.
edit("src/platform/unix/mod.rs",
     'const SCM_RIGHTS: c_int = 0x01;',
     '#[cfg(not(any(target_os = "illumos", target_os = "solaris")))]\n'
     'const SCM_RIGHTS: c_int = 0x01;\n'
     '#[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     'const SCM_RIGHTS: c_int = 0x1010;')

# 3. mio and tempfile are unconditionally imported by the unix backend but their Cargo.toml target
# gates name only linux/openbsd/freebsd, so on illumos they are not pulled (E0432).  Widen the two
# gates (sc is #[cfg(memfd, linux)]-gated in code, so illumos does not need it and its gate is left
# alone).  Target each by its .dependencies.<crate> suffix so only those two move.
edit("Cargo.toml",
     '[target.\'cfg(any(target_os = "linux", target_os = "openbsd", target_os = "freebsd"))\'.dependencies.mio]',
     '[target.\'cfg(any(target_os = "linux", target_os = "openbsd", target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris"))\'.dependencies.mio]')
edit("Cargo.toml",
     '[target.\'cfg(any(target_os = "linux", target_os = "openbsd", target_os = "freebsd"))\'.dependencies.tempfile]',
     '[target.\'cfg(any(target_os = "linux", target_os = "openbsd", target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris"))\'.dependencies.tempfile]')

# 4. POLLRDHUP: a Linux poll(2) extension (libc::POLLRDHUP on linux, a hardcoded 0x4000 on freebsd).
# illumos poll(2) has no POLLRDHUP (not in sys/poll.h or the libc crate), so request 0 there: the
# peer-half-close detection POLLRDHUP adds is lost, but POLLHUP still fires and passing an undefined
# poll bit risks POLLNVAL.  Add an illumos+solaris arm defining POLLRDHUP as 0.
edit("src/platform/unix/mod.rs",
     '                #[cfg(target_os = "freebsd")]\n'
     '                const POLLRDHUP: libc::c_short = 0x4000;\n',
     '                #[cfg(target_os = "freebsd")]\n'
     '                const POLLRDHUP: libc::c_short = 0x4000;\n'
     '                // illumos poll(2) has no POLLRDHUP; do not request it (POLLHUP still fires).\n'
     '                #[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     '                const POLLRDHUP: libc::c_short = 0;\n')

print("zed-ipc-channel-illumos applied", file=sys.stderr)
