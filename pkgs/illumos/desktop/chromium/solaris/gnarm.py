#!/usr/bin/env python3
"""Hand GN arm for solaris: BUILDCONFIG.gn, the toolchain dir, mojom.gni.  Idempotent; run in the src root."""
import os
import re
# localbase.sh's symlink farm: the build host's by default, the Nix package's in its build dir.
LB = os.environ.get("LB", "/var/tmp/chr3/lb")
def sub(path, old, new, count=1):
    s = open(path).read()
    if new in s:
        return
    assert old in s, (path, old)
    open(path, "w").write(s.replace(old, new, count))
B = "build/config/BUILDCONFIG.gn"
sub(B, '             current_os == "freebsd" ||\n', '             current_os == "freebsd" || current_os == "solaris" ||\n')
sub(B, '  } else if (host_os == "freebsd") {\n    host_toolchain = "//build/toolchain/freebsd:clang_$host_cpu"\n',
       '  } else if (host_os == "freebsd") {\n    host_toolchain = "//build/toolchain/freebsd:clang_$host_cpu"\n'
       '  } else if (host_os == "solaris") {\n    host_toolchain = "//build/toolchain/solaris:clang_$host_cpu"\n')
sub(B, '} else if (target_os == "openbsd" || target_os == "freebsd") {',
       '} else if (target_os == "openbsd" || target_os == "freebsd" ||\n           target_os == "solaris") {')
sub(B, 'is_linux = current_os == "linux" || current_os == "openbsd" ||\n           current_os == "freebsd"\n',
       'is_linux = current_os == "linux" || current_os == "openbsd" ||\n           current_os == "freebsd" || current_os == "solaris"\n')
sub(B, 'is_bsd = current_os == "openbsd" || current_os == "freebsd"\n',
       'is_bsd = current_os == "openbsd" || current_os == "freebsd"\nis_solaris = current_os == "solaris"\n')
os.makedirs("build/toolchain/solaris", exist_ok=True)
t = open("build/toolchain/freebsd/BUILD.gn").read()
# Only the clang x64 toolchain: solnix x86 builds with clang; arm64 joins with the aarch64 port.
m = re.search(r'clang_toolchain\("clang_x64"\) \{.*?\n\}\n', t, re.S)
hdr = t[:t.index('clang_toolchain(')]
TC = hdr + m.group(0).replace('"freebsd"', '"solaris"')
# Written only on a change, so a rerun doesn't make ninja regenerate.
if not os.path.exists("build/toolchain/solaris/BUILD.gn") or open("build/toolchain/solaris/BUILD.gn").read() != TC:
    open("build/toolchain/solaris/BUILD.gn", "w").write(TC)
M = "mojo/public/tools/bindings/mojom.gni"
sub(M, '    if (is_freebsd) {\n', '    if (is_solaris) {\n      enabled_features += [ "is_solaris" ]\n    }\n\n    if (is_freebsd) {\n')
# GN sites that test the OS name literally (not is_bsd): add solaris where the branch is generic.
for p in ("third_party/typescript/tsgo.gni", "third_party/devtools-frontend/src/scripts/build/typescript/typescript_vars.gni"):
    s = open(p).read()
    if '"solaris"' not in s:
        s = s.replace('host_os == "freebsd")', 'host_os == "freebsd" ||\n    host_os == "solaris")', 1)
        open(p, "w").write(s)
W = "ui/webui/webui_features.gni"
s = open(W).read()
if '"solaris"' not in s:
    open(W, "w").write(s.replace('target_os == "openbsd" ||\n        target_os == "freebsd"\n',
                                 'target_os == "openbsd" ||\n        target_os == "freebsd" || target_os == "solaris"\n'))
# Rust's std links these on illumos (rustc --print native-static-libs, rust 1.99.1, measured), less libumem: std
# calls only malloc/posix_memalign, and linking libumem makes it the whole browser's malloc.  With it, a fork()
# from a threaded process deadlocked (one thread in fork's prefork handler waiting on stdio's lock, others in
# fdopen holding it and waiting on a umem cache lock; base_unittests' launcher, 2 of 3 runs).
sub("build/rust/std/BUILD.gn", '    } else if (target_os == "netbsd") {\n',
    '    } else if (target_os == "solaris") {\n      libs = [\n        "socket",\n        "posix4",\n'
    '        "pthread",\n        "resolv",\n        "nsl",\n        "rt",\n'
    '        "sendfile",\n        "lgrp",\n      ]\n'
    '    } else if (target_os == "netbsd") {\n')
