set -eu
# builder for aarch64/gcc-src.nix (see its header). LP64 only: everything lives in lib/.
export PATH="$tools"
/usr/bin/bash "$pathGate"
# Fixed build dir keyed on $buildKey (repro2 fix 3, as ../gcc-src.nix): the compiler names it, and --check builds at a scratch out.
W=/var/tmp/gccsrc-$buildKey
rm -rf "$W"; mkdir -m 700 "$W"; trap 'cd /; rm -rf "$W"' EXIT; cd "$W"
# Deterministic archives (NixOS binutils --enable-deterministic-archives; wave3 gcc-detar, as ../gcc-src.nix): GNU ar/ranlib
# stamp the armap and members with the build time, and cc1's executable_checksum is an md5 over those archives.
mkdir "$W/detbin"
{ echo "#!$bash/bin/bash"; cat <<'EOS'; } > "$W/detbin/ar"
a=(); k=0
while [ $# -gt 0 ]; do
  case "$1" in
    --plugin|--target|--output) a+=("$1" "$2"); shift 2; continue;;
    --*|-V|-h) a+=("$1");;
    *) if [ $k = 0 ]; then k=1; case "$1" in *[rqs]*) a+=("$1"D);; *) a+=("$1");; esac; else a+=("$1"); fi;;
  esac; shift
done
exec /usr/gnu/bin/ar "${a[@]}"
EOS
printf '#!%s\nexec /usr/gnu/bin/ranlib -D "$@"\n' "$bash/bin/bash" > "$W/detbin/ranlib"
chmod +x "$W/detbin/ar" "$W/detbin/ranlib"; export PATH="$W/detbin:$PATH"
tar xf "$gccSrc"; cd "gcc-$rev"
# gengtype-lex.cc, made from this tree's gengtype-lex.l by the boot flex (./default.nix gengtypeLex), then gcc_update --touch
# dates every generated file after its source, as maintainer-scripts/gcc_release does for a release tarball: make then runs
# neither flex nor autoconf, automake or autogen (none is on PATH).
cp "$gengtypeLex" gcc/gengtype-lex.cc; chmod u+w gcc/gengtype-lex.cc
"$bash/bin/bash" contrib/gcc_update --silent --touch >&2
[ gcc/gengtype-lex.cc -nt gcc/gengtype-lex.l ] || { echo "FATAL: gengtype-lex.cc not newer than gengtype-lex.l" >&2; exit 1; }
tar xf "$gmpSrc"; mv gmp-6.3.0 gmp
tar xf "$mpfrSrc"; mv mpfr-4.2.1 mpfr
tar xf "$mpcSrc"; mv mpc-1.3.1 mpc
mkdir ../b; cd ../b
export CC="$stage0/bin/gcc" CXX="$stage0/bin/g++" CONFIG_SHELL="$bash/bin/bash" M4="$m4"
export LDFLAGS="-static-libstdc++ -static-libgcc" CFLAGS="-O2" CXXFLAGS="-O2"
export CFLAGS_FOR_TARGET="$tflags" CXXFLAGS_FOR_TARGET="$tflags"
# The configure answers that come from the build host are pinned, as ../gcc15-src.nix does: libstdc++'s "checking for working iconv"
# runs a conversion through the host's /usr/lib/iconv modules.  gcc's top-level Makefile runs each target library's configure with
# CONFIG_SITE=no-such-file, so the same answers also go into the environment, which reaches every configure.
export CONFIG_SITE="$configSite"
set -a; . "$configSite"; set +a
T=aarch64-unknown-solaris2.11
../gcc-$rev/configure --build=$T --host=$T --target=$T --prefix="$out" \
  --with-sysroot="$gate" --with-native-system-header-dir=/usr/include \
  --enable-languages=c,c++ --disable-bootstrap --disable-multilib --with-abi=lp64 \
  --with-gnu-as --with-as=/usr/bin/gas --without-gnu-ld --with-ld="$ldBin" \
  --enable-shared --enable-__cxa_atexit --enable-initfini-array --enable-c99 \
  --without-zstd --disable-nls --disable-decimal-float --disable-libquadmath \
  --disable-libsanitizer --disable-libgomp --disable-libitm --disable-libvtv \
  --with-pkgversion="solnix $version" >&2
