# ungoogled-chromium on illumos (solnix x86_64)

This page describes the port as it stands: where its pieces live, how the source tree gets its illumos arm, the
decisions taken so far and why, and the status of each stage.  The staged plan with effort estimates lives in the
agents' notes (chr1's PLAN.md); this page records what has been built and measured.

## Layout

All of the port lives in `pkgs/illumos/desktop/chromium/`, its own directory so that no other recipe's out moves when
it changes (desktop/gtk and graphics/ are hashed whole by some recipes).

- `default.nix` pins the sources: Chromium 157.0.8103.78 (the `-lite` tarball) and ungoogled-chromium
  157.0.8103.78-1.  The version follows FreeBSD's ports tree, whose patch set we build on, so the set applies cleanly.
- `libcxx.nix` and `patches/libcxx-23-illumos.patch` (stage S0) build libc++ and libc++abi 23.1.4 for illumos.  The
  same patch applies unchanged to Chromium's bundled libc++ (trunk, 24.0).
- `solaris-arm.py` turns FreeBSD's www/chromium patch set into the base of the illumos arm (below).
- `solaris/` holds the hand-written arm: the scripts that set up a tree and the GN arguments.

## How a tree gets its illumos arm

The tree is built in three layers, each reproducible from the pins:

1. Pristine Chromium 157.0.8103.78-lite.
2. FreeBSD's ports patch set for the same version (1,677 patches), rewritten by `solaris-arm.py`.  FreeBSD adds the
   BSDs beside Linux as `BUILDFLAG(IS_BSD)` (C++) and `is_bsd` (GN); nearly every such site is generic POSIX, so the
   script widens each one it *adds* to take Solaris too.  Sites that name one BSD (IS_FREEBSD, `__FreeBSD__`) use that
   kernel's API and stay as they are.  `solaris-arm.py --report` lists the widened sites per patch.
3. The hand arm, `solaris/setup.sh`, which runs, in order:
   - `gnarm.py`: the GN side.  `is_solaris` in BUILDCONFIG.gn (with `is_linux` true, as for the BSDs), the
     `build/toolchain/solaris` clang toolchain, the mojom `is_solaris` feature, the GN sites that test the OS name
     literally, Rust's `x86_64-unknown-illumos` triple and std link libraries, the `_XOPEN_SOURCE=700` and
     `__EXTENSIONS__` defines, and the build-file choices below.
   - `localbase.sh`: FreeBSD's port expects rustc, bindgen and LLVM under /usr/local; this builds a symlink farm of
     store paths and fills in the placeholders FreeBSD's Makefile substitutes.  It also applies the S0 libc++ patch to
     the bundled libc++.
   - `cxxarm.py`: the C++ side, one commented edit per site (perfetto's own OS flags, PartitionAlloc, base/).
   - `mkpc.sh`: a pkg-config shim for a problem in another solnix package (below).
   - `new/`: illumos source files the tree doesn't have, copied in place.  Today these are base/'s process and
     system queries (`process_{handle,iterator,metrics}_solaris.cc`, `sys_info_solaris.cc`), in the slot FreeBSD's
     sysctl and libkvm files take.  They read `/proc/<pid>/psinfo` and `/proc/<pid>/path/a.out`, sysconf(3C), and
     the cpu_info kstat.
     `platform_thread_solaris.cc` sets thread types per LWP with priocntl(2): the user priority in the thread's
     class (TS, IA, FSS or FX), converted from Linux's nice values as the TS class converts them; raising above the
     default needs PRIV_PROC_PRIOCNTL, and realtime audio is SCHED_RR at 8, as on Linux.
     `platform_thread_metrics_solaris.cc` reads a thread's CPU time from `/proc/self/lwp/<id>/lwpstatus`.
   - `test_fonts`: the `-lite` tarball leaves out a GCS dependency base_unittests needs; setup.sh fetches it and
     checks the sha256 pinned in DEPS.

`env.sh`, `gen.sh`, `nb.sh` and `ce.sh` run gn and ninja on the build host with the store tools on PATH and
pkg-config over the substituted desktop packages.  The tree, the scripts' fixed paths (/var/tmp/chr2/src,
/var/tmp/chr3) and the store paths in them are the build host's; the Nix package (stage S6) replaces them.