# build/modules lists system headers for clang modules (use_clang_modules, off here); illumos headers are not under
# ${sysroot}/usr/include (the gate proto is in the store), so solaris lists none.
sub("build/modules/BUILD.gn", '  } else if (is_linux || is_mac || is_android || is_chromeos) {\n    root_include_dir = "usr/include"\n',
    '  } else if (is_solaris) {\n    root_include_dir = ""\n'
    '  } else if (is_linux || is_mac || is_android || is_chromeos) {\n    root_include_dir = "usr/include"\n')
# FreeBSD probes /usr/include/string.h for mempcpy; solnix has no /usr/include, and illumos libc has no mempcpy.
sub("third_party/nasm/BUILD.gn", '  _string_h_lines =\n        read_file("/usr/include/string.h", "list lines")\n',
    '  _string_h_lines = []\n  if (!is_solaris) {\n    _string_h_lines =\n'
    '        read_file("/usr/include/string.h", "list lines")\n  }\n')
# The BSD sandboxes pull in //ui/gfx/x for X11 pre-sandbox setup; solnix's UI is Wayland-only (COSMIC).
sub("sandbox/policy/BUILD.gn", '      "//skia",\n      "//ui/gfx/x",\n    ]\n  }\n',
    '      "//skia",\n    ]\n    if (ozone_platform_x11) {\n      deps += [ "//ui/gfx/x" ]\n    }\n  }\n')
# Rust names the platform illumos (x86_64-unknown-illumos), not solaris (x86_64-pc-solaris is Oracle's).
sub("build/config/rust.gni", '  rust_abi_target = string_replace(rust_abi_target, "linux-gnu", current_os)\n}\n',
    '  rust_abi_target = string_replace(rust_abi_target, "linux-gnu", current_os)\n}\n'
    'if (is_solaris) {\n  rust_abi_target = string_replace(rust_abi_target, "solaris", "illumos")\n}\n')
# illumos hides the X/Open socket API (msg_control, CMSG_*) unless _XOPEN_SOURCE >= 500 picks the XPG4.2 interfaces;
# __EXTENSIONS__ keeps everything else visible, as glibc's _GNU_SOURCE does.
sub("build/config/compiler/BUILD.gn", '      defines += [ "_GNU_SOURCE" ]\n',
    '      defines += [ "_GNU_SOURCE" ]\n      if (is_solaris) {\n'
    '        defines += [\n          "_XOPEN_SOURCE=700",\n          "__EXTENSIONS__",\n        ]\n      }\n')
# rustc's illumos target always links -lssp and passes -z ignore, which illumos ld reads as as-needed; lld rejects
# that value and keeps libssp.so.0 NEEDED (not on the runtime path, and nothing uses it).  Ahead of the libraries,
# --as-needed gives lld the same meaning.
#
# lld mmaps its output file by default (FileOutputBuffer).  For the one very large link here, chrome (hundreds of MiB
# of text even at symbol_level=0, far more with symbols), lld on illumos ftruncates the output to its final size and
# leaves the mmap'd content unflushed: the file comes out all holes (a multi-GiB all-zero blob, not an ELF), so chrome
# fails to exec.  The smaller outputs (crashpad, libEGL) and a synthetic multi-GiB single-PT_LOAD link are fine; only
# chrome's complex ICF/gc-sections/thin-archive link trips it.  --no-mmap-output-file makes lld write(2) the output
# instead, which lands the bytes on disk.
sub("build/config/compiler/BUILD.gn", '    rustflags += [ "-Crelocation-model=pic" ]\n',
    '    rustflags += [ "-Crelocation-model=pic" ]\n    if (is_solaris) {\n'
    '      rustflags += [ "-Zpre-link-arg=-Wl,--as-needed" ]\n'
    '      ldflags += [ "-Wl,--no-mmap-output-file" ]\n    }\n')
# illumos has no futex(2): libc++abi's static-init guards use its default global mutex, as on FreeBSD.
sub("buildtools/third_party/libc++abi/BUILD.gn", '  if ((is_linux || is_android) && !is_freebsd) {\n    defines += [ "_LIBCXXABI_USE_FUTEX" ]\n',
    '  if ((is_linux || is_android) && !is_freebsd && !is_solaris) {\n    defines += [ "_LIBCXXABI_USE_FUTEX" ]\n')
# pkg-config.py prints empty results unless the host is Linux or a BSD; python's sys.platform is "sunos5" here.
sub("build/config/linux/pkg-config.py", "    if not sys.platform.startswith(tuple(['linux', 'openbsd', 'freebsd'])):\n",
    "    if not sys.platform.startswith(tuple(['linux', 'openbsd', 'freebsd', 'sunos'])):\n")
