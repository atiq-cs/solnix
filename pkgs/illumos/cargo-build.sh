#!/usr/bin/bash
# cargo-build.sh -- builder for cargo.nix cargoPkg: offline cargo build on rust199 + the
# from-source gcc (graphics/cosmic-build.sh, minus the COSMIC fixups), then the mk-src-pkg
# closure gate (no global errno, no gate/gcc path in an ELF, ldd resolves inside /nix/store).
set -eu
export PATH="$tools/bin:$python3/bin:$world/bin:$world/usr/bin:$world/sbin:$world/usr/sbin"   # store tools only (NixOS stdenv): no /usr/gnu, no host /usr/bin
/usr/bin/bash "$pathGate"; . "$illumosBin"
# FIXED build dir, not $NIX_BUILD_TOP (the daemon's build-dir: /tmp on OI, /var/tmp/big on a build host): ld records the
# link output's path in .SUNW_ldynsym, and rustc the vendored crates' paths (136x in ripgrep), so the NAR named the
# host (measured, repro2). Keyed on $buildKey (eval-time, 1:1 with the drv; mk-src-pkg.nix says why it is safe).
W=/var/tmp/cargo-$buildKey; rm -rf "$W"; mkdir -m 700 "$W"; trap 'cd /; rm -rf "$W"' EXIT; cd "$W"
RP=""; PCD=""; CI=""
for d in $libDirs; do
  [ -d "$d/lib/amd64" ] && RP="$RP:$d/lib/amd64"
  [ -d "$d/include" ] && CI="$CI -I$d/include"
  for s in lib/amd64/pkgconfig share/pkgconfig; do [ -d "$d/$s" ] && PCD="$PCD:$d/$s"; done
done
RP="${RP#:}:$gccLibDir/amd64"
LD=""; for d in $(echo "$RP" | tr ':' ' '); do LD="$LD -L$d"; done
mkdir -p w home
# -g: the C of -sys crates gets DWARF too (split into $debug below); -std=gnu17 for C (GCC 15's C23 default, mk-src-pkg.nix)
# DBGMAP: as mk-src-pkg.nix (no build-only store path in DWARF; compression alone does not hide it)
DBGMAP="-ffile-prefix-map=$W=/build -Wa,--debug-prefix-map=$W=/build -fdebug-prefix-map=$gcc=/build/gcc -fdebug-prefix-map=$gate=/build/sysroot"
printf '#!/usr/bin/bash\nexec %s/bin/gcc -m64 -std=gnu17 -g %s -D_TS_ERRNO %s %s -Wl,-R,%s "$@"\n' "$gcc" "$DBGMAP" "$CI" "$LD" "$RP" > w/cc
printf '#!/usr/bin/bash\nexec %s/bin/g++ -m64 -g %s -D_TS_ERRNO %s %s -Wl,-R,%s "$@"\n' "$gcc" "$DBGMAP" "$CI" "$LD" "$RP" > w/c++
chmod +x w/cc w/c++
export PATH="$W/w:$rust/bin:$PATH" HOME="$W/home" CARGO_HOME="$W/home/.cargo"
export RUSTFLAGS="--remap-path-prefix=$W=/build --remap-path-prefix=$rust=/build/rust"
# debug info kept for $debug (NixOS separateDebugInfo for Rust: -g -C strip=none). Since Rust 1.77 the release profile strips
# debuginfo when debug is off, so both are set; cargo's env profile overrides beat Cargo.toml's [profile.release].
export CARGO_PROFILE_RELEASE_DEBUG=2 CARGO_PROFILE_RELEASE_STRIP=none
# as NixOS stdenv: build.rs crates (shadow-rs, built, vergen) and C deps stamp the clock otherwise (gping build_time, measured the OI build host vs a build host)
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-315532800}
export CC=$W/w/cc CXX=$W/w/c++ CC_x86_64_unknown_illumos=$W/w/cc CXX_x86_64_unknown_illumos=$W/w/c++
export CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=$W/w/cc
export PKG_CONFIG_PATH="${PCD#:}" PKG_CONFIG_LIBDIR="${PCD#:}"
# unpack into its own dir: $W also holds w/ and home/, so `ls -d */ | head -1` there can pick
# home/ (ripgrep/sd: "vendor FOD is for another Cargo.lock", measured).
mkdir -p "$W/src"; cp -RP "$src/$srcSub" "$W/src/s"; find "$W/src/s" ! -type l -exec chmod u+w {} +; cd "$W/src/s"   # cargo.nix srcTree: $srcSub is tree (unpacked by Nix) or . (a path source)
# into its own dir: some crates commit a vendor/ of their own (atuin: bash-preexec), and
# `cp -r $vendor vendor` would then nest the FOD inside it (measured).
V=.nix-cargo-vendor; cp -a "$vendor" $V; find $V ! -type l -exec chmod u+w {} +
cmp -s Cargo.lock $V/.Cargo.lock || { echo "FATAL: vendor FOD is for another Cargo.lock" >&2; exit 1; }
mkdir -p .cargo; sed 's|directory = "vendor"|directory = "'"$PWD/$V"'"|' $V/.cargo-config.toml > .cargo/config.toml
grep -q "$V" .cargo/config.toml || { echo "FATAL: cargo vendor config" >&2; exit 1; }
J=${NIX_BUILD_CORES:-0}; [ "$J" -gt 0 ] 2>/dev/null || J=16   # cores=0 (nix: all) -> cargo rejects -j 0
eval "$env"
# vfix <crate> <file> <python-literal-old> <python-literal-new>: edit a vendored crate, FAIL if the
# anchor is gone, re-stamp its .cargo-checksum.json (cosmic-comp-vendor-fixup.sh's edit()).
vfix() {
  "$python3/bin/python3" - "$V/$1/$2" "$3" "$4" <<'PY'
import sys, ast
p, o, n = sys.argv[1], ast.literal_eval(sys.argv[2]), ast.literal_eval(sys.argv[3])
s = open(p).read()
if o not in s: sys.exit("FATAL: anchor not found in %s: %r" % (p, o[:80]))
open(p, "w").write(s.replace(o, n))
PY
  new=$(digest -a sha256 "$V/$1/$2")
  sed -i "s|\"$2\":\"[0-9a-f]\{64\}\"|\"$2\":\"$new\"|" "$V/$1/.cargo-checksum.json"
}
eval "$prep"
cargo build --release --offline --locked ${pkg:+-p "$pkg"} ${noDefault:+--no-default-features} \
  ${features:+--features "$features"} -j "$J"