# target-lib configure probes run xgcc-linked programs that NEED the new libgcc_s.
export LD_LIBRARY_PATH="$W/b/gcc" LD_LIBRARY_PATH_64="$W/b/gcc"
gmake -j"$(/usr/sbin/psrinfo | wc -l)" >&2
gmake install >&2
unset LD_LIBRARY_PATH LD_LIBRARY_PATH_64
# install-tools (fixincl + mkheaders) bakes configure's sed, the host /usr/gnu/bin/sed: a host path in the out
# (infra B13).  nixpkgs deletes install-tools (gcc/common/builder.nix), as ../gcc-src.nix does.
for d in "$out"/libexec/gcc/*/*/install-tools "$out"/lib/gcc/*/*/install-tools; do [ ! -e "$d" ] || find "$d" -depth -delete; done
# lib output: the runtime libraries only, RUNPATH = itself + store libc, debug stripped
# (DWARF names the sysroot = the whole gate proto, as measured on x86).
mkdir -p "$lib/lib"
for f in "$out"/lib/libstdc++.so* "$out"/lib/libgcc_s.so* "$out"/lib/libatomic.so*; do
  case "$f" in *.py) continue;; esac; cp -P "$f" "$lib/lib/"
done
for f in "$lib"/lib/*; do
  [ -f "$f" ] && [ ! -L "$f" ] || continue
  # elfedit BEFORE gstrip: GNU strip 2.43.1 zeroes .SUNW_ldynsym sh_link on aarch64 and illumos
  # elfedit then segfaults (measured on libstdc++.so.6.0.33).
  chmod u+w "$f"; /usr/bin/elfedit -e "dyn:runpath $lib/lib:$libcDir" "$f"; /usr/bin/gstrip --strip-debug "$f"
  if grep -q "$gate" "$f"; then echo "FATAL: $f still names the gate proto" >&2; exit 1; fi
done
[ -e "$lib/lib/libstdc++.so.6" ] && [ -e "$lib/lib/libgcc_s.so.1" ] || { echo "FATAL: runtime libs missing" >&2; exit 1; }
# Symbol versioning: each runtime library defines at least the versions the served seed gcc's does (GLIBCXX_3.4.*, CXXABI_*,
# LIBATOMIC_1.*, GCC_*).  libstdc++'s configure turns versioning off when it finds no GNU c++filt, and still succeeds, so a
# PATH without one would ship a libstdc++.so.6 with no GLIBCXX versions; every C++ binary built against the seed's would then
# fail to load it.
verdefs() { /usr/bin/elfdump -v "$1" | awk '/^Version Definition Section/ {d = 1; next} /^Version Needed Section/ {d = 0}
  d && $1 ~ /^\[[0-9]+\]$/ && $0 !~ /BASE/ {print $2}' | LC_ALL=C sort; }
for f in libstdc++.so.6 libatomic.so.1 libgcc_s.so.1; do
  verdefs "$seedLib/lib/$f" > "$W/vd.seed"; verdefs "$lib/lib/$f" > "$W/vd.new"
  [ -s "$W/vd.seed" ] || { echo "FATAL: no version definitions in the seed's $f" >&2; exit 1; }
  miss=$(LC_ALL=C comm -23 "$W/vd.seed" "$W/vd.new" | tr '\n' ' ')
  [ -z "$miss" ] || { echo "FATAL: $f lacks the seed's version definitions: $miss" >&2; exit 1; }
  echo "=== $f: $(wc -l < "$W/vd.new") version definitions, the seed's $(wc -l < "$W/vd.seed") all present ===" >&2
done
# the drivers (bin/gcc, cpp, ...) NEED libkstat.so.1, which the libc slice lacks: a copy in $out/lib, already first on their RUNPATH
# (x86 uses libc-extra for this; without it ldd took the host /lib/libkstat, publish gate dixa4 2026-10-31). It NEEDs libc only.
cp "$gate/lib/libkstat.so.1" "$out/lib/"; chmod u+w "$out/lib/libkstat.so.1"
# every other ELF in $out: a store RUNPATH, never stage0's (the seed gcc wrapper's -R to the seed gcc.lib).
find "$out" -type f | while read -r f; do
  [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] || continue
  /usr/bin/elfdump -d "$f" 2>/dev/null | grep -q NEEDED || continue
  chmod u+w "$f"; /usr/bin/elfedit -e "dyn:runpath $out/lib:$libcDir" "$f"
done
# stage0's store paths are dead text in the out: the old RUNPATH strings elfedit leaves in .dynstr, and the DWARF of the
# compiler binaries (stage0's C++ headers, its static libstdc++). Nix's scan would make the seed gcc and its lib a runtime
# reference. Overwrite the hashes in place, same length (nixpkgs' remove-references-to; ../gcc15-src.nix does the same).
s0gcc=$(sed -n 's|^exec \([^ ]*\)/bin/gcc .*|\1|p' "$stage0/bin/gcc")
s0lib=$(sed -n 's|.*-Wl,-R,\([^ ]*\)/lib .*|\1|p' "$stage0/bin/gcc")
[ -n "$s0gcc" ] && [ -n "$s0lib" ] || { echo "FATAL: no gcc or gcc.lib in $stage0/bin/gcc" >&2; exit 1; }
for h in "$(basename "$s0gcc" | cut -c1-32)" "$(basename "$s0lib" | cut -c1-32)"; do
  grep -rlaF "$h" "$out" "$lib" | while read -r f; do chmod u+w "$f"; LC_ALL=C sed -i "s/$h/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" "$f"; done
  ! grep -rlaF "$h" "$out" "$lib" >/dev/null || { echo "FATAL: $out/$lib still names stage0 ($h)" >&2; exit 1; }
done
# every shipped archive's armap without a date; cc1/cc1plus executable_checksum = md5(name-buildKey) (../gcc-src.nix says why)
find "$out" "$lib" -name '*.a' -type f | while read -r f; do chmod u+w "$f"; /usr/gnu/bin/ranlib -D "$f"; done
for f in "$out"/libexec/gcc/*/*/cc1 "$out"/libexec/gcc/*/*/cc1plus; do
  [ -f "$f" ] || continue
  sym=$(/usr/bin/nm -x "$f" | awk -F'|' '{gsub(/ /, "", $NF)} $NF == "executable_checksum" {print $2, $3, $7}')
  set -- $sym; [ "$(($2))" = 16 ] || { echo "FATAL: $f executable_checksum: [$sym]" >&2; exit 1; }
  read -r sn sa so < <(/usr/bin/elfdump -c "$f" | awk -v i="$(($3))" '$1 == "Section" {x = ($2 == "Header[" i "]:"); n = $4} x && /sh_addr:/ {a = $2} x && /sh_offset:/ {print n, a, $2; exit}')
  [ "$sn" = .rodata ] || { echo "FATAL: $f executable_checksum in [$sn], expected .rodata" >&2; exit 1; }
  h=$(printf '%s' "gcc-$version-$buildKey" | /usr/bin/digest -a md5)
  e=""; i=0; while [ $i -lt 32 ]; do e="$e$(printf '\\%03o' "0x${h:$i:2}")"; i=$((i + 2)); done
  chmod u+w "$f"; printf "$e" | dd of="$f" bs=1 seek=$(($1 - sa + so)) conv=notrunc 2>/dev/null
  [ "$(dd if="$f" bs=1 skip=$(($1 - sa + so)) count=16 2>/dev/null | od -An -tx1 | tr -d ' \n')" = "$h" ] || { echo "FATAL: $f checksum write" >&2; exit 1; }
done
# DT_CHECKSUM -> 0 in both outputs (repro2 fix 4; ./zero-checksum.sh, the aarch64 dd copy)
: > "$W/zc"; "$bash/bin/bash" "$zeroChecksum" "$out" "$W/zc"; "$bash/bin/bash" "$zeroChecksum" "$lib" "$W/zc"
[ ! -s "$W/zc" ] || { cat "$W/zc" >&2; exit 1; }
bad=$(for f in "$lib"/lib/libstdc++.so.6 "$lib"/lib/libgcc_s.so.1; do
  /usr/bin/ldd "$f" 2>&1 | awk -v f="$f" '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}'
done)
[ -z "$bad" ] || { echo "FATAL: runtime libs leave the store:" >&2; echo "$bad" >&2; exit 1; }
nglob=$(objdump -d --no-show-raw-insn "$lib/lib/libstdc++.so.6" | grep -c 'errno@SUNW' || true)
echo "=== libstdc++ global-errno references: $nglob ===" >&2
[ "$nglob" -le 4 ] || { echo "FATAL: libstdc++ uses the GLOBAL errno ($nglob refs)" >&2; exit 1; }
echo "=== gcc-$version (aarch64): lib output resolves inside /nix/store ===" >&2