# illumos has no kqueue; file watching uses event ports (FEN, PORT_SOURCE_FILE) in
# base/files/file_path_watcher_solaris.cc.  Thread types: platform_thread_solaris.cc
# (priocntl), not FreeBSD's stubs; thread CPU time from the LWP's /proc lwpstatus, not Linux's /proc/<tid>/stat.
sub("base/BUILD.gn", '    sources += [\n      "files/file_path_watcher_kqueue.cc",\n      "files/file_path_watcher_kqueue.h",\n'
    '      "files/file_path_watcher_bsd.cc",\n      "threading/platform_thread_bsd.cc",\n    ]\n  }\n',
    '    if (is_solaris) {\n'
    '      sources -= [ "threading/platform_thread_metrics_linux.cc" ]\n'
    '      sources += [\n        "files/file_path_watcher_solaris.cc",\n        "threading/platform_thread_solaris.cc",\n'
    '        "threading/platform_thread_metrics_solaris.cc",\n'
    '      ]\n    } else {\n      sources += [\n        "threading/platform_thread_bsd.cc",\n'
    '        "files/file_path_watcher_kqueue.cc",\n        "files/file_path_watcher_kqueue.h",\n'
    '        "files/file_path_watcher_bsd.cc",\n      ]\n    }\n  }\n')
# Crubit's cc_bindings_from_rs links rustc's private crates (the rustc-dev component), which solnix's rust package
# doesn't ship yet, so no target that generates C++ bindings from Rust can build.  base_unittests reaches them only
# through //build/rust/tests' C++-from-Rust test; leave that out on solaris until the crubit tools exist.
sub("build/rust/tests/BUILD.gn", "    if (enable_cpp_api_from_rust) {\n      deps += [ \"//build/rust/tests/test_cpp_api_from_rust\" ]\n",
    "    if (enable_cpp_api_from_rust && !is_solaris) {\n      deps += [ \"//build/rust/tests/test_cpp_api_from_rust\" ]\n")
# SQLite builds with SQLITE_USE_ALLOCA and expects alloca() from <stdlib.h>; on illumos it is in <alloca.h> only.
sub("third_party/sqlite/BUILD.gn", "  defines = sqlite_common_configuration_flags\n",
    "  defines = sqlite_common_configuration_flags\n  if (is_solaris) {\n"
    "    cflags = [\n      \"-include\",\n      \"alloca.h\",\n    ]\n  }\n")
# bindgen loads libclang directly, so it misses what solnix's clang wrapper adds: --sysroot=<the gate proto>.
sub("build/rust/rust_bindgen_generator.gni", '    if (!is_win) {\n      args += [ "-fvisibility=default" ]\n    }\n',
    '    if (!is_win) {\n      args += [ "-fvisibility=default" ]\n    }\n    if (is_solaris) {\n'
    '      args += [ "--sysroot=" + solaris_gate_proto ]\n    }\n')
sub("build/config/sysroot.gni", "declare_args() {\n",
    "declare_args() {\n  # The illumos gate proto area the solnix clang wrapper uses as its sysroot (bindgen needs it too).\n"
    "  solaris_gate_proto = \"\"\n")
sub("build/rust/rust_bindgen_generator.gni", 'import("//build/config/rust.gni")\n',
    'import("//build/config/rust.gni")\nimport("//build/config/sysroot.gni")\n')
# Hardware performance counters through libpfm4 use Linux's perf_event; illumos has cpc(3CPC) instead.
sub("third_party/google_benchmark/BUILD.gn", "  if (is_linux) {\n    # Include hardware performance counter support.\n",
    "  if (is_linux && !is_solaris) {\n    # Include hardware performance counter support.\n")
# illumos's process and system queries (process_*_solaris.cc, sys_info_solaris.cc: /proc psinfo, sysconf, kstat),
# in the slot FreeBSD's and OpenBSD's take.
sub("base/BUILD.gn", '  } else if (is_freebsd) {\n    sources += [\n      "process/process_handle_freebsd.cc",\n',
    '  } else if (is_solaris) {\n    sources += [\n      "process/process_handle_solaris.cc",\n'
    '      "process/process_iterator_solaris.cc",\n      "process/process_metrics_solaris.cc",\n'
    '      "system/sys_info_solaris.cc",\n    ]\n    libs += [ "kstat" ]\n'
    '  } else if (is_freebsd) {\n    sources += [\n      "process/process_handle_freebsd.cc",\n')
# Store libraries have no default search path: every pkg-config -L directory also becomes a run path, so a
# binary finds its glib, gtk, ... where it was linked against them (the Nix way; on Linux the system ld.so
# path covers /usr/lib).
sub("build/config/linux/pkg_config.gni", "      libs = pkgresult[2]\n      lib_dirs = pkgresult[3]\n",
    "      libs = pkgresult[2]\n      lib_dirs = pkgresult[3]\n      if (is_solaris) {\n        ldflags = []\n"
    "        foreach(_dir, lib_dirs) {\n          ldflags += [ \"-Wl,-R,$_dir\" ]\n        }\n      }\n")