The `args.gn` next to the scripts is FreeBSD's GN_ARGS with ungoogled's flags.gn, mapped to illumos.

### How C++ follows the Linux paths

FreeBSD does not make `BUILDFLAG(IS_LINUX)` true on FreeBSD.  `build/build_config.h` sets IS_LINUX from `__linux__`
alone, and upstream already maps `__sun` to IS_SOLARIS.  GN's `is_linux` is true for the BSDs and for solaris, so the
Linux build files are used, while in C++ each site follows Linux only where a patch says `|| BUILDFLAG(IS_BSD)`, which
`solaris-arm.py` widens to IS_SOLARIS.  So illumos takes exactly the Linux paths FreeBSD reviewed as generic POSIX.

## Decisions

- **An honest Solaris arm.**  illumos is `is_solaris` / `IS_SOLARIS` throughout, never `IS_BSD`.  Where FreeBSD's
  branch uses a BSD-only API (kqueue, sysctl, `<pthread_np.h>`), illumos gets its own branch.
- **The sandbox** (stage S2b) is built on privileges(7), with a new session per child, the fd broker, secflags, and
  resource controls.  The per-process-type policy is one table in one place, with room for a per-type syscall
  allow-list when illumos gains a syscall filter (stage S7).  There is no setuid chroot helper at first.
- **No futex.**  libc++abi uses its global-mutex guard and PartitionAlloc a pthread mutex, as on FreeBSD.  illumos's
  `pthread_mutex_t` is 24 bytes, so PartitionAlloc's thread-cache TLS slot grows by 16 bytes on Solaris.
- **Clocks.**  illumos has neither CLOCK_BOOTTIME nor CLOCK_MONOTONIC_RAW.  Its CLOCK_MONOTONIC (gethrtime) keeps
  counting across suspend and is not slewed, so it stands in for both.
- **Processes without kqueue.**  `Process::CreationTime()` and waiting for a non-child read `/proc/<pid>/psinfo`
  (`pr_start`, and `pr_nlwp == 0` for a zombie).
- **Thread ids.**  A `PlatformThreadId` on illumos is its `pthread_t`, the LWP id.

## Known shortcuts (each to be replaced)

- **File watching** uses upstream's stub (Watch() fails).  The real watcher uses event ports with
  `PORT_SOURCE_FILE` (FEN).
- **Crubit**: `cc_bindings_from_rs` needs rustc's private crates (the rustc-dev component), which solnix's rust package
  doesn't ship.  Blink and several components need C++ bindings from Rust, so the full browser waits on that.
  base_unittests leaves out the one Rust test that needs it.
- **rustfmt**: the rust package has none; bindgen's output is left unformatted.
- **libssp**: rustc's illumos target always links `-lssp` and passes `-z ignore`, which lld rejects; Rust links take
  `-Wl,--as-needed` ahead of the libraries so lld drops it, as illumos ld would.
- **Other packages**: `<sys/ccompile.h>` defines a function-like `__sentinel` macro that breaks libc++'s ranges; the
  bundled libc++ pushes and undefines it as it does curses' `refresh`.  The nss package ships no `nss.pc` (`mkpc.sh`
  writes one).
- **Process metrics**: no swap figures, `free` is freemem (the reclaimable ZFS ARC isn't counted), no disk or vmstat
  info, and the fd soft limit only for the calling process.
- **ungoogled flags** `enable_mdns`, `enable_service_discovery` and `safe_browsing_mode=0` need ungoogled's own
  patches (stage S5) and are left out until those apply.

## Stage status

| stage | what | status |
|---|---|---|
| S0 | libc++/libc++abi 23.1.4 for illumos | done, on main |
| S1 | gn on illumos | done, on main |
| S2a | pin 157.0.8103.78, `solaris-arm.py` | done, on main |
| S2b | GN arm, `gn gen` | `gn gen` passes (35,729 targets) |
| S2 | base/ port | base_unittests, full launcher run: 8,522 of 8,591 pass (51 fail, 11 time out, 7 crash) |
| S2b | the privileges(7) sandbox | not started |
| S3-S6 | headless shell, Ozone/Wayland UI, ungoogled patches, Nix package | not started |
| S7 | sandbox parity with Linux | after S6 |
