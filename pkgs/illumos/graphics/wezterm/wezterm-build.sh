#!/usr/bin/bash
# wezterm-build.sh -- builder for graphics/wezterm/wezterm.nix: an offline cargo build of
# WezTerm (the GPU-accelerated terminal) on rust199 + the from-source gcc, Wayland-only,
# then the mk-src-pkg closure gate and a run check.  Modelled on graphics/cosmic-build.sh;
# self-contained in the wezterm/ subdir so a WezTerm edit does not move the COSMIC outputs.
#
# WezTerm renders with glium (OpenGL ES via EGL on Mesa), builds freetype/harfbuzz/zlib/libpng
# from bundled C submodules (populated here from FODs; the build.rs git fetch cannot run in the
# sandbox), and compiles its X11 backend unconditionally even in a Wayland-only build.  The X11
# C libraries are link-only stubs (wezterm-x11-stubs.sh) and the runtime X11 fallback is patched
# out (wezterm-src-fixup.py), so X11 is never entered at runtime on this X11-free platform.
set -eu
export PATH="$tools/bin:$python3/bin:$world/bin"

# FIXED build dir keyed on $buildKey (not $NIX_BUILD_TOP): ld records the link output's path and
# rustc the vendored crate paths, so a per-host build dir would name the host in the NAR.  See
# cosmic-build.sh for the full reasoning.
W=/var/tmp/wezterm-$buildKey
# The vendored crate trees are copied read-only from the store (cp -RP below), so a plain rm of $W
# fails on a host whose umask/perms leave nested vendor files unwritable (seen on lixi: rm could not
# remove vendor/xcb-imdkit/*).  chmod the tree writable first, then remove.  rmw() is used for both the
# pre-build clear and the EXIT trap.
rmw() { [ -e "$1" ] || return 0; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }
rmw "$W"
mkdir -m 700 "$W"
trap 'cd /; rmw "$W"' EXIT
cd "$W"

# The store RUNPATH and the -L search dirs, from every store lib dir in $libDirs.
RP=""
PCD=""
FCDIR=""
for d in $libDirs; do
  [ -d "$d/lib/amd64" ] && RP="$RP:$d/lib/amd64"
  for s in lib/amd64/pkgconfig share/pkgconfig; do [ -d "$d/$s" ] && PCD="$PCD:$d/$s"; done
  # The fontconfig store dir, for the deps/fontconfig build.rs illumos fallback (see below).
  [ -e "$d/lib/amd64/libfontconfig.so" ] && FCDIR="$d/lib/amd64"
done
RP="$out/lib:${RP#:}:$gccLibDir/amd64"
LD="-L$out/lib"
for d in $(echo "$RP" | tr ':' ' '); do LD="$LD -L$d"; done
mkdir -p w home "$out/lib"

# The cc/c++ wrappers rustc and cc-rs use to compile C/C++ and to link: the from-source gcc,
# the store RUNPATH baked in.  -g keeps DWARF (split into $debug below); -D_TS_ERRNO gives the
# thread-safe errno the gate requires; DBGMAP keeps build-only store paths out of the DWARF.
DBGMAP="-ffile-prefix-map=$W=/build -Wa,--debug-prefix-map=$W=/build -fdebug-prefix-map=$gcc=/build/gcc -fdebug-prefix-map=$gate=/build/sysroot"
{
  echo "#!$tools/bin/bash"
  echo "exec $gcc/bin/gcc -m64 -std=gnu17 -g $DBGMAP -D_TS_ERRNO $LD -Wl,-R,$RP \"\$@\""
} >w/cc
{
  echo "#!$tools/bin/bash"
  echo "exec $gcc/bin/g++ -m64 -g $DBGMAP -D_TS_ERRNO $LD -Wl,-R,$RP \"\$@\""
} >w/c++
chmod +x w/cc w/c++
export PATH="$W/w:$rust/bin:$PATH" HOME="$W/home" CARGO_HOME="$W/home/.cargo"
export RUSTFLAGS="--remap-path-prefix=$W=/build --remap-path-prefix=$rust=/build/rust"
# NixOS stdenv sets SOURCE_DATE_EPOCH; rust-embed and some build scripts embed mtimes without it.
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-315532800}
# Keep DWARF for $debug (NixOS separateDebugInfo for Rust: -g -C strip=none); split-debug-od.sh
# moves it out of $out afterward.
export CARGO_PROFILE_RELEASE_DEBUG=2 CARGO_PROFILE_RELEASE_STRIP=none
export CC=$W/w/cc CXX=$W/w/c++
export CC_x86_64_unknown_illumos=$W/w/cc CXX_x86_64_unknown_illumos=$W/w/c++
export CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=$W/w/cc