# UBSan trap hardening (-fsanitize=array-bounds, return, unreachable with -fsanitize-trap): FreeBSD's patch
# turns it off for the BSDs; solnix's clang 23 takes the flags and traps on illumos (measured), so illumos
# keeps the hardening Linux builds have.
C = "build/config/compiler/BUILD.gn"
sub(C, '  condition = !(is_asan && target_cpu == "x86") && !(is_bsd || is_solaris)\n',
    '  condition = !(is_asan && target_cpu == "x86") && !is_bsd\n')
sub(C, '  sanitizer = "return"\n  condition = !(is_bsd || is_solaris)\n', '  sanitizer = "return"\n  condition = !is_bsd\n')
sub(C, "  condition = is_debug || !(is_mac || is_fuchsia || is_bsd || is_solaris)\n",
    "  condition = is_debug || !(is_mac || is_fuchsia || is_bsd)\n")
# The illumos sandbox (sandbox/policy/solaris/, privileges(7)), in the slot FreeBSD's and OpenBSD's take.
sub("sandbox/policy/BUILD.gn", '  if (is_freebsd) {\n    sources += [\n      "freebsd/sandbox_freebsd.cc",\n',
    '  if (is_solaris) {\n    sources += [\n      "solaris/sandbox_solaris.cc",\n      "solaris/sandbox_solaris.h",\n'
    '      "solaris/solaris_sandbox.cc",\n      "solaris/solaris_sandbox.h",\n    ]\n'
    '    deps += [\n      "//media:media_buildflags",\n      "//media/gpu:buildflags",\n'
    '      "//sandbox:sandbox_buildflags",\n    ]\n  }\n'
    '  if (is_freebsd) {\n    sources += [\n      "freebsd/sandbox_freebsd.cc",\n')
sub("sandbox/policy/BUILD.gn", '  if (is_linux || is_chromeos) {\n    sources += [ "linux/bpf_speech_recognition_policy_linux_unittest.cc" ]\n',
    '  if (is_solaris) {\n    sources += [ "solaris/sandbox_solaris_unittest.cc" ]\n  }\n\n'
    '  if ((is_linux || is_chromeos) && !is_solaris) {\n    sources += [ "linux/bpf_speech_recognition_policy_linux_unittest.cc" ]\n')
# The BSD ports' sandbox files load fonts with ui/gfx (so deps on skia, gfx and through them dawn and net); the
# illumos one doesn't, since its renderer gets fonts over the font IPC as on Linux.
sub("sandbox/policy/BUILD.gn", '  if (is_bsd || is_solaris) {\n    deps += [\n      "//sandbox:sandbox_buildflags",\n      "//skia",\n',
    '  if (is_bsd) {\n    deps += [\n      "//sandbox:sandbox_buildflags",\n      "//skia",\n')
# sandbox_type.cc names kVideoCapture under IS_BSD || IS_SOLARIS (the widened FreeBSD patch); the mojom enum needs the
# value on illumos too.  It maps to the utility profile.
sub("sandbox/policy/mojom/sandbox.mojom", "  [EnableIf=is_freebsd]\n  kVideoCapture,\n",
    "  [EnableIf=is_freebsd]\n  kVideoCapture,\n\n  [EnableIf=is_solaris]\n  kVideoCapture,\n")
# The pkg-config run paths above stop where a config stops: GN carries lib_dirs to the final link through static
# deps but not ldflags, so a library from a plain (not all_dependent) config, nss for one, is found at link time
# and missing at run time (root_store_tool: libnspr4.so not found).  The link wrappers run every C++ link, so on
# illumos they turn each store -L directory into a run path as well.  They also link with DT_RUNPATH (GN's executable
# config asks for DT_RPATH; illumos's ld.so.1 reads both alike), and add SOLNIX_RUNPATH when the Nix package sets it
# (mk-src-pkg's rp_for: every dep's lib dir, gtk3's too, which ui/gtk dlopens): mk-src-pkg leaves a store-only RUNPATH
# as linked, where it would have to rewrite an RPATH with elfedit, and chrome's .dynstr has no room for that.
sub("build/toolchain/wrapper_utils.py", "    command = whole_archive.wrap_with_whole_archive(command)\n",
    "    command = whole_archive.wrap_with_whole_archive(command)\n\n"
    "    if sys.platform.startswith('sunos'):\n"
    "        command += ['-Wl,-R,' + a[2:] for a in command\n"
    "                    if a.startswith('-L/nix/store/')]\n"
    "        command += ['-Wl,--enable-new-dtags']\n"
    "        if os.environ.get('SOLNIX_RUNPATH'):\n"
    "            command += ['-Wl,-R,' + os.environ['SOLNIX_RUNPATH']]\n")
sub("build/toolchain/wrapper_utils.py", "import subprocess\nimport shutil\n", "import subprocess\nimport shutil\nimport sys\n")

