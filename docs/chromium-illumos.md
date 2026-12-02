# Chromium and ungoogled-chromium on illumos (solnix x86_64)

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

1. Pristine Chromium 157.0.8103.78-lite, with ungoogled-chromium's steps (below, "The desktop browser").
2. FreeBSD's www/ungoogled-chromium patch set for the same version (1,677 patches), rewritten by `solaris-arm.py`.  FreeBSD adds the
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
     `file_path_watcher_solaris.cc` watches files with event ports (`PORT_SOURCE_FILE`): it associates every
     existing component of the path, the target, and a watched directory's entries, and after each batch of events
     drops them all and associates again (a file association fires once).  The port's fd is pollable, so the
     watcher runs on the IO loop like the kqueue one.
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
- **UBSan trap hardening** (`-fsanitize=array-bounds,return,unreachable` with traps) stays on, as on Linux;
  FreeBSD's patch turns it off for the BSDs.
- **Run paths.**  Each pkg-config library directory is also a run path (`-Wl,-R`), so binaries find store libraries
  without LD_LIBRARY_PATH.

### Test results that are not port bugs

base_unittests' remaining failures each come from an illumos behaviour the test doesn't expect:

- `TimeTest.Explode_Y10KCompliance`: illumos `gmtime_r()` is one day off for every date before 0001-03-01 (a libc
  bug; the test explodes `Time::Min()`).
- `DirReaderPosixUnittest.Read`, `FileUtilTest.MakeAbsoluteFilePathNoResolveSymbolicLinks`: the tests remove their
  working directory; illumos `rmdir()` refuses the cwd with EINVAL, which POSIX permits.
- `SyncSocketTest.NonBlockingWriteTest`: it fills an AF_UNIX stream socket, reads one 25-byte message on the peer
  and expects the next non-blocking write to succeed at once.  On illumos the writer's data sits in tl's write
  queue as well as in the peer's stream head, and freeing 25 bytes at the reader does not make the writer side
  writable: the write still fails with EAGAIN, as does poll(2), and stays so 10 ms later.  After the reader drains
  the whole stream head (5,125 of the 21,525 bytes queued), the write fails at once and succeeds 10 ms later, when
  tl's service procedure has moved queued data across (measured on kernel 0022 with a small C program).  Kernel
  patch 0022 fixed the missing POLLOUT wakeup; this is the other half of the same STREAMS queueing, and a writer
  that waits for POLLOUT (as Mojo does) is not affected.
- `RustGTestInteropTest.VerifyTestsRegistered`: the crubit test left out (above).

libumem must not be linked: whichever library links it first makes it the process's malloc, and the test
launcher's fork() then deadlocked against fdopen() (2 runs of 3).  Rust's std doesn't need it (it calls only
malloc and posix_memalign), so the std link list leaves it out; libuuid still pulls it in late, behind libc, where
it is inert (malloc binds to libc, checked with LD_DEBUG=bindings).

Death tests write core files; on a host with global core dumps on (`coreadm`), PartitionAlloc's 25 GB reservation
makes each core take over 30 s and the launcher times the test out.  Run the suite with `coreadm -d global`.

## The sandbox

The engine lives in `solaris/new/sandbox/policy/solaris/solaris_sandbox.{h,cc}` and depends on libc alone, so the
same file serves Chromium and the standalone gate.  Its policy table is the only place a process type's policy is
written: the privileges the type keeps, its data-size limit (Linux's `kDataSizeLimit`; an address-space cap would
break V8's and PartitionAlloc's reservations) and its descriptor limit.  The basic set has nine privileges
(`file_link_any file_read file_write net_access proc_exec proc_fork proc_info proc_secflags proc_session`):

| type | keeps |
|---|---|
| renderer, utility, gpu | nothing |
| network | `net_access file_read file_write` |
| audio | `file_read file_write` (PulseAudio's socket, client.conf and cookie) |

The audio service runs out of process and sandboxed on illumos, as FreeBSD's patch has it for the BSDs (Linux
leaves it unsandboxed).  It needs `file_write` because illumos checks read and write access to a Unix socket's
file on `connect()` (sockfs `so_ux_lookup()`), and Chromium opens a new PulseAudio connection for every output
stream; `net_access` is checked only for TCP, UDP, SCTP and SDP sockets, so it stays out.  Measured with the audio
service started under each candidate set: with `file_read` alone libpulse can't connect, the service falls back to
sndio and the stream fails (`AUDIO_RENDERER_ERROR`); with both, audio plays.

