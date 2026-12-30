#!/usr/bin/env python3
# zed-wgpu30-illumos.py <vendor> -- turn on wgpu 30's Vulkan and GLES backends for illumos.
#
# Ported forward from pkgs/illumos/wgpu-illumos.py (which targets wgpu 28 from crates.io).
# Zed 1.25.3 pins wgpu 30.0.0 from a git rev, whose cfg layout changed from 28:
#   - wgpu 28 had `any(windows, linux, android, freebsd)` lists in wgpu/build.rs (vulkan, gles,
#     2 freebsd gates) and a wgpu-core-deps-windows-linux-android target-dep crate.
#   - wgpu 30 routes both backends through a `windows_linux_android` cfg_alias in
#     wgpu-core/build.rs and wgpu/build.rs, and the target-dep crate is renamed
#     wgpu-core-deps-linux-android-bsd, pulled by a [target.'cfg(any(linux,android,freebsd))']
#     section in wgpu-core/Cargo.toml.
# The illumos need is identical to 28: wgpu-hal's Vulkan/GLES code is plain unix (ash dlopens
# libvulkan.so.1; gbm/EGL via Mesa), so adding illumos next to freebsd in each cfg list is the
# whole port. Only the anchors moved. Zed enables wgpu features std,metal,gles,vulkan,wgsl,webgpu
# (NO drm), so the drm cfg list is left alone.
#
# Each anchor must match the expected count (FATAL otherwise), and .cargo-checksum.json is
# re-stamped for every edited file so cargo accepts the edits offline.
import sys
import os
import json
import hashlib

V = sys.argv[1]
FB = 'target_os = "freebsd"'
IL = 'target_os = "freebsd", target_os = "illumos", target_os = "solaris"'


def stamp(crate_dir, rel):
    """Re-stamp the sha256 of an edited vendored file in its .cargo-checksum.json."""
    ck = os.path.join(crate_dir, ".cargo-checksum.json")
    sums = json.load(open(ck))
    if rel not in sums["files"]:
        sys.exit("FATAL: zed-wgpu30: no checksum entry %s/%s" % (os.path.basename(crate_dir), rel))
    sums["files"][rel] = hashlib.sha256(open(os.path.join(crate_dir, rel), "rb").read()).hexdigest()
    json.dump(sums, open(ck, "w"))


def edit(crate, rel, want):
    """Add illumos+solaris next to each of `want` freebsd gates in crate/rel, then re-stamp."""
    d = os.path.join(V, crate)
    p = os.path.join(d, rel)
    s = open(p, encoding="utf-8").read()
    if "target_os = \"illumos\"" in s:
        sys.exit("FATAL: zed-wgpu30: %s/%s already names illumos" % (crate, rel))
    n = s.count(FB)
    if n != want:
        sys.exit("FATAL: zed-wgpu30: %s/%s has %d freebsd gates, want %d (wgpu changed?)"
                 % (crate, rel, n, want))
    open(p, "w", encoding="utf-8").write(s.replace(FB, IL))
    stamp(d, rel)
    print("zed-wgpu30 %s/%s: %d gates widened" % (crate, rel, n), file=sys.stderr)


# wgpu-core/build.rs: the windows_linux_android cfg_alias drives both gles and vulkan.  One
# freebsd token on that line; the drm line below also names freebsd but we do not touch drm
# (Zed does not enable the wgpu drm feature), so edit only the alias line by hand.
def edit_alias():
    crate, rel = "wgpu-core", "build.rs"
    d = os.path.join(V, crate)
    p = os.path.join(d, rel)
    s = open(p, encoding="utf-8").read()
    anchor = ('windows_linux_android: { any(windows, target_os = "linux", '
              'target_os = "android", target_os = "freebsd") }')
    if s.count(anchor) != 1:
        sys.exit("FATAL: zed-wgpu30: wgpu-core/build.rs windows_linux_android anchor not unique")
    new = ('windows_linux_android: { any(windows, target_os = "linux", '
           'target_os = "android", target_os = "freebsd", target_os = "illumos", '
           'target_os = "solaris") }')
    open(p, "w", encoding="utf-8").write(s.replace(anchor, new))
    stamp(d, rel)
    print("zed-wgpu30 wgpu-core/build.rs: windows_linux_android widened", file=sys.stderr)