# --- source tree + the bundled-C font submodules --------------------------------------------
cp -RP "$src/tree" srctree
find srctree ! -type l -exec chmod u+w {} +
cd srctree
# Each font submodule FOD (unpacked tree under <fod>/tree) goes where deps/*/build.rs expects
# it, so its `if !Path::new("<sub>/.git").exists() { git submodule update }` sees a populated
# dir and never shells out to git (which the sandbox forbids).  A .git marker satisfies the
# emptiness check without being a real repo.
place_sub() {
  local fod=$1 dest=$2
  rm -rf "$dest"
  mkdir -p "$(dirname "$dest")"
  cp -RP "$fod/tree" "$dest"
  find "$dest" ! -type l -exec chmod u+w {} +
  : >"$dest/.git"
}
place_sub "$freetype2Src" deps/freetype/freetype2
place_sub "$zlibSrc" deps/freetype/zlib
place_sub "$libpngSrc" deps/freetype/libpng
place_sub "$harfbuzzSrc" deps/harfbuzz/harfbuzz

# --- vendor dir + the xcb-imdkit pure-Rust stub ---------------------------------------------
cp -r "$vendor" vendor
chmod -R u+w vendor
cmp -s Cargo.lock vendor/.Cargo.lock || { echo "FATAL: vendor FOD is for another Cargo.lock" >&2; exit 1; }
# Replace the vendored xcb-imdkit git crate (bundled X11 IME C, links libxcb/libxcb-util) with
# the pure-Rust no-op stub, then re-stamp its checksum so cargo accepts the edit offline.  The
# X11 IME path is unreachable on solnix (see the src fixup), so a no-op is correct.
IMD=$(find vendor -maxdepth 1 -type d -name 'xcb-imdkit*' | head -1)
[ -n "$IMD" ] || { echo "FATAL: no vendored xcb-imdkit" >&2; exit 1; }
rm -rf "$IMD"/src "$IMD"/build.rs "$IMD"/deps "$IMD"/examples "$IMD"/xcb-imdkit.h "$IMD"/logging.c
cp -RP "$fixups/xcb-imdkit-stub/." "$IMD/"
# Rewrite .cargo-checksum.json for the replaced file set so cargo accepts the crate offline.
python3 "$fixups/restamp-checksum.py" "$IMD"

# --- the Wayland-only src edit (patch out the runtime X11 fallback) --------------------------
python3 "$fixups/wezterm-src-fixup.py" "$PWD" "$fixups"

# --- the X11 link stubs ---------------------------------------------------------------------
CC=$W/w/cc bash "$fixups/wezterm-x11-stubs.sh" vendor "$out/lib"
PCD="$out/lib/pkgconfig:${PCD#:}"
export PKG_CONFIG_PATH="${PCD#:}" PKG_CONFIG_LIBDIR="${PCD#:}"
# cargo sets TARGET explicitly (x86_64-unknown-illumos), so the pkg_config crate treats this as
# a cross build and, by default, refuses to run pkg-config.  Host == target here, so allow it;
# without this the deps/fontconfig probe returns Err silently and -lfontconfig is dropped,
# leaving wezterm_font's Fc* symbols undefined at the final link.
export PKG_CONFIG_ALLOW_CROSS=1
# The pkg_config crate still refuses the fontconfig probe under cargo's cross detection even with
# the flag above, so deps/fontconfig/build.rs (patched by wezterm-src-fixup.py) also honours an
# explicit lib dir.  fontconfig's symbols link from solnix's real libfontconfig here.
export WEZTERM_FONTCONFIG_LIB="$FCDIR"