A child goes through two steps.  Between fork and exec, `PrepareChildForExec()` starts a new session and makes
aslr and noexecstack inheritable (illumos applies security flags at exec, and refuses to change the effective set
of a running process).  forbidnullmap is left out: the kernel starts a PIE's brk heap at PAGESIZE, inside the
64 KB that flag forbids, so every brk() in Chromium's PIE binaries fails and malloc returns NULL (measured).  A
candidate kernel fix waits for the next world wave; the flag goes back in when it lands.  After its pre-sandbox hook, `EngageSandbox()` lowers the hard and soft
limits, locks the security flags into the lower set and checks `/proc/self/secflags`, then sets the permitted,
inheritable and limit privilege sets to the profile's list and reads all of them back.  Any failure is returned so
the caller can refuse to run.  Files reach a child through the fd broker: the browser opens an allow-listed path
and sends the descriptor over the Unix socket (`BrokerOpen()`, `BrokerServeOne()`).  A per-child task (for
`task.max-lwps`) is left out: `settaskid()` needs `proc_taskid`, which an ordinary user lacks.

The gate, `sandbox-gate/run.sh <c++>`, runs as an ordinary user.  For each type a child launched as above engages
its profile and tries: open, create and list files, dlopen, fork, exec, TCP connect, connect to a named Unix
socket, open the browser's `/proc/<pid>/as`, signal the browser, regain `proc_fork`, and clear aslr.
It also checks the operations that must keep working: a socketpair, reading a brokered fd (and the broker refusing
a path off its list), the V8-style write-then-execute mapping, its own `/proc` stats, and getrandom(2).  The
expected result of each forbidden operation is derived from the table through the privilege that operation needs,
and the renderer, GPU and utility children must be denied every file operation whatever the table says.  With
`--no-drop` (the negative control) every forbidden operation must succeed.  Measured 2026-12-02, 5 runs: 180 of 180
checks right with the table, and with the old table, whose GPU row kept `file_read`, the GPU child's open, list and
dlopen are allowed and the gate fails (3 mismatches).  The gate builds as a PIE with
clang and lld, as Chromium does (a non-PIE build missed the forbidnullmap problem above).  Measured 2026-11-21:
72 of 72 checks right in each mode, 5 runs of each.  With the `setsid()` removed, signalling the browser works from every
type and the types that keep `file_read` can open its `/proc/<pid>/as`, so the session is load-bearing.

In Chromium, `sandbox_solaris.{h,cc}` is the `SandboxLinux` that `sandbox/policy/sandbox.h` picks on illumos.
`InitializeSandbox()` runs the type's pre-sandbox hook and then engages its profile, CHECK-failing if a sandboxed
type has no profile or the profile doesn't fully apply; `GetStatus()` reports `kPrivileges`.  The launcher
(`child_process_launcher_helper_linux.cc`, zygote-less on illumos as on the BSDs) gives every sandboxed child a
`SolarisChildPreExec`, the pre-exec delegate that calls `PrepareChildForExec()`.  The renderer loads no fonts
before the drop, unlike the BSD ports: with no `file_read` it uses the font IPC, as on Linux.  `sandbox_unittests`
adds `SolarisSandboxTest`, which launches a renderer through `base::LaunchProcess()` with the delegate and checks
the drop, the session and an empty limit set; with the drop disabled it fails (measured).  sandbox_unittests passes
in full, 3 runs as nobody.  Building it needed net and mojo fixes on the way (peer credentials through
getpeerucred(3C), UDP without recvmmsg, GRO or SO_REUSEPORT, IPv4 multicast through `MCAST_JOIN_GROUP`).

### The message pump, and real children under the sandbox