# The in-tree Rust build (build/rust) has the same two-libc hazard as the C++ link above.  gn
# builds the ICU4X proc-macro crates (zerofrom_derive, yoke_derive, zerovec_derive, ...) as
# shared objects through rustc_wrapper.py with -Clinker=c++; without the store libc on their
# RUNPATH their unversioned NEEDED libc.so.1 binds the host /lib/64/libc.so.1.  rustc links the
# store libc, so when it dlopens such a proc-macro .so to run a derive the process holds two
# libcs and dies in __cxa_finalize at exit (SIGSEGV), the same failure the C++ wrapper avoids.
# Append SOLNIX_RUNPATH as a -Clink-arg run path for every rust target, right where the wrapper
# already turns ldflags into -Clink-arg's, reading the env as wrapper_utils.py does.
sub("build/rust/gni_impl/rustc_wrapper.py",
    '    rustc_args.extend(["-Clink-arg=%s" % arg for arg in ldflags])\n',
    '    rustc_args.extend(["-Clink-arg=%s" % arg for arg in ldflags])\n'
    "    if sys.platform.startswith('sunos') and os.environ.get('SOLNIX_RUNPATH'):\n"
    "        rustc_args.append('-Clink-arg=-Wl,-R,' + os.environ['SOLNIX_RUNPATH'])\n")

# node: GN actions run third_party/node/node.py, which picks a prebuilt by platform.system(); illumos reports SunOS.
# localbase.sh links the store nodejs there, as FreeBSD's port links its node under freebsd/node-freebsd.
sub("third_party/node/node.py", "    'FreeBSD': ('freebsd', 'node-freebsd', 'bin', 'node'),\n",
    "    'FreeBSD': ('freebsd', 'node-freebsd', 'bin', 'node'),\n    'SunOS': ('solaris', 'node-solaris', 'bin', 'node'),\n")

# V8: upstream's platform-solaris.cc (its timezone cache reads the timezone global: illumos's struct tm has no
# tm_gmtoff, which platform-posix-time.cc needs).  The Solaris arm upstream dropped from BUILD.gn, restored.
sub("v8/BUILD.gn", '    if (current_os != "aix" && current_os != "zos") {\n'
    '      sources += [\n        "src/base/platform/platform-posix-time.cc",\n',
    '    if (current_os != "aix" && current_os != "zos" && !is_solaris) {\n'
    '      sources += [\n        "src/base/platform/platform-posix-time.cc",\n')
sub("v8/BUILD.gn", '  } else if (is_freebsd) {\n    sources += [\n      "src/base/debug/stack_trace_posix.cc",\n'
    '      "src/base/platform/platform-freebsd.cc",\n    ]\n    libs = [ "execinfo" ]\n',
    '  } else if (is_freebsd) {\n    sources += [\n      "src/base/debug/stack_trace_posix.cc",\n'
    '      "src/base/platform/platform-freebsd.cc",\n    ]\n    libs = [ "execinfo" ]\n'
    '  } else if (is_solaris) {\n    sources += [\n      "src/base/debug/stack_trace_posix.cc",\n'
    '      "src/base/platform/platform-solaris.cc",\n    ]\n')

# expat: the Linux arm links the system libexpat with no include path (fontconfig's copy); solnix's expat lives in
# the store, so build the bundled one, as other non-Linux platforms do.
sub("third_party/expat/BUILD.gn", "if (((is_linux && !is_castos) || is_chromeos) && !use_fuzzing_engine) {\n",
    "if (((is_linux && !is_castos && !is_solaris) || is_chromeos) && !use_fuzzing_engine) {\n")

# TypeScript: typescript.py picks tsc by platform.system(); the illumos tsgo build sits in the linux-amd64 slot, as
# FreeBSD's and OpenBSD's do.
sub("third_party/typescript/typescript.py", "    'FreeBSD': ('linux-amd64', 'src', 'lib', 'tsc'),\n",
    "    'FreeBSD': ('linux-amd64', 'src', 'lib', 'tsc'),\n    'SunOS': ('linux-amd64', 'src', 'lib', 'tsc'),\n")

# Field trials: the config generator is passed --platform=$current_os.
sub("tools/variations/fieldtrial_to_struct.py", "  'freebsd',\n]\n", "  'freebsd',\n  'solaris',\n]\n")

# ui/events/keycodes:xkb includes <xkbcommon/...> but takes no xkbcommon config (Linux finds it in the sysroot);
# solnix's libxkbcommon lives in the store, so add the pkg-config one from ui/events/ozone/layout.
sub("ui/events/keycodes/BUILD.gn",
    "    \"xkb_keysym.h\",\n  ]\n\n  public_deps = [\n    \"//ui/base:buildflags\",\n",
    "    \"xkb_keysym.h\",\n  ]\n\n  if (is_solaris && use_xkbcommon) {\n"
    "    public_configs = [ \"//ui/events/ozone/layout:xkbcommon\" ]\n  }\n\n"
    "  public_deps = [\n    \"//ui/base:buildflags\",\n")

