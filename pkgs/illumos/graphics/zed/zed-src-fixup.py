#!/usr/bin/env python3
"""zed-src-fixup.py <srctree> -- the illumos source edits to Zed's own crates (the
editor + audio source, NOT vendored crates).  Run from the build on the unpacked Zed tree.

Two edits, each asserting its anchor is present exactly as expected and failing loudly
otherwise (so a Zed bump that moved an anchor breaks the build rather than silently skipping):

1. crates/zed/Cargo.toml: drop the "x11" feature from the gpui_platform dependency, leaving
   "wayland".  solnix is X11-free (no xcb/Xlib headers; libxkbcommon built without -x11), so the
   gpui_linux x11 backend (which pulls xcb 1.6.0, xkbcommon/x11, xim as C/X11 deps) must not
   compile.  x11 is a proper cargo feature here (unlike wezterm's window crate, which compiled
   its X11 backend unconditionally and needed link-stubs), so declining the feature is the whole
   X11-free handling -- no stubs needed.

2. crates/audio: add illumos+solaris to the three freebsd-inclusive cfg gates that select the
   no-WebRTC path.  Zed's audio crate pulls libwebrtc (zed-industries/livekit-rust-sdks, a C++
   WebRTC native build) on every target except windows-gnu and freebsd, and uses it only for the
   echo canceller.  illumos has no prebuilt libwebrtc and building it is out of scope for the
   editor, so illumos takes the same no-op EchoCanceller freebsd already uses.  cpal falls back
   to its NullHost on illumos automatically (alsa is gated to linux/dragonfly/freebsd/netbsd), so
   no audio-device fixup is needed; only the libwebrtc dependency is cut.
"""
import sys

SRC = sys.argv[1]


def edit(path, old, new, count=1):
    """Replace exactly `count` occurrences of `old` with `new` in SRC/path, or die."""
    p = f"{SRC}/{path}"
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != count:
        sys.exit(f"FATAL: zed-src-fixup anchor in {path} found {n} times (want {count}): {old[:70]!r}")
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print(f"zed-src-fixup {path}: {count} edit(s)", file=sys.stderr)


# 1. Wayland-only: drop x11 from the editor's gpui_platform features.
edit("crates/zed/Cargo.toml",
     '    "screen-capture",\n'
     '    "font-kit",\n'
     '    "wayland",\n'
     '    "x11",\n'
     ']',
     '    "screen-capture",\n'
     '    "font-kit",\n'
     '    "wayland",\n'
     ']')

# 2. Cut libwebrtc on illumos: the audio crate's dependency target gate.
edit("crates/audio/Cargo.toml",
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd")))\'.dependencies]\n'
     'libwebrtc.workspace = true',
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris")))\'.dependencies]\n'
     'libwebrtc.workspace = true')

# 2b. The echo-canceller cfg arms: illumos joins the no-WebRTC (fake) path.  Four occurrences of
# each gate (the real-impl negated form and the fake-impl positive form, at the mod and the
# pub-use sites), so widen each distinct gate string across all its occurrences.
edit("crates/audio/src/audio_pipeline/echo_canceller.rs",
     '#[cfg(not(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd")))]',
     '#[cfg(not(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris")))]',
     count=2)
edit("crates/audio/src/audio_pipeline/echo_canceller.rs",
     '#[cfg(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd"))]',
     '#[cfg(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris"))]',
     count=2)

# 3. Cut libwebrtc + the real livekit on illumos: the livekit_client crate makes the same
# freebsd-vs-else split as the audio crate.  freebsd gets livekit_api (the lightweight HTTP room
# API, no webrtc) plus a mock_client; non-freebsd gets libwebrtc + the real livekit SDK.  illumos
# joins the freebsd side: the editor builds with the mock livekit client and no WebRTC (so the
# collab call feature has no real audio/video transport on illumos, which is an accepted cut --
# the editor core does not need it).
edit("crates/livekit_client/Cargo.toml",
     '[target.\'cfg(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd"))\'.dependencies]',
     '[target.\'cfg(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris"))\'.dependencies]')
edit("crates/livekit_client/Cargo.toml",
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd")))\'.dependencies]',
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris")))\'.dependencies]')

# 3b. livekit_client/lib.rs: five multi-line cfg blocks select the real client vs the mock.  Each
# carries the line pair `all(windows-gnu),` then `target_os = "freebsd"`; widen that fragment so
# illumos+solaris land on the freebsd (mock) side in every block.
edit("crates/livekit_client/src/lib.rs",
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd"',
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd",\n'
     '        target_os = "illumos",\n'
     '        target_os = "solaris"',
     count=5)

print("zed-src-fixup applied", file=sys.stderr)
