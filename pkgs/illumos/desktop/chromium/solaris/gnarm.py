#!/usr/bin/env python3
"""Hand GN arm for solaris: BUILDCONFIG.gn, the toolchain dir, mojom.gni.  Idempotent; run in the src root."""
import os
import re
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
open("build/toolchain/solaris/BUILD.gn", "w").write(hdr + m.group(0).replace('"freebsd"', '"solaris"'))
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
sub("build/config/compiler/BUILD.gn", '    rustflags += [ "-Crelocation-model=pic" ]\n',
    '    rustflags += [ "-Crelocation-model=pic" ]\n    if (is_solaris) {\n'
    '      rustflags += [ "-Zpre-link-arg=-Wl,--as-needed" ]\n    }\n')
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
# illumos they turn each store -L directory into a run path as well.
sub("build/toolchain/wrapper_utils.py", "    command = whole_archive.wrap_with_whole_archive(command)\n",
    "    command = whole_archive.wrap_with_whole_archive(command)\n\n"
    "    if sys.platform.startswith('sunos'):\n"
    "        command += ['-Wl,-R,' + a[2:] for a in command\n"
    "                    if a.startswith('-L/nix/store/')]\n")
sub("build/toolchain/wrapper_utils.py", "import subprocess\nimport shutil\n", "import subprocess\nimport shutil\nimport sys\n")
