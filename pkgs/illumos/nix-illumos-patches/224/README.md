# nix-illumos-patches/224 — illumos source fixes for Nix 2.24.15

The patches this directory carries are the complete illumos-specific source
churn needed to build and run upstream Nix 2.24.15 (autotools path) on
x86_64-solaris. Every patch applies with `patch -p1` (or `git apply`) against a
clean Nix 2.24.15 source tree, in numeric order. Discovery and proofs are in
`docs/spike-nix-upgrade-notes.md`; the reproducible build driver is
`scripts/oi-nix224-setup.sh`; the hermetic derivation is `../nix224.nix`.

Modern Nix already partitions its Linux-only code (`platform.mk` sets
`HOST_SOLARIS`/`HOST_UNIX`, so seccomp/namespaces/personality never compile) and
feature-detects statvfs/pipe2/xattr, so the 2.3.16 hazard list collapses to
these seven; 0008 adds the solnix: scheme, 0009 build users, 0010-0011 upstream's
fix for untrusted repair requests (GHSA-jwvx-xq5j-gc56), 0012-0013 the
builtin:fetchurl hangs after fork, 0014-0015 upstream's NAR parser and
daemon hardening (GHSA-vh5x-56v6-4368), and 0018-0020 upstream's fixes for
CVE-2026-39860, CVE-2026-110449 and GHSA-gr92-w2r5-qw5p.

| # | file | what / why |
|---|------|------------|
| 0001 | `src/libutil/terminal.cc` | include `<sys/termios.h>` for `struct winsize`/`TIOCGWINSZ` (illumos does not pull them in via `<sys/ioctl.h>` as Linux does) |
| 0002 | `src/libutil/unix/signals.cc` | exclude `__sun` from the `sigorset` branch (illumos `sigorset` takes the kernel `k_sigset_t`, not glibc's 3-arg form) → use the direct-assignment fallback |
| 0003 | `src/libstore/unix/build/local-derivation-goal.cc` | supply `cfmakeraw()` (absent from illumos libc) and push STREAMS `ptem`/`ldterm` onto the build pty slave before `tcgetattr`/`tcsetattr` (else EINVAL aborts every build) |
| 0004 | `src/libstore/unix/pathlocks.cc` | drop `LOCK_NB` when releasing an flock (illumos rejects `flock(fd, LOCK_UN\|LOCK_NB)` EINVAL; the `~FdLock` unlock threw in a destructor and terminated every build) |
| 0005 | `src/libutil/current-process.cc` | resolve `getSelfExe()` via `/proc/self/path/a.out` under `__sun` (the non-Linux `#else` returned nullopt → "not an absolute path: 'nix'") |
| 0006 | `src/nix/unix/daemon.cc` | illumos has neither `SO_PEERCRED` nor `LOCAL_PEERCRED`; learn the client uid with `getpeerucred()` so `trusted-users` can match |
| 0007 | `src/libstore/gc.cc` | find runtime GC roots through `/proc/<pid>/path/*` under `__sun`, and skip ENAMETOOLONG/EINVAL in `readProcLink` (illumos `/proc/<pid>/cwd` readlinks to 0 bytes, so `nix-store --gc` aborted with "read_symlink: File name too long [/proc/0/cwd]") |
| 0008 | `src/libfetchers/solnix.cc` (new), `fetchers.cc` | NOT an illumos fix: the `solnix:` flake input scheme (`solnix:#x`, `solnix:<branch|tag|commit-prefix>#x`, `solnix:<repo>/<ref>#x`), rewritten to a plain git input on git.solnix.io, so locks are ordinary git locks. It resolves tags and abbreviated commit ids, which a registry entry cannot. Proven 12/12 on Linux (2.24.14) and illumos (this build), with negative controls |
| 0009 | `src/libstore/unix/user-lock.cc`, `src/libutil/unix/processes.cc` | build users: `useBuildUsers()` was Linux/macOS-only, so the daemon ran every build as root; enable it under `__sun`. `killUser()`'s `kill(-1)` also kills the caller on illumos (the child died of its own SIGKILL and every build failed), so `__sun` uses `sigsendset(POP_DIFF, P_UID uid, P_PID self)` |
| 0010 | `src/libstore/daemon.cc` | NOT an illumos fix: backport of upstream 4d01f74a (2.34.9 / 2.28.8). AddToStore, AddMultipleToStore and AddToStoreNar refuse the repair flag from untrusted clients, as VerifyStore already did |
| 0011 | `src/libstore/local-store.cc` | NOT an illumos fix: backport of upstream b97f0b86. addToStore unpacks a repair to a temporary path and moves it into place only after the hash check |
| 0012 | `src/libstore/globals.cc`, `src/libstore/filetransfer.cc` | backport of 234/0010 plus upstream 8105307f (2.25.0): `initLibStore()` calls `curl_global_init()` once, before any thread or fork, and the curlFileTransfer constructor no longer runs it under `std::call_once`. A forked builtin:fetchurl child inherited that once lock held by a parent substitution thread and parked forever in pthread_once (a fresh host: 2 of its first 3 unserved fetchurl builds) |
| 0013 | `src/libstore/builtins/fetchurl.cc`, `builtins.hh`, `unix/build/local-derivation-goal.cc`, `src/nix/main.cc` | illumos only: the builder child writes builtin:fetchurl's inputs (settings, derivation, outputs, netrc, CA) to a 0600 file in the build dir and execs `nix __builtin-fetchurl`, so the fetch inherits no lock a parent thread held at fork (nix's interrupt-callback mutex, OpenSSL's provider lock, libnsl's resolver mutex: 3 parked in 300 stress trials with 0012 alone, 0 with 0013) |
| 0014 | `src/libutil/archive.cc`, `src/libutil/serialise.cc` | NOT an illumos fix: backport of upstream e450709c, 626f0b2e and 53860a63 (2.28.7). NAR parse and dump stop at 64 directory levels, tags/names/symlink targets are read with 32/255/4095-byte bounds, empty or NUL symlink targets are refused, and the daemon's coroutines run on a guarded stack (CVE-2026-44028) |
| 0015 | `src/nix/unix/daemon.cc` | NOT an illumos fix: backport of upstream 4e64508b (2.28.7). The daemon stops accepting connections after 64 workers die of a crash signal, so SMF restarts it with a fresh address layout |
| 0016 | `src/libstore/gc.cc` | a store path named only in a running process's environment is a GC root, as on Linux (`/proc/<pid>/environ`): read from `/proc/<pid>/as` at psinfo's `pr_envp`, with the target's pointer size. Without it a collection deleted the packages of a `nix shell` or `nix develop` session under it. A process that cannot be read is skipped; store paths are matched in a bounded window, because one 1.5 MB environment value matched whole overflowed the stack. `scripts/test-gc-runtime-roots.sh` checks it |
| 0017 | `src/libstore/gc.cc` | no `lsof` run for GC roots under `__sun` (the `/proc` walk covers it); every collection printed `error: executing 'lsof'`. Same as `../234/0016` |
| 0018 | `src/libstore/unix/build/local-derivation-goal.cc` | NOT an illumos fix: backport of upstream 716dba66 (2.28.6). The daemon copied a fixed-output result to `$out.tmp`, which the build could create first as a symlink, and so overwrote any file as root. It needs no sandbox, so it worked here. The copy now goes to a private directory in the store (CVE-2026-39860). `scripts/test-nix-escape.sh` checks it and 0019 |
| 0019 | `src/libexpr/eval.cc`, `attr-set.cc`, `eval-inline.hh` | NOT an illumos fix: backport of upstream f54d012f (2.28.8). A list or attribute set whose size in bytes overflows is refused, so `builtins.genList` with a huge length no longer gets a buffer that is too small (CVE-2026-110449) |
| 0020 | `src/libutil/tarfile.cc` | NOT an illumos fix: backport of upstream cf7b3818 (2.28.8). An archive member or hard link target with an absolute name was unpacked at that name, outside the unpack directory (`nix-prefetch-url --unpack`, `nix store prefetch-file --unpack`, builtin:unpack-channel); the leading slash is dropped now (GHSA-gr92-w2r5-qw5p). `scripts/test-nix-escape.sh` checks it |

