#!/usr/bin/bash
# wezterm-x11-stubs.sh <vendor-dir> <outlib>: link-only STUB X11 libraries for WezTerm.
#
# solnix is deliberately X11-free: the illumos gate ships no xcb/Xlib headers, and
# pkgs/illumos/graphics/input.nix builds libxkbcommon WITHOUT its -x11 variant.  WezTerm's
# `window` crate, however, compiles its X11 backend on every unix-not-macos target and links
# the x11 / xcb / xkbcommon-x11 C libraries unconditionally (only `wayland` is a cargo
# feature).  We build WezTerm Wayland-only and patch the runtime X11 path to bail before it
# runs (wezterm-src-fixup.py), so these stubs are LINK-TIME SCAFFOLDING ONLY and are never
# called.  Each symbol aborts via abort() if ever reached, so a future regression that enters
# the X11 path dies immediately and visibly rather than corrupting state.
#
# The symbol lists are HARVESTED from the pinned vendored crate sources (not from a live
# libX11), so the stubs are byte-identical across builds and survive `nix-build --check`:
#   libxcb.so           : the 38 C fns in xcb/src/ffi/{base,ext}.rs (xcb 1.x dispatches every
#                         extension request through these generic fns; there are no per-request
#                         C symbols and the extension-id is a crate-internal Rust static).
#   libX11.so           : the x11_link! Xlib block in x11/src/xlib.rs (xlib + xlib_xcb features).
#   libX11-xcb.so       : XGetXCBConnection, XSetEventQueueOwner (x11/src/xlib_xcb.rs).
#   libxkbcommon-x11.so : the xkb_x11_* fns in xkbcommon/src/xkb/x11/ffi.rs.
# libxkbcommon.so itself is NOT stubbed: solnix serves the real one (graphics.libxkbcommon).
#
# .pc files (x11.pc, x11-xcb.pc) satisfy the x11 crate's build.rs pkg_config probe of the
# xlib + xlib_xcb features (it panics via .unwrap() with no .pc).  xcb and xkbcommon link via
# #[link(name=..)] and need no .pc.
set -eu

V=$1
O=$2
# A fixed name in the caller's build tree, which the compiler wrapper maps to /build: a mktemp name would go into the stubs' DWARF.
T=$PWD/x11-stubs
mkdir "$T"
trap 'find "$T" -depth -delete' EXIT
mkdir -p "$O/pkgconfig"

# find_crate <name>: the vendored crate dir <name>.  cargo vendor names dirs by the bare crate
# name (no version suffix), so prefer an exact-match dir, falling back to a <name>-<version>
# glob for older cargo.
find_crate() {
  local hit
  if [ -d "$V/$1" ]; then
    echo "$V/$1"
    return 0
  fi
  hit=$(find "$V" -maxdepth 1 -type d -name "$1-*" | head -1)
  [ -n "$hit" ] || { echo "FATAL: wezterm-x11-stubs: no vendored crate $1" >&2; exit 1; }
  echo "$hit"
}

# gen <soname> <pcname> <version> <min-symbols> <symbol...>: a stub .so exporting every named
# symbol as a C function that abort()s, plus a matching .pc.
gen() {
  local so=$1 pcn=$2 ver=$3 min=$4
  shift 4
  {
    echo '#include <stdlib.h>'
    for s in "$@"; do echo "long $s(void) { abort(); }"; done
  } >"$T/$pcn.c"
  local n
  n=$(grep -c '^long ' "$T/$pcn.c")
  [ "$n" -ge "$min" ] || { echo "FATAL: wezterm-x11-stubs: only $n symbols for $so (want >= $min)" >&2; exit 1; }
  $CC -shared -fPIC -O1 -o "$O/$so" "$T/$pcn.c" -Wl,-h,"$so"
  ln -sf "$so" "$O/${so%%.so*}.so"
  # ${libdir} is literal pkg-config syntax, not a shell expansion.
  # shellcheck disable=SC2016
  printf 'libdir=%s\nincludedir=%s\nName: %s\nDescription: solnix X11-link STUB (never called)\nVersion: %s\nLibs: -L${libdir} -l%s\nCflags:\n' \
    "$O" "$O" "$pcn" "$ver" "${so#lib}" | sed 's/\.so\.[0-9]*$//' >"$O/pkgconfig/$pcn.pc"
  echo "STUB $so: $n symbols" >&2
}

XCB=$(find_crate xcb)
X11=$(find_crate x11)
XKB=$(find_crate xkbcommon)

# libxcb: pub(crate) fn NAME( in src/ffi/base.rs + ext.rs.
xcb_syms=$(grep -rhoE 'pub\(crate\) fn [a-z_0-9]+' "$XCB"/src/ffi/base.rs "$XCB"/src/ffi/ext.rs | awk '{print $NF}' | sort -u)
# shellcheck disable=SC2086  # word-splitting the symbol list is intended
gen libxcb.so.1 xcb 1.14.0 30 $xcb_syms

# libX11: the x11_link! Xlib block (pub fn NAME () in src/xlib.rs).
x11_syms=$(grep -hoE 'pub fn [A-Za-z_0-9]+ *\(' "$X11"/src/xlib.rs | awk '{print $3}' | sed 's/(.*//' | sort -u)
# shellcheck disable=SC2086
gen libX11.so.6 x11 1.8.7 700 $x11_syms

# libX11-xcb: the two bridge fns.
x11xcb_syms=$(grep -hoE 'pub fn [A-Za-z_0-9]+' "$X11"/src/xlib_xcb.rs | awk '{print $NF}' | sort -u)
# shellcheck disable=SC2086
gen libX11-xcb.so.1 x11-xcb 1.8.7 2 $x11xcb_syms

# libxkbcommon-x11: the xkb_x11_* fns.
xkbx11_syms=$(grep -hoE 'pub fn [a-z_0-9]+' "$XKB"/src/xkb/x11/ffi.rs | awk '{print $NF}' | sort -u)
# shellcheck disable=SC2086
gen libxkbcommon-x11.so.0 xkbcommon-x11 1.7.0 4 $xkbx11_syms

# libxcb-image: WezTerm's window/src/os/x11/xcb_util.rs links it directly (#[link(name =
# "xcb-image")]) for the three xcb_image_* fns it declares.  Unlike the crate FFI above, this
# set lives in WezTerm's own source, not a vendored crate, so the three stable xcb-util/image
# entry points are listed here.
gen libxcb-image.so.0 xcb-image 0.4.0 3 xcb_image_create_native xcb_image_destroy xcb_image_put

echo "wezterm-x11-stubs: wrote link-only X11 stubs to $O" >&2
