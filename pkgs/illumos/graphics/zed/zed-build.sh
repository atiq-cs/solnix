#!/usr/bin/bash
# zed-build.sh -- builder for graphics/zed/zed.nix: an offline cargo build of Zed
# (zed-editor 1.25.3, the Rust GUI editor) on rust199 + the from-source gcc, Wayland-only,
# then the mk-src-pkg closure gate and a run check.  Modelled on graphics/wezterm/wezterm-build.sh;
# self-contained in the zed/ subdir so a Zed edit does not move the COSMIC outputs.
#
# Zed renders with wgpu (gpui_wgpu) over Vulkan (wgpu-hal/ash dlopens libvulkan.so.1) and GLES on
# Mesa, the same stack cosmic-term-wgpu proved on illumos.  Its gpui_linux Wayland backend uses
# C libwayland-client via wayland-backend's client_system+dlopen feature (NOT the pure-Rust server
# backend maki fixed).  Zed is built Wayland-only: the x11 cargo feature is declined in
# zed-src-fixup.py, so no X11 C libraries are linked and no link stubs are needed.
#
# The illumos port widens Zed's own linux/freebsd cfg gates to include illumos (zed-widen-freebsd.py:
# gpui treats freebsd as its tier-2 unix desktop, illumos is the same tier), applies the proven
# wayland-client 0.31.11 + calloop-wayland-source illumos patches to the vendored crates, turns on
# wgpu 30's Vulkan/GLES backends for illumos (zed-wgpu30-illumos.py), and cuts the WebRTC/libwebrtc
# collab transport (illumos joins freebsd's no-webrtc path in zed-src-fixup.py).
set -eu
export PATH="$tools/bin:$python3/bin:$world/bin"
export PYTHONDONTWRITEBYTECODE=1

# FIXED build dir keyed on $buildKey (not $NIX_BUILD_TOP): ld records the link output's path and
# rustc the vendored crate paths, so a per-host build dir would name the host in the NAR.  See
# wezterm-build.sh / cosmic-build.sh for the full reasoning.
rmw() { [ -e "$1" ] || return 0; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }
W=/var/tmp/zed-$buildKey
rmw "$W"
mkdir -m 700 "$W"
trap 'cd /; rmw "$W"' EXIT
cd "$W"

# The store RUNPATH and the -L search dirs, from every store lib dir in $libDirs.  Also capture the
# fontconfig store dir for the yeslogic-fontconfig-sys pkg-config probe.
RP=""
PCD=""
for d in $libDirs; do
  [ -d "$d/lib/amd64" ] && RP="$RP:$d/lib/amd64"
  for s in lib/amd64/pkgconfig share/pkgconfig; do [ -d "$d/$s" ] && PCD="$PCD:$d/$s"; done
done
RP="${RP#:}:$gccLibDir/amd64"
LD=""
for d in $(echo "$RP" | tr ':' ' '); do LD="$LD -L$d"; done
mkdir -p w home

# The cc/c++ wrappers rustc and cc-rs use.  -g keeps DWARF (split into $debug below); -D_TS_ERRNO
# gives the thread-safe errno the gate requires; DBGMAP keeps build-only store paths out of DWARF.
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
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-315532800}
export CARGO_PROFILE_RELEASE_DEBUG=2 CARGO_PROFILE_RELEASE_STRIP=none
export CC=$W/w/cc CXX=$W/w/c++
export CC_x86_64_unknown_illumos=$W/w/cc CXX_x86_64_unknown_illumos=$W/w/c++
export CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=$W/w/cc
# Zed's build.rs derives ZED_COMMIT_SHA from `git` when unset; there is no git in the sandbox, so
# pin it (and build a stable-channel, assets-embedded binary).
export ZED_COMMIT_SHA=0000000000000000000000000000000000000000
export RELEASE_CHANNEL=stable