Patch 0003 is the re-forward-port of the 2.3.16 patch-0002 (the pty code moved
from `build.cc` to `local-derivation-goal.cc`). Patch 0004 is new to the modern
codebase. Patches 0001/0002/0005 are one-guard fixes.

## Non-source build-environment tweaks (not patches)

These live in the build driver / derivation, not here, because they are
configure/make invocation details rather than source edits:

- empty `AC_CONFIG_FILES([])` → instantiate `Makefile.config` explicitly with
  `config.status --file=Makefile.config:Makefile.config.in`.
- openssl-3 `.pc` path prepended to `PKG_CONFIG_PATH` (the `/usr` default is
  openssl-1.0, but Nix wants libcrypto ≥ 1.1.1).
- `ax_boost_base.m4` from `developer/build/autoconf-archive` (missing from the
  GitHub archive tarball).
- vendored toml11 header on the include path; `ERROR_SWITCH_ENUM=` to disarm the
  per-file `-Werror=switch-enum` the vendored toml11 trips (upstream's own
  documented override).
- REPL built against GNU readline (`USE_READLINE` + `EDITLINE_LIBS=-lreadline`);
  illumos libedit lacks the symbols Nix's REPL wants.
- `--disable-gc` (Boehm GC not in OI), `--disable-markdown` (lowdown not in OI),
  `--disable-cpuid` (libcpuid not in OI), `--disable-unit-tests`,
  `--disable-doc-gen`.
