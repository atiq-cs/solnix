#!/usr/bin/env python3
"""zed-minidump-illumos.py <vendordir> -- stub the vendored minidump-writer crate's
process-reader for illumos/Solaris so zed's crash reporter compiles (the crash dump itself
is a no-op there).

minidump-writer implements crash-dump writing with a per-OS backend (linux/android, windows,
macos); its lib.rs cfg_if has no arm for any other target, so on illumos the crate is empty.
Two of its always-compiled modules, process_reader.rs and module_reader.rs, re-export the OS
backend's ProcessReader and CopyFromProcessError and build a shared impl on them, so without a
backend they fail with E0425 ("cannot find type ProcessReader / CopyFromProcessError").

A real backend needs ptrace / process-memory inspection that illumos does not expose the same
way, and crash minidump capture is not essential to run the editor.  zed's crashes crate and
minidumper gate their heavy minidump_writer use to the four supported OSes (errors.rs Writer
variant, server.rs handle_crash_request), so on illumos minidump-writer only has to COMPILE; its
process reader is never driven.  So this adds a tiny illumos/solaris backend exporting exactly the
two types the always-compiled modules need: a ProcessReader whose read() returns an "unsupported"
error, and a CopyFromProcessError enum.  Crash dumping becomes a clean no-op.

The else arm and the process_reader re-export use a not-any-known-os catch-all so every unhandled
target (the BSDs beyond freebsd, Solaris, ...) builds, not just illumos.

minidump-writer is a VENDORED crate, so the caller (zed-build.sh) re-stamps its
.cargo-checksum.json after this runs.  Each edit asserts its anchor exactly once.
"""
import os
import sys

VENDOR = sys.argv[1]
CRATE = f"{VENDOR}/minidump-writer"

# Every target minidump-writer has no backend for.
CATCHALL = ('#[cfg(not(any(target_os = "linux", target_os = "android", '
            'target_os = "windows", target_os = "macos")))]')


def edit(path, old, new, count=1):
    """Replace exactly `count` occurrences of `old` with `new` in CRATE/path, or die."""
    p = f"{CRATE}/{path}"
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != count:
        sys.exit(f"FATAL: zed-minidump-illumos anchor in {path} found {n} times "
                 f"(want {count}): {old[:70]!r}")
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print(f"zed-minidump-illumos {path}: {count} edit(s)", file=sys.stderr)


# 1. lib.rs: add a catch-all else arm pulling the stub module.  The cfg_if ends with the macos
# arm's closing brace; append an else branch before the final cfg_if close.
edit("src/lib.rs",
     '    } else if #[cfg(target_os = "macos")] {\n'
     '        mod mac;\n'
     '\n'
     '        pub use mac::*;\n'
     '    }\n'
     '}',
     '    } else if #[cfg(target_os = "macos")] {\n'
     '        mod mac;\n'
     '\n'
     '        pub use mac::*;\n'
     '    } else {\n'
     '        // No crash-dump backend on this OS (illumos/Solaris/other): provide just the\n'
     '        // process-reader types the always-compiled modules need, as a no-op stub.\n'
     '        mod unsupported;\n'
     '\n'
     '        pub use unsupported::*;\n'
     '    }\n'
     '}')

# 2. process_reader.rs: re-export the stub's ProcessReader/CopyFromProcessError on the catch-all,
# alongside the per-OS re-exports.
edit("src/process_reader.rs",
     '#[cfg(target_os = "macos")]\n'
     'pub use crate::mac::process_reader::*;',
     '#[cfg(target_os = "macos")]\n'
     'pub use crate::mac::process_reader::*;\n'
     '\n'
     + CATCHALL + '\n'
     'pub use crate::unsupported::process_reader::*;')

# 3. The stub module itself.  ProcessReader<'a> holds only the lifetime; read() refuses with an
# "unsupported" error (crash dumping is a no-op on a backend-less OS).  CopyFromProcessError derives
# the traits module_reader.rs's ReadError needs from it (thiserror::Error via transparent/from, and
# serde::Serialize).
stub_dir = os.path.join(CRATE, "src", "unsupported")
os.makedirs(stub_dir, exist_ok=True)
with open(os.path.join(stub_dir, "mod.rs"), "w", encoding="utf-8") as fh:
    fh.write(
        "// Backend-less stub for targets minidump-writer does not support (illumos/Solaris and\n"
        "// any other non-linux/windows/macos OS).  Crash minidump capture is a no-op here.\n"
        "pub mod process_reader;\n"
    )
with open(os.path.join(stub_dir, "process_reader.rs"), "w", encoding="utf-8") as fh:
    fh.write(
        "// The process reader for a target with no crash-dump backend.  The always-compiled\n"
        "// process_reader.rs / module_reader.rs build a shared impl on these two types; here the\n"
        "// only operation, read(), refuses, so a crash dump cannot be written but the crate (and\n"
        "// so zed's crashes/minidumper wiring) compiles and links.\n"
        "use std::marker::PhantomData;\n"
        "\n"
        "#[derive(Debug, thiserror::Error, serde::Serialize)]\n"
        "pub enum CopyFromProcessError {\n"
        "    #[error(\"reading process memory is not supported on this platform\")]\n"
        "    Unsupported,\n"
        "}\n"
        "\n"
        "/// A process reader that has no backend on this OS.  It cannot be constructed by the\n"
        "/// always-compiled code (which only ever borrows one), so it carries only the lifetime.\n"
        "pub struct ProcessReader<'a> {\n"
        "    _marker: PhantomData<&'a ()>,\n"
        "}\n"
        "\n"
        "impl ProcessReader<'_> {\n"
        "    /// Always fails: there is no way to read another process's memory on this OS.\n"
        "    pub fn read(&self, _src: usize, _dst: &mut [u8]) -> Result<usize, CopyFromProcessError> {\n"
        "        Err(CopyFromProcessError::Unsupported)\n"
        "    }\n"
        "}\n"
    )
print("zed-minidump-illumos: wrote src/unsupported/{mod,process_reader}.rs", file=sys.stderr)
print("zed-minidump-illumos applied", file=sys.stderr)