# Memory dumps: os_metrics_solaris.cc (solaris/new/, psinfo) in place of the BSD file's sysctl(KERN_PROC).
MI = "services/resource_coordinator/public/cpp/memory_instrumentation/BUILD.gn"
sub(MI, "  if (is_bsd || is_solaris) {\n    sources += [ \"os_metrics_bsd.cc\" ]\n  }\n",
    "  if (is_bsd) {\n    sources += [ \"os_metrics_bsd.cc\" ]\n  }\n\n"
    "  if (is_solaris) {\n    sources += [ \"os_metrics_solaris.cc\" ]\n  }\n")

# sandbox_linux_unittests on solaris: the tests of the services solaris builds (proc_util, thread_helpers,
# libc_interceptor's users) and of the test harness.  scoped_process, syscall_wrappers and yama are out of
# sandbox_services on solaris (as on the BSDs), so their tests go too; ResourceLimits.NoFork needs RLIMIT_NPROC,
# which illumos doesn't have (process counts are rctls: project.max-lwps, zone.max-processes).
SL = "sandbox/linux/BUILD.gn"
sub(SL, "  if (use_base_test_suite) {\n    deps += [ \"//base/test:test_support\" ]\n"
        "    defines = [ \"SANDBOX_USES_BASE_TEST_SUITE\" ]\n  }\n\n  if (compile_suid_client) {\n",
    "  if (use_base_test_suite) {\n    deps += [ \"//base/test:test_support\" ]\n"
    "    defines = [ \"SANDBOX_USES_BASE_TEST_SUITE\" ]\n  }\n\n"
    "  if (is_solaris) {\n    sources -= [\n      \"services/resource_limits_unittest.cc\",\n"
    "      \"services/scoped_process_unittest.cc\",\n      \"services/syscall_wrappers_unittest.cc\",\n"
    "      \"services/yama_unittest.cc\",\n    ]\n  }\n\n  if (compile_suid_client) {\n")

# ui/gtk includes ui/gfx/linux/fontconfig_util.h, whose <fontconfig/fontconfig.h> the bundled fontconfig's include dir
# served to every target; with the store's (setup.sh unbundles it) the path comes from fontconfig's pkg-config, which
# reaches only targets that depend on it, as ui/gfx does privately.  ui/gtk takes the dep too.
sub("ui/gtk/BUILD.gn", '    "//ui/gfx",\n    "//ui/gfx:native_ui_types",\n',
    '    "//third_party/fontconfig",\n    "//ui/gfx",\n    "//ui/gfx:native_ui_types",\n')

# <linux/input.h> and <linux/input-event-codes.h> (evdev key and button codes, read by the Wayland and keycode
# code): FreeBSD's port finds evdev-proto under /usr/local/include; solnix's copy is the touchpad stack's
# (src/ports/touchpad/evdev), which localbase.sh links under $LB/include/linux.  Only the two users take the path.
sub("build/config/linux/BUILD.gn", "config(\"libresolv\") {",
    "if (is_solaris) {\n  config(\"evdev_headers\") {\n    cflags = [\n      \"-isystem\",\n"
    "      \"" + LB + "/include\",\n    ]\n  }\n}\n\nconfig(\"libresolv\") {")
sub("ui/events/BUILD.gn", "    \"keycodes/dom/keycode_converter.cc\",\n  ]\n\n  deps = [ \"//base\" ]\n",
    "    \"keycodes/dom/keycode_converter.cc\",\n  ]\n\n  deps = [ \"//base\" ]\n"
    "  if (is_solaris) {\n    configs += [ \"//build/config/linux:evdev_headers\" ]\n  }\n")
sub("ui/ozone/platform/wayland/BUILD.gn", "  defines = [ \"OZONE_IMPLEMENTATION\" ]\n",
    "  defines = [ \"OZONE_IMPLEMENTATION\" ]\n  if (is_solaris) {\n"
    "    configs += [ \"//build/config/linux:evdev_headers\" ]\n  }\n")

# viz's mojom thread id: illumos's PlatformThreadId is pthread_t, 32 bits (an LWP id), unlike the BSDs' 64.
sub("services/viz/public/mojom/BUILD.gn", "  if (is_fuchsia || is_apple || is_bsd || is_solaris) {\n",
    "  if (is_fuchsia || is_apple || is_bsd) {\n")