mkdir -p .cargo
# WezTerm ships a .cargo/config (Windows-only linker settings).  cargo prefers the legacy
# `config` over `config.toml`, so it would shadow the vendor source-replacement and then try to
# fetch the xcb-imdkit git source online (which fails under --offline).  Drop the stock file and
# use only the vendor's config.toml, which replaces BOTH the crates.io and the git sources.
rm -f .cargo/config
cp vendor/.cargo-config.toml .cargo/config.toml

# --- build the three binaries ---------------------------------------------------------------
J=${NIX_BUILD_CORES:-0}
[ "$J" -gt 0 ] 2>/dev/null || J=16
# wezterm-gui carries the window crate (Wayland + stubbed X11); wezterm and wezterm-mux-server
# are headless and link no X11.  --features wayland turns on window/wayland.  vendored-fonts
# (a default of wezterm-gui) ships the bundled fonts; keep the other defaults.
cargo build --release --offline -j "$J" \
  -p wezterm-gui --features wayland \
  -p wezterm -p wezterm-mux-server
T=target/release

# wezterm-gui is the only binary that opens a GL context: window/src/egl.rs dlopens the bare
# soname "libEGL.so.1" (libloading), not a link-time NEEDED entry, so unlike cosmic-comp (which
# LINKS libEGL via smithay and resolves it through its RUNPATH) the lookup is not satisfied by the
# binary's own RUNPATH deterministically.  The wrapper prepends Mesa's lib/amd64 to LD_LIBRARY_PATH
# so the dlopen resolves Mesa's libEGL (and, transitively, its libGLESv2/libgbm/libgallium carrying
# the iris DRI driver), and sets EGL_PLATFORM=wayland so Mesa selects the Wayland platform.  Mesa
# negotiates the DRM device over the Wayland dma-buf protocol from cosmic-comp, so no GBM device
# node env is needed, exactly as cosmic-comp runs with no GL env of its own.  wezterm and
# wezterm-mux-server are headless and open no GL, so they ship unwrapped.
mkdir -p "$out/bin"
mkdir -p "$out/libexec"
cp "$T/wezterm-gui" "$out/libexec/wezterm-gui"
{
  echo "#!$runtimeBash"
  echo "LD_LIBRARY_PATH=$mesaLib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}; export LD_LIBRARY_PATH"
  echo ": \"\${EGL_PLATFORM:=wayland}\"; export EGL_PLATFORM"
  echo "exec -a \"\$0\" $out/libexec/wezterm-gui \"\$@\""
} >"$out/bin/wezterm-gui"
chmod +x "$out/bin/wezterm-gui"
cp "$T/wezterm" "$out/bin/"
cp "$T/wezterm-mux-server" "$out/bin/"

# --- data files: desktop entry, icon, terminfo, appdata -------------------------------------
install -Dm0644 assets/wezterm.desktop "$out/share/applications/org.wezfurlong.wezterm.desktop"
install -Dm0644 assets/wezterm.appdata.xml "$out/share/metainfo/org.wezfurlong.wezterm.appdata.xml"
install -Dm0644 assets/icon/terminal.png "$out/share/icons/hicolor/128x128/apps/org.wezfurlong.wezterm.png"
# terminfo: compiled with the store tic (ncurses, in $tools) into $out/share/terminfo.
if command -v tic >/dev/null 2>&1; then
  TERMINFO="$out/share/terminfo" tic -x -o "$out/share/terminfo" termwiz/data/wezterm.terminfo 2>/dev/null \
    || echo "note: tic failed on wezterm.terminfo (non-fatal)" >&2
fi