illumos's epoll emulation opens `/dev/poll` read-write, and its eventfd and timerfd need the same: each needs
both file_read and file_write (measured: with either one dropped, `epoll_create1()` fails with EACCES, and truss
shows the open).  Every sandboxed child dropped them, so Chromium's MessagePumpEpoll could not start in a renderer,
GPU or utility process (the child died at `message_pump_epoll.cc:143` on its next thread).  An event port
(port_create(3C)) is a kernel object with no file behind it, and `port_create()`, `port_associate()` and
`port_send()` work with an empty privilege set.  So on illumos base/'s IO pump, and its UI pump when glib is off,
is `MessagePumpEventPort` (`solaris/new/base/message_loop/message_pump_event_port.{h,cc}`).  An fd association is
one-shot, so the pump associates the fd again after each dispatch with the union of its controllers' events; it
reads the fd's state again with poll(2) before dispatching, since a port event carries the state at the time it
was queued and callers expect the state at wait time, as epoll gives; ScheduleWork() is a `port_send()`.
base_unittests' pump suites (`MessagePump*`, `*FdWatchController*`, `*IOWatcher*`, `*FileDescriptorWatcher*`,
`*SingleThreadTaskExecutor*`, 198 tests, including MessagePumpEpoll's own tests run against this pump) pass,
3 runs as nobody.  `IOWatcherFdTest.Write` needs a POLLOUT wakeup on an AF_UNIX stream socket whose full send
buffer another thread drains; stock illumos never delivered it (to poll(2), epoll or event ports alike), and
solnix's kernel patch 0022 (tl's low water mark) fixes it: the test passes, 3 runs of 3 on kernel 0022.

The build uses the clang-wrapper whose lld carries `lld-tls-illumos.patch`: with the older wrapper's lld,
headless_shell crashed in its first `thread_local` (a three-variable `__thread` test reads `9 3 0` instead of
`7 9 3`).  Blink needs at least one font for its last-resort fallback; the gate points fontconfig at the store's
Noto Sans.

The headless gate (`headless-gate/run.sh <out> <fonts dir> [--no-sandbox]`, run as nobody) loads a page with an
external and an inline script, a canvas and a styled box.  It screenshots it and checks five pixels, dumps the
DOM and checks the scripts' results (the same values node computes), and reads every live child's privilege sets
with ppriv against the policy table.  Measured 2026-11-22, 3 runs with the sandbox on: all pass, the renderer
holding the empty set in E, I, P and L, the GPU process file_read, the network process file_read, file_write and
net_access, each child the leader of its own session.  headless forces the network service out of its sandbox on
every platform upstream; on illumos it follows `kNetworkServiceSandbox` (on by default, as on the BSDs).  With
`--no-sandbox` the children keep the basic set (the control).  The same tree built with the epoll pump fails the
gate with the sandbox on: its children die at `message_pump_epoll.cc:143` with EACCES.