mkdir -p "$out/bin"
# fsync before cp: see go-build.sh (an unpatched ZFS reads a just-written file as a hole, 0009)
for b in $bins; do "$python3/bin/python3" -c 'import os,sys; fd = os.open(sys.argv[1], os.O_RDONLY); os.fsync(fd); os.close(fd)' "target/release/$b"; cp "target/release/$b" "$out/bin/"; done
eval "$man"
cd "$W"
: > fail
/usr/bin/bash "$splitDebug" "$out" "$debug" "$buildKey" "$tools/bin" fail   # DWARF -> $debug by build-id, then gstrip
/usr/bin/bash "$zeroChecksum" "$out" fail   # DT_CHECKSUM -> 0 (zero-checksum.sh says why)
/usr/bin/bash "$tsErrnoGate" "$out" 2>> fail || echo "ts-errno gate failed" >> fail
find "$out" -type f > files
while read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
  for x in "$gate" "$gcc/"; do grep -q "$x" "$f" && echo "$f names $x" >> fail; done
  elfdump -d "$f" 2>/dev/null | grep -q NEEDED || continue
  for e in $(elfdump -d "$f" | awk '$2=="RUNPATH"||$2=="RPATH"{print $4}' | tr ':' ' '); do
    case "$e" in /nix/store/*|'$ORIGIN'*) ;; *) echo "$f RUNPATH $e" >> fail;; esac
  done
  (unset LD_LIBRARY_PATH; ldd "$f") 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}' >> fail
done < files
# an uncompressed .debug would name the gate proto and the compiler: $debug may name neither
for x in "$gate" "$gcc/" "$rust/"; do grep -rlF "$x" "$debug" 2>/dev/null | sed "s|\$| names $x (debug info must be compressed)|" >> fail; done
if [ -s fail ]; then echo "FATAL: closure gate failed:" >&2; head -40 fail >&2; exit 1; fi
echo "=== $name: every ELF resolves inside /nix/store ===" >&2
eval "$check"
echo "=== $name: check passed ===" >&2
