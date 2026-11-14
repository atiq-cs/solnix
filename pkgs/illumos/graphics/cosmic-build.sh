#!/usr/bin/bash
# cosmic-build.sh -- builder for graphics/cosmic.nix cargoApp: offline cargo build of a COSMIC
# rust program with rust199 + the from-source gcc, store RUNPATH baked at link time, then the
# mk-src-pkg closure gate (no global errno, no gate/gcc path, ldd resolves inside /nix/store).
set -eu
# Store tools first (NixOS stdenv: PATH is store paths), so a solnix host with no /usr/gnu, no host python3,
# no host timeout/grep builds this. /usr/bin stays last for the illumos base binaries the gate uses by absolute
# path anyway (elfdump, gstrip, ldd, od). cargo.nix's twin enforces a strict store-only path-gate; the COSMIC
# builder keeps the illumos base on PATH because its closure gate (below) is the real check, not the PATH shape.
export PATH="$tools/bin:$python3/bin:$world/bin"
# FIXED build dir, not $NIX_BUILD_TOP (the daemon's build-dir: /tmp on OI, /var/tmp/big on a build host): ld records the
# link output's path in .SUNW_ldynsym, and rustc the vendored crates' paths (136x in ripgrep), so the NAR named the
# host (measured, repro2). Keyed on $buildKey (eval-time, 1:1 with the drv; mk-src-pkg.nix says why it is safe).
W=/var/tmp/cargo-$buildKey; rm -rf "$W"; mkdir -m 700 "$W"; trap 'cd /; rm -rf "$W"' EXIT; cd "$W"
RP=""; PCD=""
for d in $libDirs; do
  [ -d "$d/lib/amd64" ] && RP="$RP:$d/lib/amd64"
  for s in lib/amd64/pkgconfig share/pkgconfig; do [ -d "$d/$s" ] && PCD="$PCD:$d/$s"; done
