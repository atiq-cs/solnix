# nix-illumos-patches/234: illumos source fixes for Nix 2.34.9

The patches this directory carries are the illumos-specific source changes needed to build and run upstream Nix 2.34.9
(the meson build) on x86_64-solaris, plus the solnix: flake scheme. Every patch applies with `patch -p1` against a clean
Nix 2.34.9 source tree (github NixOS/nix tag 2.34.9), in numeric order. The derivation is `../../nix234.nix`
(packages.x86_64-solaris.nix_2_34).

They are the 2.24 series (`../224`) carried forward, plus ten fixes 2.34 needs. Numbers keep the 2.24 meaning; 0002 is
gone because 2.34 no longer has the code it patched.

| # | file | what / why |
|---|------|------------|
| 0001 | `src/libutil/terminal.cc` | include `<sys/termios.h>` for `struct winsize`/`TIOCGWINSZ` (illumos `<sys/ioctl.h>` does not pull them in) |
| 0003 | `src/libstore/unix/build/derivation-builder.cc` | supply `cfmakeraw()` and push STREAMS `ptem`/`ldterm` onto the build pty slave before `tcgetattr`/`tcsetattr` (else EINVAL aborts every build) |
| 0004 | `src/libstore/unix/pathlocks.cc` | drop `LOCK_NB` when releasing an flock (illumos rejects `flock(fd, LOCK_UN\|LOCK_NB)` with EINVAL; the `~FdLock` destructor threw) |
| 0005 | `src/libutil/current-process.cc` | `getSelfExe()` via `/proc/self/path/a.out` under `__sun` |
| 0006 | `src/libcmd/unix/unix-socket-server.cc` | learn a daemon client's uid with `getpeerucred()` (illumos has neither `SO_PEERCRED` nor `LOCAL_PEERCRED`), so `trusted-users` can match |
| 0007 | `src/libstore/local-gc.cc` | find runtime GC roots through `/proc/<pid>/path/*`, and skip ENAMETOOLONG/EINVAL in `readProcLink` (illumos `/proc/<pid>/cwd` readlinks to 0 bytes) |
| 0008 | `src/libfetchers/solnix.cc` (new), `fetchers.cc`, `meson.build` | NOT an illumos fix: the `solnix:` flake input scheme (`solnix:#x`, `solnix:<branch\|tag\|commit-prefix>#x`, `solnix:<repo>/<ref>#x`), rewritten to a plain git input on git.solnix.io ($NIX_SOLNIX_GIT_URL). 224/0008 ported to the 2.34 fetcher API |
| 0009 | `src/libstore/unix/user-lock.cc`, `src/libutil/unix/processes.cc` | build users under `__sun`, and `killUser()` via `sigsendset(POP_DIFF, P_UID uid, P_PID self)` (`kill(-1)` also kills the caller on illumos) |
| 0010 | `src/libstore/filetransfer.cc` | no `std::call_once(curl_global_init)` in the curlFileTransfer constructor. builtin:fetchurl runs in a forked builder child; a parent thread inside that call_once at fork left the child parked forever in pthread_once (2.24.15: 2 hangs in 124 runs at -j 4). `initLibStore()` already calls `curl_global_init()` before any thread or fork |
| 0011 | `src/nix/crash-handler.cc` | `BOOST_STACKTRACE_GNU_SOURCE_NOT_REQUIRED` under `__sun`, as upstream does for Darwin and FreeBSD |
| 0012 | `src/libstore/meson.build`, `src/libcmd/meson.build`, `src/nix/meson.build` | link libsocket on sunos (accept, shutdown, getifaddrs); libutil already does |
| 0013 | `nix-meson-build-support/default-system-cpu/meson.build`, `src/libstore/meson.build`, `tests/functional/meson.build` | the system is `x86_64-solaris` (as the 2.24 autotools build said), not meson's `x86_64-sunos`, which would refuse every solnix drv |
| 0014 | `src/libstore/unix/build/derivation-builder.cc` | `grantpt()` the build pty when there is no build user (single-user nix, an unprivileged test run): else every build fails "opening pseudoterminal slave: Permission denied". macOS already does it |
| 0015 | `src/libutil/unix/file-system-at.cc` | `fchmodatTryNoFollow` passes `AT_SYMLINK_NOFOLLOW` on illumos too (illumos returns EOPNOTSUPP for a symlink, as the caller expects); without it a symlink inside a tree being deleted could chmod a file outside it |
| 0016 | `src/libstore/local-gc.cc` | no `lsof` run for GC roots under `__sun`: illumos has no lsof, so every gc logged an exec error, and 0007's `/proc/<pid>/path` walk already finds what lsof would |
| 0017 | `src/libstore/unix/build/derivation-builder.cc` | end the recursive-nix daemon thread when `stopDaemon()` closes its socket: illumos `shutdown()` of a listening socket fails ENOTCONN, so `stopDaemon()` closes it, and the thread's `accept()` then sees ENOTCONN or EBADF, which the loop did not treat as the stop; it threw, and `std::terminate` aborted nix after every recursive-nix build (functional tests recursive, ca/recursive, dyn-drv/dep-built-drv-2) |
| 0018 | `src/nix/self-exe.cc` | keep the `NIX_BIN_DIR` literal whole in `getNixBin()`: gcc -O2 split it into overlapping 16-byte constants, one holding the store hash's last character alone, so `nix-store --check`'s hash rewrite missed it and bin/nix differed in one byte |
| 0019 | `src/libstore/include/nix/store/local-settings.hh` | the `external-builders` help text's example JSON names Nix's default build dir (`/nix/var/nix/builds/...`), not a macOS `/private/tmp/nix-build-*` run dir: the publish gate (B8) fails an out that names one, and the text is compiled into libnixstore |

0001, 0003 to 0007, 0009, and 0010 to 0019 could go upstream; that is the maintainer's call.

## Build-environment details (in the derivation, not here)

- boost 1.89 from b2 gets a SONAME on solaris only with a two-line gcc.jam edit (`../../nix234-deps.nix`).
- boost is `-isystem` (meson's include_type), else its headers trip nix's `-Werror=suggest-override`; nix's header-only
  deps are prefix-mapped out of `__FILE__` and DWARF, as for 2.24.
- libmain includes `openssl/crypto.h` without a meson dependency: openssl is a dep of the whole build, as nixpkgs
  passes it to libmain.
- `-Dlibexpr:gc=disabled` (as 2.24's `--disable-gc`), markdown and cpuid off, seccomp Linux-only, s3-aws-auth off.