# --- source tree -----------------------------------------------------------------------------
cp -RP "$src/tree" srctree
find srctree ! -type l -exec chmod u+w {} +
cd srctree

# --- the illumos source edits to Zed's OWN crates -------------------------------------------
# follow-freebsd widener first (the 116 linux+freebsd gates), then the targeted edits (x11 drop,
# libwebrtc/livekit cut).  Order is independent (distinct anchors) but run widen first so the
# targeted edits see the unwidened freebsd-only gates they anchor on.
python3 "$fixups/zed-widen-freebsd.py" "$PWD"
python3 "$fixups/zed-src-fixup.py" "$PWD"

# Replace the crashes crate with a no-op facade on illumos: it pulls minidumper -> crash-context
# + minidumper's socket IPC + minidump-writer, none of which have an illumos backend.  The facade
# keeps the crate's public API (so the zed crate compiles and links) and drops the unsupported
# dependencies in its Cargo.toml.  Edits Zed's own crate, so no checksum re-stamp.
python3 "$fixups/zed-crashes-illumos.py" "$PWD"

# --- vendor dir ------------------------------------------------------------------------------
cp -r "$vendor" vendor
chmod -R u+w vendor
cmp -s Cargo.lock vendor/.Cargo.lock || { echo "FATAL: vendor FOD is for another Cargo.lock" >&2; exit 1; }

# vfixpatch <crate-dir> <patch> : apply a unified patch to a vendored crate dir, then re-stamp
# that crate's .cargo-checksum.json for exactly the edited file(s).  cargo verifies vendored
# crates against the manifest before an offline build, so an unstamped edit is rejected.
# cargo vendor names dirs by the bare crate name (no version suffix), e.g. vendor/wayland-client.
vfixpatch() {
  local name=$1 patch=$2 dir="vendor/$1"
  [ -d "$dir" ] || { echo "FATAL: zed-build: no vendored crate $name" >&2; exit 1; }
  ( cd "$dir" && patch -p1 < "$patch" ) || { echo "FATAL: zed-build: patch $patch on $dir failed" >&2; exit 1; }
  python3 "$fixups/restamp-checksum.py" "$dir"
}

# the proven illumos Wayland-client patches (reused verbatim from the solnix rust-patches set):
#   wayland-client 0.31.11  -- poll with an 8ms timeout + read-regardless (illumos readiness does
#                              not propagate through poll, so an infinite poll wedges roundtrip).
#   calloop-wayland-source  -- drive the queue from a periodic Timer (the Generic FD never wakes
#                              on illumos), the client-side mirror of the smallvil server fix.
vfixpatch 'wayland-client' "$fixups/wayland-client-0.31.11-illumos-blocking-read-timeout.patch"
vfixpatch 'calloop-wayland-source' "$fixups/calloop-wayland-source-illumos-timer-dispatch.patch"

# turn on wgpu 30's Vulkan + GLES native backends for illumos (anchors ported from wgpu 28's
# wgpu-illumos.py); re-stamps the edited vendored files itself.
python3 "$fixups/zed-wgpu30-illumos.py" "$PWD/vendor"

# add an unsupported-capture branch to the vendored zed-scap crate: its nine public functions are
# cfg-gated to macos/windows/linux/freebsd only, so on illumos every body is empty and returns ()
# where a real type is wanted.  The catch-all arm returns the honest unsupported value per type
# (screen capture is not essential to run the editor).  scap is vendored, so re-stamp its whole
# checksum map (restamp-checksum.py) after the edit, as vfixpatch does for the wayland patches.
python3 "$fixups/zed-scap-illumos.py" "$PWD/vendor"
python3 "$fixups/restamp-checksum.py" "vendor/zed-scap"