done
RP="$out/lib:${RP#:}:$gccLibDir/amd64"
# -L every store lib dir: some -sys crates link a bare -lfoo without pkg-config
# (pixman-sys, xkbcommon), and the cc's sysroot is the gate proto, so no host lib dir is searched.
LD="-L$out/lib"; for d in $(echo "$RP" | tr ':' ' '); do LD="$LD -L$d"; done
mkdir -p w home "$out/lib"
# A link naming -lclang is a bindgen build script (pam-sys: cosmic-greeter only; $libclang is set for it alone).
# A store libclang (llvmPackages.clang) is a store build tool: the store runtime, as every link here, plus its lib
# dir. The OI host's /usr/clang/21 (the seed instance, no store LLVM) links against the HOST runtime only: with the
# store RUNPATH it loaded the store libc AND libclang's host libc (pldd), and aborted in _thrp_exit on clang's parse thread.
case "${libclang:-}" in
  "") clangLink="" ;;
  /nix/store/*) clangLink="exec $gcc/bin/gcc -m64 -D_TS_ERRNO $LD -Wl,-R,$RP:$libclang/lib \"\$@\" -g0" ;;
  *) clangLink='exec '"$gcc"'/bin/gcc -m64 "$@" -L'"$libclang"'/lib -L/usr/lib/amd64 -Wl,-R,'"$libclang"'/lib:/usr/gcc/14/lib/amd64:/usr/lib/amd64 -g0' ;;
esac
{ echo "#!$tools/bin/bash"
  [ -z "$clangLink" ] || echo 'case " $* " in *" -lclang "*) '"$clangLink"' ;; esac'
  echo "exec $gcc/bin/gcc -m64 -D_TS_ERRNO $LD -Wl,-R,$RP \"\$@\" -g0"; } > w/cc
chmod +x w/cc
export PATH="$W/w:$rust/bin:$PATH" HOME="$W/home" CARGO_HOME="$W/home/.cargo"
export RUSTFLAGS="--remap-path-prefix=$W=/build"
# SOURCE_DATE_EPOCH (NixOS stdenv sets it for every build): libcosmic's localize module is #[derive(RustEmbed)], and rust-embed embeds each
# asset's mtime without it. That changed the module's hash, so every promoted local got a new .llvm.<n> suffix (wave5 LLVM-SUFFIX.md: 4/4 DIFFERS -> 4/4 SAME).
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-315532800}
export CC=$W/w/cc CC_x86_64_unknown_illumos=$W/w/cc CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=$W/w/cc
cp -RP "$src/tree" srctree; find srctree ! -type l -exec chmod u+w {} +; cd srctree   # unpacked by Nix (builtin:unpack-channel renames the top dir to tree/; no host tar/gzcat)
cp -r "$vendor" vendor; chmod -R u+w vendor
cmp -s Cargo.lock vendor/.Cargo.lock || { echo "FATAL: vendor FOD is for another Cargo.lock" >&2; exit 1; }
bash "$fixups/cosmic-comp-vendor-fixup.sh" "$PWD/vendor"
if [ -n "$stubsSh" ]; then
  CC=$W/w/cc bash "$stubsSh" vendor "$out/lib"   # link-only STUB libudev/libinput (see the script)
  PCD="$out/lib/pkgconfig:${PCD#:}"
fi
export PKG_CONFIG_PATH="${PCD#:}" PKG_CONFIG_LIBDIR="${PCD#:}"
# gettext-sys: the illumos libintl (a libc filter) instead of its bundled gettext 0.26 build.
export GETTEXT_DIR="$gate" GETTEXT_LIB_DIR="$gate/usr/lib/amd64" GETTEXT_INCLUDE_DIR="$gate/usr/include"
# bindgen (pam-sys): libclang parses the gate's headers. --sysroot too for the store clang, so the host /usr/include
# (absent on a solnix host, OI's on the bhost) is never searched.
case "${libclang:-}" in
  "") ;;
  /nix/store/*) export LIBCLANG_PATH="$libclang/lib" BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$gate -I$gate/usr/include" ;;
  *) export LIBCLANG_PATH="$libclang/lib" BINDGEN_EXTRA_CLANG_ARGS="-I$gate/usr/include" ;;
esac
mkdir -p .cargo; cp vendor/.cargo-config.toml .cargo/config.toml
if [ -n "$appFixups" ]; then  # the shell/apps (cosmicApp); cosmic-comp and cosmic-term keep their own
  [ -d vendor/libcosmic ] && python3 "$fixups/cosmic-widen-linux.py" vendor libcosmic 'iced?' 'iced_core?' 'iced_runtime?' 'iced_winit?' 'iced_widget?'
  python3 "$fixups/cosmic-apps-src-fixup.py" "$appFixups" "$PWD"
fi
eval "$prep"
# --offline, not --frozen: dropping softbuffer/kms prunes drm from the lock graph (no fetch is possible).
J=${NIX_BUILD_CORES:-0}; [ "$J" -gt 0 ] 2>/dev/null || J=16   # cores=0 (nix and solnix default: all) -> cargo rejects -j 0
cargo build --release --offline --no-default-features ${features:+--features "$features"} $cargoArgs -j "$J"
T=${CARGO_TARGET_DIR:-target}/release
mkdir -p "$out/bin"
for b in $bins; do
  if [ -n "$wrap" ]; then  # makeWrapper --set-default analog: env defaults, then the real binary
    mkdir -p "$out/libexec"; cp "$T/$b" "$out/libexec/$b"
    { echo "#!$runtimeBash"; for kv in $wrap; do echo ": \"\${${kv%%=*}:=${kv#*=}}\"; export ${kv%%=*}"; done
      echo "exec -a \"\$0\" $out/libexec/$b \"\$@\""; } > "$out/bin/$b"; chmod +x "$out/bin/$b"
  else cp "$T/$b" "$out/bin/"; fi
done
. "$fixups/cosmic-data.sh"; eval "$install"   # data files (desktop entries, schemas, icons), in the source dir
cd "$W"
: > fail
bash "$zeroChecksum" "$out" fail   # DT_CHECKSUM -> 0 (zero-checksum.sh says why)
bash "$tsErrnoGate" "$out" 2>> fail || echo "ts-errno gate failed" >> fail
find "$out" -type f > files
while read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
  chmod u+w "$f"; gstrip --strip-debug "$f"   # gstrip from $tools/bin (store binutils); a clean solnix host has no /usr/bin/gstrip
  for x in "$gate" "$gcc/"; do grep -q "$x" "$f" && echo "$f names $x" >> fail; done
  elfdump -d "$f" 2>/dev/null | grep -q NEEDED || continue
  for e in $(elfdump -d "$f" | awk '$2=="RUNPATH"||$2=="RPATH"{print $4}' | tr ':' ' '); do
    case "$e" in /nix/store/*|'$ORIGIN'*) ;; *) echo "$f RUNPATH $e" >> fail;; esac
  done
  (unset LD_LIBRARY_PATH; ldd -r "$f") 2>&1 | awk -v f="$f" '/symbol not found/ {print f": "$0}' >> fail
  (unset LD_LIBRARY_PATH; ldd "$f") 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}' >> fail
done < files
if [ -s fail ]; then echo "FATAL: closure gate failed:" >&2; head -40 fail >&2; exit 1; fi
echo "=== $name: every ELF resolves inside /nix/store ===" >&2
# Run check: every program starts with all symbols bound (LD_BIND_NOW: a STUB or a missing
# symbol fails here, not at first use) and reaches main. No compositor or bus here, so an
# error exit is expected for GUI programs; a runtime-linker error or a signal death fails.
# runok <bin> <args..>: one run; its output goes to the build log, not $out (tracing timestamps made the NAR differ, wave3 gate 4a).
runok() {
  local b=$1 rc=0 o="$W/solnix-check/$1.txt"; shift; mkdir -p "$W/solnix-check"
  (cd "$W"; unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS DISPLAY; export XDG_RUNTIME_DIR="$W/home" LD_BIND_NOW=1
    # its own process contract (ctrun -o noorphan): a daemon it forks (cosmic-files, cosmic-edit: fork::daemon, setsid,
    # so a process-group kill misses it) dies with the check instead of writing into $W while the EXIT trap removes it
    # ("File exists", 11-11 and 11-14). ctrun reports any signal death as 123, so the status comes from inside, in a file.
    exec /usr/bin/ctrun -l child -o noorphan /usr/bin/bash -c 'timeout 20 "$@" < /dev/null; echo $? > "$0"' "$o.rc" "$out/bin/$b" "$@" < /dev/null) > "$o" 2>&1 || rc=$?
  [ -s "$o.rc" ] && rc=$(cat "$o.rc")
  echo "rc=$rc" >> "$o"
  # ld.so.1 fatal errors end in SIGKILL (137); a hang is timeout's 124 (still running = it started).
  # The one accepted signal: SIGABRT (134) from a panic=abort profile whose panic is "no display"
  # (iced_winit: no WAYLAND_DISPLAY here), i.e. main ran with every symbol bound.
  local nodisp='neither WAYLAND_DISPLAY nor WAYLAND_SOCKET nor DISPLAY is set'
  if [ $rc -eq 134 ] && grep -q "$nodisp" "$o"; then rc=0; fi
  if grep -Eq 'ld\.so\.1: .*fatal|relocation error|symbol not found' "$o" || { [ $rc -ge 128 ]; }; then
    echo "FATAL: run check $b $* (rc=$rc):" >&2; head -20 "$o" >&2; exit 1; fi
  echo "run check $b $*: rc=$rc: $(head -c 200 "$o" | tr '\n' ' ')" >&2
}
eval "${check:-for b in $bins; do runok \$b --help; done}"
