#!/usr/bin/env python3
# wezterm-src-fixup.py <srctree>: the solnix illumos source edits for WezTerm.
#
# solnix is a Wayland-only, X11-free platform (pkgs/illumos/graphics/input.nix built
# libxkbcommon without its -x11 variant, and the illumos gate ships no xcb/Xlib headers).
# WezTerm's `window` crate, however, compiles its X11 backend unconditionally on every
# unix-not-macos target (window/Cargo.toml gates x11/xcb/xkbcommon-x11/xcb-imdkit under
# cfg(all(unix, not(target_os = "macos"))) with no cargo feature; only `wayland` is a
# feature).  We build with --features wayland and link the X11 symbols against link-only
# stubs (wezterm-x11-stubs.sh), but a terminal that is someone's daily driver must never
# actually ENTER the stubbed X11 path at runtime.
#
# window/src/os/x_and_wayland.rs Connection::create_new() tries Wayland first and, on ANY
# Wayland-init error, FALLS THROUGH to Connection::X11(XConnection::create_new()?).  That
# fallback is the single runtime entry into the X11 backend (and the only place the
# xcb-imdkit input-method client is constructed).  On solnix, calling it would reach the
# stub libxcb/libX11 and die.  This edit replaces the fallback with a loud, clean error so
# that a Wayland failure reports the missing display and exits, instead of crashing inside
# a stub.  After it, XConnection::create_new() is unreachable, so the X11 stubs are purely
# link-time scaffolding.
#
# Every anchor must match exactly once (FATAL otherwise), so an upstream change that moves
# the dispatch fails here rather than silently leaving the hazard in place.
import sys
import os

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


# The X11 fallback -> a clean Wayland-only error.  Note: the surrounding
# `#[cfg(feature = "wayland")]` guard means this file is always built with the
# wayland feature on (solnix's only build), so the bail is always reachable as the
# non-Wayland outcome, and XConnection::create_new() is never called.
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