# illumos port of wayland-backend's pure-Rust SERVER backend (src/rs/server_impl): upstream has
# only epoll (linux) and kqueue (bsd/macos) readiness backends, so on illumos three bindings
# (poll_fd, ret, dispatch_all_clients) exist in no cfg arm and socket.rs uses the absent
# RecvFlags::CMSG_CLOEXEC.  The shared cli/rust-fixups script adds an illumos/solaris arm at each
# site (poll(2) readiness + post-recvmsg CLOEXEC).  gpui's wayland path pulls this crate's server
# feature; re-stamp the vendored crate after the edit.
python3 "$waylandBackendFixup" "vendor/wayland-backend"
python3 "$fixups/restamp-checksum.py" "vendor/wayland-backend"

# stub the vendored minidump-writer crate for illumos: it has crash-dump backends only for
# linux/android/windows/macos (lib.rs cfg_if, no other arm), so on illumos its always-compiled
# process_reader.rs/module_reader.rs reference undefined ProcessReader/CopyFromProcessError.  The
# fixup adds a no-op backend (read() returns unsupported); zed's crashes/minidumper gate their
# real minidump_writer use to the four supported OSes, so the crate only needs to compile here.
# Re-stamp after the edit (new files are added, so a full re-stamp, not per-file).
python3 "$fixups/zed-minidump-illumos.py" "$PWD/vendor"
python3 "$fixups/restamp-checksum.py" "vendor/minidump-writer"

# let the vendored ipc-channel crate build + work on illumos: its OS backend selector
# (src/platform/mod.rs) covers unix(linux/openbsd/freebsd), macos, windows and an in-process
# fallback, but not illumos, so the os module is undefined (E0432).  illumos runs the same
# AF_UNIX/SOCK_SEQPACKET/shm_open unix backend freebsd uses; add it to the two unix gates, and fix
# the hardcoded SCM_RIGHTS (0x01 on BSD, 0x1010 on illumos) so fd passing is correct.  Re-stamp.
python3 "$fixups/zed-ipc-channel-illumos.py" "$PWD/vendor"
python3 "$fixups/restamp-checksum.py" "vendor/ipc-channel"

mkdir -p .cargo
cp vendor/.cargo-config.toml .cargo/config.toml
grep -q 'directory = "vendor"' .cargo/config.toml || { echo "FATAL: cargo vendor config" >&2; exit 1; }

# yeslogic-fontconfig-sys probes fontconfig via pkg-config; cargo's cross detection (TARGET set)
# otherwise refuses to run it.  host == target here, so allow it, and point pkg-config at the
# store fontconfig.
export PKG_CONFIG_PATH="${PCD#:}" PKG_CONFIG_LIBDIR="${PCD#:}"
export PKG_CONFIG_ALLOW_CROSS=1

# --- build the zed binary -------------------------------------------------------------------
J=${NIX_BUILD_CORES:-0}
[ "$J" -gt 0 ] 2>/dev/null || J=16
# Only the zed binary (the editor).  gpui_platform is Wayland-only (x11 feature dropped in
# zed-src-fixup.py); the collab call transport is the no-webrtc mock path on illumos.
cargo build --release --offline --locked -j "$J" -p zed --bin zed
T=target/release

# zed opens a GL/Vulkan context only when it creates a window; `zed --version` (served by the cli
# wrapper logic compiled into the binary) does not.  wgpu-hal dlopens libvulkan.so.1 (the loader)
# and Mesa's libEGL by bare soname at window-creation time, so the GUI wrapper prepends the loader
# and Mesa lib dirs to LD_LIBRARY_PATH and names the Mesa + loader Vulkan ICD search path, exactly
# as cosmic-term-wgpu runs.  --version never reaches that path, so it runs unwrapped too, but the
# wrapper is harmless for it.
mkdir -p "$out/bin" "$out/libexec"
cp "$T/zed" "$out/libexec/zed"
{
  echo "#!$runtimeBash"
  echo "LD_LIBRARY_PATH=$vulkanLoaderLib:$mesaLib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}; export LD_LIBRARY_PATH"
  echo "VK_ICD_FILENAMES=\${VK_ICD_FILENAMES:-$vkIcd}; export VK_ICD_FILENAMES"
  echo ": \"\${WAYLAND_DISPLAY:=wayland-0}\""
  echo "exec -a \"\$0\" $out/libexec/zed \"\$@\""
} >"$out/bin/zed"
chmod +x "$out/bin/zed"