# Policy templates: generate_policy_source.py's platform lists take solaris where they take the BSDs.
GP = "components/policy/tools/generate_policy_source.py"
sub(GP, "  'chrome.linux': ['linux', 'openbsd', 'freebsd'],\n",
    "  'chrome.linux': ['linux', 'openbsd', 'freebsd', 'solaris'],\n")
sub(GP, "  'chrome.*': ['win', 'mac', 'linux', 'openbsd', 'freebsd'],\n",
    "  'chrome.*': ['win', 'mac', 'linux', 'openbsd', 'freebsd', 'solaris'],\n")

# WebUSB: no libusb backend for illumos's ugen; take FreeBSD's empty UsbServiceFake.
sub("services/device/usb/BUILD.gn", "  if (is_freebsd) {\n    sources += [\n      \"usb_service_fake.cc\",\n",
    "  if (is_freebsd || is_solaris) {\n    sources += [\n      \"usb_service_fake.cc\",\n")
sub("media/capture/BUILD.gn", "  if (is_linux || is_chromeos) {\n    deps += [ \"video/linux\" ]\n  }\n",
    "  if ((is_linux && !is_solaris) || is_chromeos) {\n    deps += [ \"video/linux\" ]\n  }\n")

# Dawn's Ozone shared-image representation imports dma-bufs into Vulkan (<vulkan/vulkan.h>, libsync's sync_file
# ioctls), none of which illumos has: leave it out, and OzoneImageBacking::ProduceDawn() returns no representation
# (cxxarm.py), as it does without Dawn.
sub("gpu/command_buffer/service/BUILD.gn",
    "    if (use_ozone) {\n      sources += [\n        \"shared_image/dawn_ozone_image_representation.cc\",\n",
    "    if (use_ozone && !is_solaris) {\n      sources += [\n        \"shared_image/dawn_ozone_image_representation.cc\",\n")

# v8's metagen parses with libclang too, so like bindgen it needs the wrapper's --sysroot (else libc++ finds no
# illumos headers: "don't know how to get the definition of mbstate_t").
sub("v8/BUILD.gn", "    if (is_win) {\n      # The SDK/UCRT include dirs never show up in `gn desc`",
    "    if (is_solaris) {\n      args += [ \"--extra-flag=--sysroot=\" + solaris_gate_proto ]\n    }\n\n"
    "    if (is_win) {\n      # The SDK/UCRT include dirs never show up in `gn desc`")
sub("v8/BUILD.gn", "import(\"//build/config/sanitizers/sanitizers.gni\")\n",
    "import(\"//build/config/sanitizers/sanitizers.gni\")\nimport(\"//build/config/sysroot.gni\")\n")

# Blink's bindings generator formats its output with buildtools/linux64's clang-format and gn (localbase.sh links
# the store's there); sys.platform is sunos5 on illumos.
sub("third_party/blink/renderer/bindings/scripts/bind_gen/style_format.py",
    'if sys.platform.startswith(("linux","openbsd","freebsd")):',
    'if sys.platform.startswith(("linux","openbsd","freebsd","sunos")):')

# ThreadTypeChange carries a PlatformThreadId; FreeBSD's port widened it to uint64 for the BSDs' 64-bit ids, and
# illumos's are 32-bit (pthread_t), so the field's width follows the platform.
sub("content/common/thread_type_switcher.mojom", "  uint64 platform_thread_id;\n",
    "  [EnableIfNot=thread_id_is_32_bit] uint64 platform_thread_id;\n"
    "  [EnableIf=thread_id_is_32_bit] uint32 platform_thread_id;\n")
sub("content/common/BUILD.gn", "  if (is_posix && !is_android) {\n    enabled_features += [ \"is_non_android_posix\" ]\n  }\n",
    "  if (is_posix && !is_android) {\n    enabled_features += [ \"is_non_android_posix\" ]\n  }\n"
    "  if (is_solaris) {\n    enabled_features += [ \"thread_id_is_32_bit\" ]\n  }\n")

# File System Access change observers: the BSD watcher is kqueue (no <sys/event.h> on illumos).  shortcut: the
# stub (no change events) until it gets an event-port backend like base's file_path_watcher_solaris.cc.
CB = "content/browser/BUILD.gn"
sub(CB, "  if (is_bsd || is_solaris) {\n    sources += [\n      \"file_system_access/file_path_watcher/file_path_watcher_bsd.cc\",\n",
    "  if (is_bsd) {\n    sources += [\n      \"file_system_access/file_path_watcher/file_path_watcher_bsd.cc\",\n")
sub(CB, "  if (is_linux || is_chromeos) {\n    sources -=\n        [ \"file_system_access/file_path_watcher/file_path_watcher_stub.cc\" ]\n",
    "  if ((is_linux && !is_solaris) || is_chromeos) {\n    sources -=\n"
    "        [ \"file_system_access/file_path_watcher/file_path_watcher_stub.cc\" ]\n  }\n\n"
    "  if (is_linux || is_chromeos) {\n")