# --- the closure gate (every ELF resolves inside /nix/store) --------------------------------
cd "$W"
: >fail
# DWARF -> $debug by build-id, then gstrip the $out ELFs (NixOS separateDebugInfo for illumos).
/usr/bin/bash "$splitDebug" "$out" "$debug" "$buildKey" "$tools/bin" fail
bash "$zeroChecksum" "$out" fail
bash "$tsErrnoGate" "$out" 2>>fail || echo "ts-errno gate failed" >>fail
find "$out" -type f >files
while read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
  for x in "$gate" "$gcc/"; do grep -q "$x" "$f" && echo "$f names $x" >>fail; done
  elfdump -d "$f" 2>/dev/null | grep -q NEEDED || continue
  for e in $(elfdump -d "$f" | awk '$2=="RUNPATH"||$2=="RPATH"{print $4}' | tr ':' ' '); do
    case "$e" in /nix/store/* | '$ORIGIN'*) ;; *) echo "$f RUNPATH $e" >>fail ;; esac
  done
  (unset LD_LIBRARY_PATH; ldd -r "$f") 2>&1 | awk -v f="$f" '/symbol not found/ {print f": "$0}' >>fail
  (unset LD_LIBRARY_PATH; ldd "$f") 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}' >>fail
done <files
# An uncompressed .debug must not name the gate proto, the compiler or the rust toolchain.
for x in "$gate" "$gcc/" "$rust/"; do grep -rlF "$x" "$debug" 2>/dev/null | sed "s|\$| names $x (debug info must be compressed)|" >>fail; done
if [ -s fail ]; then
  echo "FATAL: closure gate failed:" >&2
  head -40 fail >&2
  exit 1
fi
echo "=== $name: every ELF resolves inside /nix/store ===" >&2

# --- run check: the CLI starts with every symbol bound and reaches main ---------------------
# wezterm (the CLI) --version reaches main with no display needed.  wezterm-gui needs a Wayland
# display (absent here), so it is checked only for a clean dynamic-link start, not a full run:
# LD_BIND_NOW binds every symbol at startup, so a stub or a missing symbol fails HERE.  A clean
# "no Wayland display" exit (our patched bail) is the success signal for the GUI.
runok() {
  local b=$1 rc=0 o="$W/solnix-check/$1.txt"
  shift
  mkdir -p "$W/solnix-check"
  (cd "$W"; unset WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS
    export XDG_RUNTIME_DIR="$W/home" LD_BIND_NOW=1
    exec /usr/bin/ctrun -l child -o noorphan /usr/bin/bash -c 'timeout 20 "$@" < /dev/null; echo $? > "$0"' \
      "$o.rc" "$out/bin/$b" "$@" </dev/null) >"$o" 2>&1 || rc=$?
  [ -s "$o.rc" ] && rc=$(cat "$o.rc")
  echo "rc=$rc" >>"$o"
  if grep -Eq 'ld\.so\.1: .*fatal|relocation error|symbol not found' "$o"; then
    echo "FATAL: run check $b $* (ld.so error, rc=$rc):" >&2; head -20 "$o" >&2; exit 1
  fi
  echo "run check $b $*: rc=$rc: $(head -c 200 "$o" | tr '\n' ' ')" >&2
  echo "$rc"
}

# wezterm --version: must reach main and print a version (rc 0).
rc=$(runok wezterm --version | tail -1)
[ "$rc" = 0 ] || { echo "FATAL: wezterm --version did not exit 0 (rc=$rc)" >&2; exit 1; }
grep -q "wezterm" "$W/solnix-check/wezterm.txt" || { echo "FATAL: wezterm --version printed no version" >&2; exit 1; }
# wezterm-gui: with no Wayland display it must start cleanly and exit via our Wayland-only bail
# (proving the dynamic linker bound every symbol, including the X11 stubs, and main ran), NOT
# die on an ld.so error or a stub abort().  SIGABRT (134) from a stub would mean the X11 path
# ran -- treat it as FATAL.
rc=$(runok wezterm-gui start -- /bin/true | tail -1)
if [ "$rc" = 134 ]; then
  echo "FATAL: wezterm-gui aborted (rc=134): the X11 stub path may have run; check the log" >&2
  head -20 "$W/solnix-check/wezterm-gui.txt" >&2
  exit 1
fi
echo "run check wezterm-gui: started clean (rc=$rc, no display -> Wayland-only bail expected)" >&2