sandbox_linux_unittests builds the tests of the services illumos uses (ProcUtil, ThreadHelpers, the test
harness): 23 tests pass, 3 runs as nobody.  ThreadHelpers counts threads through `/proc/self/lwp` (2 + one link
per LWP, like Linux's `/proc/self/task`); with the Linux path its tests crash (measured).  sandbox_unittests still
passes in full.

Gaps against Linux, for S7: no syscall filter, no PID or network namespace, no forbidnullmap yet, and
`RLIMIT_DATA`, which on illumos bounds only the brk heap and not anonymous mmap (measured), so unlike Linux it
doesn't bound PartitionAlloc.

### The GPU process keeps no file privilege

The GPU process holds the empty set, as the renderers do.  It initializes GL before it engages the sandbox (the
order Linux uses without `--gpu-sandbox-start-early`), so by its drop Mesa has loaded its drivers, read drirc,
probed the DRM nodes and opened its shader cache's index.  DTrace on every open, stat, access, mkdir, unlink and
rename after each child's first `setppriv()` (chromium on Mesa 26.3.1's llvmpipe, WebGL2 through ANGLE with
`--ignore-gpu-blocklist`, and the media probe's VP9, AV1 and Opus cases) found the GPU process opening one file
after the drop: `/dev/urandom`, which SQLite opens to seed its PRNG on the GPU persistent cache's first write.
SQLite takes `arc4random_buf()` there on illumos now (cxxarm.py, as FreeBSD's port does for OpenBSD), and without
it falls back to time and pid.  Its `/proc/self/lwp/<id>/lwpname` reads need no privilege.  With `file_read`
removed from the live GPU process (the old table's one grant), WebGL still drew and every video case played, and no
call in it failed with EACCES.  So nothing goes through the fd broker: no file is opened after the drop.

Mesa's shader cache doesn't reach the disk either: ANGLE installs EGL_ANDROID_blob_cache, which Mesa offers for
every driver with a disk cache (iris, zink, llvmpipe), and Mesa's cache then reads and writes Chromium's GPUCache
over IPC.  Mesa 26.3.1's other opens on the iris, zink and NVK paths happen at screen or device creation, before
the drop; the ones that can come later all fail closed: NVK's own disk cache under zink (a read miss), NVK's
primary node for `VK_KHR_display` (not enabled by zink, and read-write), Intel's perf counters (sysfs, which
illumos lacks) and the debug dumps behind environment variables.  The build host has no DRM node, so the iris
path is checked at the machine with [the GPU sandbox sheet](chromium-gpu-sandbox-sheet.md).

Linux's GPU broker (`content/common/gpu_pre_sandbox_hook_linux.cc`) allows drirc, the Vulkan ICD files, the DRM
nodes and, on ChromeOS, the driver libraries, because seccomp starts the broker before GL on some of those
platforms (`--gpu-sandbox-start-early`).  Without that flag the illumos order needs none of them.

### The desktop browser

The tree takes ungoogled-chromium's own steps first, in FreeBSD's www/ungoogled-chromium order: `prune_binaries.py`,
its 110 patches, domain substitution, and then that port's own 1,677 patches (ports d4e60339; www/chromium's set
rebased onto the ungoogled tree) through `solaris-arm.py`.  0 rejects.  The prune removes two prebuilt slots the
build still reads: `third_party/llvm-libclang` (V8's metagen loads libclang through its Python bindings; localbase.sh
takes `clang/bindings/python` from the store's llvm-project 23.1.4 source, the release the loaded libclang.so is) and
`third_party/typescript/linux-amd64` (tsgo's `lib.*.d.ts` files, which localbase.sh takes from the TypeScript 7.0.2
source with the tree's own `typescript_native_preview.patch` applied, as FreeBSD's post-patch does; the result equals
the CIPD copy byte for byte).

`args.gn` builds `chrome` for Ozone Wayland only (`ozone_platform_x11 = false`), GTK 3 for dialogs as on Linux, PulseAudio
linked as NixOS links it (`link_pulseaudio`, so pipewire-pulse carries the sound), and ungoogled's flags.gn values for
`enable_mdns`, `enable_service_discovery` and `safe_browsing_mode`.  fontconfig is the store's (setup.sh writes the
unbundle file through pkg-config, as the libdrm one is, since the store's fontconfig has no global include dir).

PartitionAlloc maps its pools PROT_NONE, tens of GB per process.  illumos reserves swap for every private anonymous
mapping, inaccessible or not (a 64 GiB PROT_NONE map took 64 GiB of swap reservation, measured; Linux reserves
nothing), so a few Chromium processes at once used up the reservation and died at `partition_address_space.cc:83`
(the build's `code_cache_generator` steps did, under load).  Inaccessible mappings and decommitted pages take
`MAP_NORESERVE` on illumos, as V8's own page allocator already does: then swap is reserved page by page as pages
are touched (+0 at map, +1 MB for 1 MB touched, measured).

The desktop gate (`desktop-gate/run.sh <chrome> <fonts dir> [--no-sandbox]`, run as nobody) starts a nested COSMIC
session (`session.sh`: cosmic-comp's winit backend on a headless weston), opens the headless gate's page in a kiosk
window, screenshots the output with grim and checks the same five pixels, checks the page's console line for the
scripts' results, and reads every child's privilege sets with ppriv.  Measured 2026-11-24 with the sandbox on: all
pass, three renderers and the utility process holding the empty set, the GPU process `file_read`, the network
service `file_read file_write net_access`, each child the leader of its own session; with `--no-sandbox` the page
still passes and the children keep the basic set.  On the EC2 build host there is no DRM node, so the GPU process
runs on llvmpipe; with the 24.0.9 Mesa of that run it offered only GLES 2, and the GPU process exited at init.  glib's UI pump wakes
itself through a pipe in this tree, and only the browser runs it.

`desktop-gate/neg-grants.sh` removes one granted privilege at a time from the live child and makes it use it.
Measured on the package's chrome (2026-11-25): without `net_access` the network service serves no page load
(socket creation fails with EACCES); without `file_read` pages load but the disk cache can't be opened; without
`file_write` pages load but the cache and the profile's network state can't be written.  The GPU process keeps
no privilege, so it has no case here; the sandbox gate's NEG for it is that the old table fails (below).

`desktop-gate/extensions.sh <chrome> <fonts dir> [<crx>...]` runs extensions, which the page checks never do.  It
loads a probe extension whose service worker calls `chrome.runtime.getPlatformInfo()` and logs the answer, and
installs each CRX given as an External Extension, as home-manager does.  It passes when the browser is still up
after 60 s with no FATAL line, the probe reported an OS, and every CRX's service worker is running.
Chromium stops an idle extension worker after 30 s, so the gate polls DevTools' target list every 5 s and counts a
worker that ran at any point.  `getPlatformInfo()` reports `linux` on illumos, as FreeBSD's port does for both
BSDs: extensions know only runtime.json's published values.  Before that (ungoogled-chromium 2fqg4350) the call
reached NOTREACHED() and aborted the browser: the probe alone did it, and so did Tampermonkey's service worker
alone at startup.  Measured 2026-11-29 with the user's 13 pinned CRXs plus the probe, sandbox on: both browsers
stay up, the probe reads `os=linux arch=x86-64`, and all 11 service workers run; 2fqg4350 aborts with the same set.

### The Nix package

`package.nix` builds both `.#packages.x86_64-solaris.chromium` and `.#packages.x86_64-solaris.ungoogled-chromium`, as
nixpkgs' common.nix does with `ungoogled ? false`: one mkSrcPkg build that makes the tree in the order above and runs
the same `solaris/` scripts, which take their store paths from the environment.  `chromium` skips ungoogled's steps
and takes FreeBSD's www/chromium patch set for the same version (freebsd-ports b4fabcfcf, 1,679 patches, 0 rejects
on the pristine tree, and every anchor of `gnarm.py` and `cxxarm.py` holds there too); ungoogled-chromium adds
`solaris/args-ungoogled.gn`, the flags.gn values the plain build doesn't take.  Neither has Google API keys.
Both keep the profile in `~/.config/chromium`, as nixpkgs' browsers do and where home-manager writes Chromium's
extension files: the ungoogled port's patch that renames it is left out.  Don't run both on one profile at once.  The tools FreeBSD's
port builds in its own steps are derivations: tsgo (TypeScript 7.0.2 with FreeBSD's vendor tarball and the
`typescript_native_preview` patch in its source, since tsgo embeds its lib files), esbuild 0.28.2, and a Go vendor tree
for Dawn's generator; crubit's `cc_bindings_from_rs` is built inside the build, with the rust whose rustc-dev it links.
The install follows nixpkgs' chromium: `libexec/<name>/` holds chrome, chrome_crashpad_handler, ANGLE's
libEGL.so and libGLESv2.so (the GPU process loads them from beside the browser), the .pak files, locales and resources;
`bin/<name>` starts it with `--ozone-platform=wayland` (`<name>` is chromium or ungoogled-chromium).

FFmpeg is built with Chromium's own open-codec configuration (`proprietary_codecs = false`: no H.264 or AAC).  The
tree carries configure results per OS but none for illumos, so `solaris/ffmpeg.py` makes one at build time, as
FreeBSD's port does: Chromium's `build_ffmpeg.py solaris x64 --config-only --branding=Chromium`.  Its codec,
demuxer and parser lists equal the Linux x64 ones; config.h differs only in what the host offers (gethrtime,
arc4random_buf, no getauxval).  Without it, any non-MSE `<video src>` or `<audio src>` fails with
`DEMUXER_ERROR_PROGRESSIVE_DISABLED` (MSE playback, YouTube's, has its own parsers).

Neither build has the on-device model service (`use_on_device_model_service = false`), as ungoogled-chromium's own
patches already set it.  The service runs Gemini Nano and the other on-device models through Google's closed
`optimization_guide_internal` library, which an unbranded build doesn't have, so it could only run its fake backend;
it also has no row in the policy table, and in `chromium` the performance classifier started it three minutes after
launch and it died at `InitializeSandbox()` (sandbox type 6, `kOnDeviceModelExecution`).

Each desktop file's `StartupWMClass` is the browser's own name.  The wrapper sets `CHROME_DESKTOP=<name>.desktop`, and
Chromium makes the Wayland app id from that file's base name, so `chromium` and `ungoogled-chromium` windows carry
different app ids and a dock (COSMIC's picks the first entry whose `StartupWMClass` matches) tells them apart.  nixpkgs
installs both browsers as `bin/chromium` and `chromium-browser.desktop` with `StartupWMClass=chromium-browser`, so
there the two can't be installed side by side.

GN's executable config links with `--disable-new-dtags`, so executables would carry DT_RPATH, and mk-src-pkg rewrites
any run path that is not a store-only DT_RUNPATH with elfedit, which chrome's `.dynstr` has no room for.  On illumos
the link wrapper therefore links with DT_RUNPATH and appends `SOLNIX_RUNPATH`, which the package sets to mk-src-pkg's
run path (every dependency's lib dir, gtk3's too: ui/gtk dlopens it).

## Known shortcuts (each to be replaced)

- **Stack traces**: the in-process symbolizer skips its memory-region cache, as on the BSDs, though
  `ReadProcMaps()` now renders `/proc/self/map` in the Linux format.
- **Hardware info** reports the manufacturer (sysinfo(2)) but no model, as on FreeBSD.  The model is in SMBIOS, but
  libsmbios brings libumem along; read `/dev/smbios` directly if the model is needed.
- **Crubit**: `solaris/crubit.sh` builds `cc_bindings_from_rs` from the bundled crubit on the build host, with
  the rust package's rustc-dev component; the Nix package builds it inside its own build (not a derivation of its own).
- **The S3 build's off switches** (in args.gn and the scripts, each commented): no Vulkan,
  SwiftShader, VR or VA-API, no camera (the fake capture factory), the fake WebUSB service, the stub File System
  Access watcher, no crash handler, and V8's Wasm trap handler left out (V8 already uses explicit bounds checks on
  illumos).
- **libssp**: rustc's illumos target always links `-lssp` and passes `-z ignore`, which lld rejects; Rust links take
  `-Wl,--as-needed` ahead of the libraries so lld drops it, as illumos ld would.
- **Other packages**: `<sys/ccompile.h>` defines a function-like `__sentinel` macro that breaks libc++'s ranges; the
  bundled libc++ pushes and undefines it as it does curses' `refresh`.  The nss package ships no `nss.pc` (`mkpc.sh`
  writes one).
- **Process metrics**: no swap figures, `free` is freemem (the reclaimable ZFS ARC isn't counted), no disk or vmstat
  info, and the fd soft limit only for the calling process.
- **IPv4 multicast interface by index**: illumos's `IP_MULTICAST_IF` takes an address, not an index, and has no
  `ip_mreqn`; choosing the interface fails with ENOTSUP.  Map the index to the interface's address when something
  needs it (mDNS on a multi-homed host).
- **Run paths at link time**: pkg-config configs carry `-Wl,-R` only where GN propagates their ldflags, so the link
  wrapper also adds a run path for every `-L/nix/store/...` directory (and, in the package, `SOLNIX_RUNPATH`).

## Stage status

| stage | what | status |
|---|---|---|
| S0 | libc++/libc++abi 23.1.4 for illumos | done, on main |
| S1 | gn on illumos | done, on main |
| S2a | pin 157.0.8103.78, `solaris-arm.py` | done, on main |
| S2b | GN arm, `gn gen` | `gn gen` passes (35,729 targets) |
| S2 | base/ port | base_unittests, launcher, 3 runs: 8,587-8,588 of 8,593 pass; the 5-6 left are explained above |
| S2b | the privileges(7) sandbox | engine, gate (72/72 both ways), SandboxLinux and launcher done; real renderer, GPU and network children run under it (S3 gate) |
| S3 | headless_shell, the event-port pump, the headless gate | builds; gate passes with the sandbox on (3/3) and fails with the epoll pump |
| S4 | `chrome` on Ozone/Wayland (no X11), the desktop gate | builds; gate passes with the sandbox on as nobody on a nested COSMIC session |
| S5 | ungoogled-chromium's patches | all 110 apply (with FreeBSD's ungoogled port set on top, 0 rejects) |
| S6 | Nix package | builds in the wave12 world; publish gate passes; desktop gate passes with the sandbox on |
| S7 | sandbox parity with Linux | in progress: the GPU process keeps no privilege (as the renderers), checked on llvmpipe; to do: the syscall filter, PID and network isolation, forbidnullmap, a heap cap that bounds mmap |