# V8's WebAssembly trap handler (guard-page bounds checks via SIGSEGV): trap-handler.h doesn't enable it on illumos
# (V8_TRAP_HANDLER_SUPPORTED stays false, so Wasm uses explicit bounds checks), but GN's is_linux still pulls in
# the POSIX handler sources, which #error off Linux, macOS and the BSDs.  shortcut: leave them out; porting the
# handler (ucontext REG_RIP, SIGSEGV) is a speed item for later.
V8B = "v8/BUILD.gn"
sub(V8B, "      if (is_linux || is_chromeos || is_mac || is_ios ||\n          target_os == \"freebsd\") {\n"
         "        sources += [ \"src/trap-handler/handler-inside-posix.h\" ]\n",
    "      if ((is_linux && !is_solaris) || is_chromeos || is_mac || is_ios ||\n          target_os == \"freebsd\") {\n"
    "        sources += [ \"src/trap-handler/handler-inside-posix.h\" ]\n")
sub(V8B, "      if (is_linux || is_chromeos || is_mac || is_ios ||\n          target_os == \"freebsd\") {\n"
         "        sources += [\n          \"src/trap-handler/handler-inside-posix.cc\",\n",
    "      if ((is_linux && !is_solaris) || is_chromeos || is_mac || is_ios ||\n          target_os == \"freebsd\") {\n"
    "        sources += [\n          \"src/trap-handler/handler-inside-posix.cc\",\n")

# The message pump: MessagePumpEventPort (solaris/new/base/message_loop/), not MessagePumpEpoll.  illumos's epoll
# and eventfd open /dev/poll and need file_read and file_write, which every sandboxed child drops (measured: the
# renderer, GPU and utility processes died at message_pump_epoll.cc:143); event ports need no privilege.
BG = "base/BUILD.gn"
sub(BG, "use_epoll = is_linux || is_chromeos || is_android\n",
    "use_epoll = (is_linux && !is_solaris) || is_chromeos || is_android\n")
sub(BG, "  if (use_epoll) {\n    sources += [\n      \"message_loop/message_pump_epoll.cc\",\n"
        "      \"message_loop/message_pump_epoll.h\",\n    ]\n  }\n",
    "  if (use_epoll) {\n    sources += [\n      \"message_loop/message_pump_epoll.cc\",\n"
    "      \"message_loop/message_pump_epoll.h\",\n    ]\n  }\n\n"
    "  if (is_solaris) {\n    sources += [\n      \"message_loop/message_pump_event_port.cc\",\n"
    "      \"message_loop/message_pump_event_port.h\",\n    ]\n  }\n")
sub(BG, "  if (use_epoll) {\n    sources += [ \"message_loop/message_pump_epoll_unittest.cc\" ]\n  }\n",
    "  if (use_epoll) {\n    sources += [ \"message_loop/message_pump_epoll_unittest.cc\" ]\n  }\n\n"
    "  if (is_solaris) {\n    sources += [ \"message_loop/message_pump_event_port_unittest.cc\" ]\n  }\n")

# FFmpeg: the illumos configuration ffmpeg.py writes (config/Chromium/solaris/x64), linked as on Linux but without
# libz, which no store library on the link path provides and the configuration doesn't use (CONFIG_ZLIB 0).
FF = "third_party/ffmpeg/BUILD.gn"
sub(FF, '      libs += [\n        "m",\n        "z",\n      ]\n',
    '      libs += [ "m" ]\n      if (!is_solaris) {\n        libs += [ "z" ]\n      }\n')

# The HID service: FreeBSD's BUILD.gn patch adds is_openbsd (fido) and is_freebsd source blocks but no illumos one,
# so nothing compiled a HID service for solaris and HidService::Create() returned nullptr (cxxarm.py routes the
# Create() ladder to HidServiceSolaris; this block compiles that stub, from solaris/new/services/device/hid/).
HIDB = "services/device/hid/BUILD.gn"
sub(HIDB, "  if (is_freebsd) {\n    sources += [\n      \"hid_connection_freebsd.cc\",\n"
          "      \"hid_connection_freebsd.h\",\n      \"hid_service_freebsd.cc\",\n"
          "      \"hid_service_freebsd.h\",\n    ]\n  }\n",
    "  if (is_freebsd) {\n    sources += [\n      \"hid_connection_freebsd.cc\",\n"
    "      \"hid_connection_freebsd.h\",\n      \"hid_service_freebsd.cc\",\n"
    "      \"hid_service_freebsd.h\",\n    ]\n  }\n\n"
    "  if (is_solaris) {\n    sources += [\n      \"hid_service_solaris.cc\",\n"
    "      \"hid_service_solaris.h\",\n    ]\n  }\n")