# wgpu-core/Cargo.toml: the target cfg that pulls wgpu-core-deps-linux-android-bsd.
def edit_core_cargo():
    crate, rel = "wgpu-core", "Cargo.toml"
    d = os.path.join(V, crate)
    p = os.path.join(d, rel)
    s = open(p, encoding="utf-8").read()
    anchor = ('[target.\'cfg(any(target_os = "linux", target_os = "android", '
              'target_os = "freebsd"))\'.dependencies.wgpu-core-deps-linux-android-bsd]')
    if s.count(anchor) != 1:
        sys.exit("FATAL: zed-wgpu30: wgpu-core/Cargo.toml deps target anchor not unique")
    new = ('[target.\'cfg(any(target_os = "linux", target_os = "android", '
           'target_os = "freebsd", target_os = "illumos", target_os = "solaris"))\''
           '.dependencies.wgpu-core-deps-linux-android-bsd]')
    open(p, "w", encoding="utf-8").write(s.replace(anchor, new))
    stamp(d, rel)
    print("zed-wgpu30 wgpu-core/Cargo.toml: deps target widened", file=sys.stderr)


# wgpu/build.rs: the vulkan and gles cfg lists each name freebsd once; drm names it once too but
# we leave drm alone, so widen exactly the two backend lists by their own anchors.
def edit_wgpu_build():
    crate, rel = "wgpu", "build.rs"
    d = os.path.join(V, crate)
    p = os.path.join(d, rel)
    s = open(p, encoding="utf-8").read()
    pairs = [
        ('all(any(windows, target_os = "linux", target_os = "android", '
         'target_os = "freebsd"), feature = "vulkan")',
         'all(any(windows, target_os = "linux", target_os = "android", '
         'target_os = "freebsd", target_os = "illumos", target_os = "solaris"), '
         'feature = "vulkan")'),
        ('all(any(windows, target_os = "linux", target_os = "android", '
         'target_os = "freebsd", Emscripten), feature = "gles")',
         'all(any(windows, target_os = "linux", target_os = "android", '
         'target_os = "freebsd", target_os = "illumos", target_os = "solaris", '
         'Emscripten), feature = "gles")'),
    ]
    for old, new in pairs:
        if s.count(old) != 1:
            sys.exit("FATAL: zed-wgpu30: wgpu/build.rs anchor not unique: %r" % old[:60])
        s = s.replace(old, new)
    open(p, "w", encoding="utf-8").write(s)
    stamp(d, rel)
    print("zed-wgpu30 wgpu/build.rs: vulkan + gles widened", file=sys.stderr)

# wgpu-core-deps-linux-android-bsd/Cargo.toml: this target-dep crate is what actually pulls
# wgpu-hal with default-features (vulkan + gles) on the unix-desktop targets, and it carries its
# OWN cfg(any(linux, android, freebsd, netbsd)) gate that does NOT list illumos.  Without widening
# it, wgpu-hal builds on illumos with neither feature, so wgpu-hal's #[cfg(vulkan)]/#[cfg(gles)]
# re-exports (hal::api::Vulkan / ::Gles) are configured out and wgpu-core fails E0425.  (edit_alias
# and edit_core_cargo above set the cfg aliases and the solnix deps-crate gate, but this crate's
# internal target gate is the one that turns the wgpu-hal features on.)
def edit_core_deps():
    crate, rel = "wgpu-core-deps-linux-android-bsd", "Cargo.toml"
    d = os.path.join(V, crate)
    p = os.path.join(d, rel)
    s = open(p, encoding="utf-8").read()
    anchor = ('[target.\'cfg(any(target_os = "linux", target_os = "android", '
              'target_os = "freebsd", target_os = "netbsd"))\'.dependencies.wgpu-hal]')
    if s.count(anchor) != 1:
        sys.exit("FATAL: zed-wgpu30: wgpu-core-deps-linux-android-bsd target anchor not unique")
    new = ('[target.\'cfg(any(target_os = "linux", target_os = "android", '
           'target_os = "freebsd", target_os = "netbsd", target_os = "illumos", '
           'target_os = "solaris"))\'.dependencies.wgpu-hal]')
    open(p, "w", encoding="utf-8").write(s.replace(anchor, new))
    stamp(d, rel)
    print("zed-wgpu30 wgpu-core-deps-linux-android-bsd/Cargo.toml: target widened", file=sys.stderr)


edit_alias()
edit_core_cargo()
edit_core_deps()
edit_wgpu_build()
print("zed-wgpu30 illumos fixup applied", file=sys.stderr)
