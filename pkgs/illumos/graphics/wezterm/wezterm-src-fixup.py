#!/usr/bin/env python3
# wezterm-src-fixup.py <srctree>: the solnix illumos source edits for WezTerm.  Run with the
# source tree as cwd, after the vendor dir is in place at ./vendor.
#
# Two edits:
#
# 1. The Wayland-only X11 fallback.  solnix is X11-free (input.nix built libxkbcommon without
#    its -x11 variant, and the gate ships no xcb/Xlib headers), but WezTerm's `window` crate
#    compiles its X11 backend unconditionally on every unix-not-macos target (x11/xcb/
#    xkbcommon-x11/xcb-imdkit are non-optional; only `wayland` is a cargo feature).  We build
#    --features wayland and satisfy the X11 symbols with link-only stubs (wezterm-x11-stubs.sh),
#    but a daily-driver terminal must never ENTER the stubbed X11 path at runtime.
#    window/src/os/x_and_wayland.rs Connection::create_new() tries Wayland first and, on any
#    Wayland-init error, falls through to Connection::X11(XConnection::create_new()?).  That
#    fallback is the single runtime entry into the X11 backend (and the only place the
#    xcb-imdkit client is built).  This replaces it with a clean bail, so a Wayland failure
#    reports the missing display and exits instead of crashing in a stub.
#
# 2. lua-src (the bundled-Lua builder mlua-sys uses) panics "don't know how to build Lua for
#    x86_64-unknown-illumos": its target match has no illumos arm and no catch-all before the
#    panic.  illumos is POSIX, so add an arm defining LUA_USE_POSIX (the conservative choice,
#    no readline, which an embedded Lua does not need).  The edit is in the vendored crate, so
#    its .cargo-checksum.json is re-stamped for cargo's offline verification.
#
# Every anchor must match exactly once (FATAL otherwise), so an upstream change that moves it
# fails here rather than silently leaving the hazard in place.
import hashlib
import json
import os
import sys

SRC = sys.argv[1]


def edit(rel, old, new, want=1):
    """Replace `old` with `new` in SRC/rel; require exactly `want` occurrences."""
    p = os.path.join(SRC, rel)
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != want:
        sys.exit("FATAL: wezterm-src-fixup: %s has %d of anchor, want %d (upstream changed?)"
                 % (rel, n, want))
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("wezterm-src-fixup %s: %d edit(s)" % (rel, want), file=sys.stderr)


def restamp(crate_rel, file_rel):
    """Re-stamp one file's sha256 in a vendored crate's .cargo-checksum.json after editing it."""
    crate = os.path.join(SRC, crate_rel)
    ck = os.path.join(crate, ".cargo-checksum.json")
    sums = json.load(open(ck, encoding="utf-8"))
    with open(os.path.join(crate, file_rel), "rb") as fh:
        sums["files"][file_rel] = hashlib.sha256(fh.read()).hexdigest()
    json.dump(sums, open(ck, "w", encoding="utf-8"))


# 1. The X11 fallback -> a clean Wayland-only error.  The surrounding
#    `#[cfg(feature = "wayland")]` guard means this file is always built with the wayland
#    feature on (solnix's only build), so the bail is the non-Wayland outcome and
#    XConnection::create_new() is never called.
edit(
    "window/src/os/x_and_wayland.rs",
    "        Ok(Connection::X11(XConnection::create_new()?))\n    }",
    "        // solnix is Wayland-only and X11-free; the X11 backend is link-only stub\n"
    "        // scaffolding and must never run.  Fail loudly instead of falling back.\n"
    "        anyhow::bail!(\n"
    "            \"solnix WezTerm is built Wayland-only; could not connect to a Wayland \\\n"
    "             display (WAYLAND_DISPLAY={:?}).  The X11 backend is not available on \\\n"
    "             this platform.\",\n"
    "            std::env::var_os(\"WAYLAND_DISPLAY\")\n"
    "        )\n    }",
)

# 2. lua-src: add an illumos/solaris arm (LUA_USE_POSIX) before the catch-all panic.
edit(
    "vendor/lua-src/src/lib.rs",
    "            _ => panic!(\"don't know how to build Lua for {}\", target),",
    "            _ if target.contains(\"solaris\") || target.contains(\"illumos\") => {\n"
    "                config.define(\"LUA_USE_POSIX\", None);\n"
    "            }\n"
    "            _ => panic!(\"don't know how to build Lua for {}\", target),",
)
restamp("vendor/lua-src", "src/lib.rs")