# --- data files: the desktop entry + icon ---------------------------------------------------
if [ -f crates/zed/resources/zed.desktop.in ]; then
  sed -e "s|@APP_NAME@|Zed|g" -e "s|@APP_CLI@|zed|g" -e "s|@APP_ID@|dev.zed.Zed|g" -e "s|@APP_ARGS@||g" \
    crates/zed/resources/zed.desktop.in > "$W/zed.desktop" 2>/dev/null || true
  [ -s "$W/zed.desktop" ] && install -Dm0644 "$W/zed.desktop" "$out/share/applications/dev.zed.Zed.desktop"
fi
for icon in crates/zed/resources/app-icon.png crates/zed/resources/app-icon@2x.png; do
  [ -f "$icon" ] && install -Dm0644 "$icon" "$out/share/icons/hicolor/512x512/apps/dev.zed.Zed.png" && break
done

# --- the closure gate (every ELF resolves inside /nix/store) --------------------------------
cd "$W"
: >fail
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
  (unset LD_LIBRARY_PATH; ldd "$f") 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}' >>fail
done <files
for x in "$gate" "$gcc/" "$rust/"; do grep -rlF "$x" "$debug" 2>/dev/null | sed "s|\$| names $x (debug info must be compressed)|" >>fail; done
if [ -s fail ]; then
  echo "FATAL: closure gate failed:" >&2
  head -40 fail >&2
  exit 1
fi
echo "=== $name: every ELF resolves inside /nix/store ===" >&2

# --- run check: zed --system-specs reaches main and prints the version ----------------------
# zed 1.25.3's CLI has no --version flag; --system-specs is the equivalent non-GUI probe: it runs
# main, prints "Zed: v1.25.3+..." and the OS, and exits 0 without opening a display.  LD_BIND_NOW
# binds every symbol at startup, so a missing symbol fails HERE.
runok() {
  local o="$W/solnix-check/zed-version.txt" rc=0
  mkdir -p "$W/solnix-check"
  (cd "$W"; unset WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS
    export XDG_RUNTIME_DIR="$W/home" LD_BIND_NOW=1 HOME="$W/home"
    # The sandbox runs as root; Zed refuses to start as root (util::fail_if_running_as_root) unless
    # ZED_ALLOW_ROOT is set.  --system-specs opens no user profile, so allow it for the probe.
    export ZED_ALLOW_ROOT=true
    exec /usr/bin/ctrun -l child -o noorphan /usr/bin/bash -c 'timeout 30 "$@" </dev/null; echo $? > "$0"' \
      "$o.rc" "$out/bin/zed" --system-specs) >"$o" 2>&1 || rc=$?
  [ -s "$o.rc" ] && rc=$(cat "$o.rc")
  echo "rc=$rc" >>"$o"
  if grep -Eq 'ld\.so\.1: .*fatal|relocation error|symbol not found' "$o"; then
    echo "FATAL: zed --system-specs ld.so error (rc=$rc):" >&2; head -20 "$o" >&2; exit 1
  fi
  echo "run check zed --system-specs: rc=$rc: $(head -c 200 "$o" | tr '\n' ' ')" >&2
  [ "$rc" = 0 ] || { echo "FATAL: zed --system-specs did not exit 0 (rc=$rc)" >&2; head -20 "$o" >&2; exit 1; }
  grep -Eq '[0-9]+\.[0-9]+\.[0-9]+' "$o" || { echo "FATAL: zed --system-specs printed no version" >&2; exit 1; }
}
runok
echo "=== $name: zed --system-specs runs ===" >&2
