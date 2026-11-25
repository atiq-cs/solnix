#!/bin/bash
# localbase.sh: FreeBSD's port points at /usr/local (LOCALBASE) for rustc, bindgen, rustfmt and llvm; on solnix
# those live in /nix/store.  Build a LOCALBASE symlink farm at $LB and substitute the placeholders FreeBSD's
# Makefile REINPLACEs (pre-configure), plus the two literal /usr/local paths the build needs.  Idempotent.
set -eu
S=${S:-/var/tmp/chr2/src}; LB=${LB:-/var/tmp/chr3/lb}; C3=${C3:-/var/tmp/chr3}
# The store tools: the build host's pins by default; the Nix package (../package.nix) sets every one.
# The rust with rustc-dev (crubit links rustc_driver; it must be the rustc that builds the crates).
RUST=${RUST:-/nix/store/d4j77srsj839ghdwq0q671kllycp2j2b-rust-1.99.1}
CLANG=${CLANG:-/nix/store/slbvh22gy66wp5axx62yyzlzm7vwil1j-clang-23.1.4}
LLVM=${LLVM:-/nix/store/fv35hfjn7sdl0vr9p2d2yrbvaxanxngw-llvm-23.1.4}
BINDGEN=${BINDGEN:-/nix/store/m2blglpnsq8fax7wpg7mikp9d4w23q6r-bindgen-cli-0.72.1}
NODE=${NODE:-/nix/store/p6zjyxram3vfk7dylj6nspw4nw5kz28z-nodejs-24.18.0}
EVDEV=${EVDEV:-/nix/store/hnz3mmp893vbhpfz5ff9yz23avwcws37-solnix-evdev-headers}
GN=${GN:-/nix/store/l1zv3r40pn1qg3sxq4izmzx0ak5w71li-gn-0-unstable-2026-10-08}
GPERF=${GPERF:-/nix/store/prxj9g63pqjgapq8gzgbkgcwqfxhibv3-gperf-3.3}
LLVMSRC=${LLVMSRC:-/nix/store/68ipr45m28cvj52h7wfbk0f43lrcghma-llvm-project-23.1.4.src.tar.xz}
TAR=${TAR:-/nix/store/3c5my4kipmrdrszf6hpd2lrn9l7yz3kc-gnutar-1.35/bin/tar}
XZ=${XZ:-/nix/store/6arlf609c52l33jv286p56ppd4izi8wa-xz-5.8.1/bin/xz}
GZIPBIN=${GZIPBIN:-/nix/store/qpkgld7392ja6m845d9h7nrw55i2hp85-gzip-1.13/bin/gzip}
PATCH=${PATCH:-/nix/store/348f7nynfg0g2mgvcrb814cymxpvbqkx-gnupatch-2.8/bin/patch}
PY=${PY:-/nix/store/l8g132mvplkvcwi9dikywi6zxlzb1708-python3-3.13.18/bin/python3}
CRUBIT=${CRUBIT:-/var/tmp/chr8/crubit-target/release/cc_bindings_from_rs}
mkdir -p "$LB"/bin "$LB"/llvm23
ln -sfn "$RUST"/bin/rustc "$LB"/bin/rustc
ln -sfn "$RUST"/bin/cargo "$LB"/bin/cargo
ln -sfn "$BINDGEN"/bin/bindgen "$LB"/bin/bindgen
ln -sfn "$RUST"/bin/rustfmt "$LB"/bin/rustfmt
ln -sfn "$LLVM"/bin "$LB"/llvm23/bin
# FreeBSD's clang_toolchain calls cc/c++/readelf/ar/nm from PATH (its Makefile sets CC=clang etc.).
# This wrapper's lld carries lld-tls-illumos.patch (6704cf8d): an older one put an executable's thread_locals
# where illumos ld.so.1 doesn't, and headless_shell crashed in its first thread_local (measured).
CW=${CW:-/nix/store/9dzzcixrnihw3hv2m5lwi2qxyihcrg1g-clang-wrapper-23.1.4}/bin
ln -sfn "$CW"/clang "$LB"/bin/cc; ln -sfn "$CW"/clang++ "$LB"/bin/c++
for t in readelf ar nm; do ln -sfn "$CW"/llvm-$t "$LB"/bin/$t; done
ln -sfn "$CLANG"/lib "$LB"/llvm23/lib
# As FreeBSD do-configure: rustc and rustfmt also under third_party/rust-toolchain/bin.
mkdir -p "$S"/third_party/rust-toolchain/bin
ln -sfn "$LB"/bin/rustc "$S"/third_party/rust-toolchain/bin/rustc
ln -sfn "$LB"/bin/rustfmt "$S"/third_party/rust-toolchain/bin/rustfmt
# cc_bindings_from_rs, built from the bundled crubit by crubit.sh.
ln -sfn "$CRUBIT" "$S"/third_party/rust-toolchain/bin/cc_bindings_from_rs
# node.py runs third_party/node/solaris/node-solaris/bin/node on illumos (gnarm.py).
mkdir -p "$S"/third_party/node/solaris/node-solaris/bin
ln -sfn "$NODE"/bin/node "$S"/third_party/node/solaris/node-solaris/bin/node
# The evdev headers (gnarm.py adds -isystem $LB/include), the touchpad stack's BSD-2 copy, as gtk4's recipe uses.
mkdir -p "$LB"/include/linux
for h in input.h input-event-codes.h; do
  ln -sfn "$EVDEV"/$h "$LB"/include/linux/$h
done
# The tree ships Linux ELF prebuilts in the host-tool slots that build scripts look in by path; put the store's
# illumos builds there.  gn and clang-format: bind_gen's formatter and v8's metagen; gperf: Blink's generators;
# libclang: v8's metagen (its bundled Python bindings are plain Python and stay).
ln -sfn "$GN"/bin/gn "$S"/buildtools/linux64/gn
ln -sfn "$CLANG"/bin/clang-format "$S"/buildtools/linux64-format/clang-format
mkdir -p "$S"/third_party/gperf/cipd/bin
ln -sfn "$GPERF"/bin/gperf "$S"/third_party/gperf/cipd/bin/gperf
# ungoogled's prune removes third_party/llvm-libclang; its Python bindings come from the store's llvm-project
# source, the same release as the clang whose libclang.so they load.
mkdir -p "$S"/third_party/llvm-libclang/lib "$S"/third_party/llvm-libclang/bindings/python
if [ ! -e "$S"/third_party/llvm-libclang/bindings/python/clang/cindex.py ]; then
  "$TAR" xf \
    "$LLVMSRC" \
    --use-compress-program="$XZ" --strip-components=4 \
    -C "$S"/third_party/llvm-libclang/bindings/python --wildcards '*/clang/bindings/python/clang/*'
fi
# The prune also removes TypeScript's CIPD dir: tsc (tsgo) needs its lib.*.d.ts files beside it, taken from the
# tsgo 7.0.2 source (tslibs.tgz: tsc/internal/bundled/libs with the tree's typescript_native_preview.patch applied,
# as FreeBSD's post-patch and Chromium's 3pp install.sh do).
TSL="$S"/third_party/typescript/linux-amd64/src/lib
if ! grep -q 'Chromium modification' "$TSL"/lib.dom.d.ts 2>/dev/null; then
  mkdir -p "$TSL"
  "$TAR" xf "$C3"/tslibs.tgz --use-compress-program="$GZIPBIN" -C "$TSL"
fi
ln -sfn "$CLANG"/lib/libclang.so "$S"/third_party/llvm-libclang/lib/libclang.so
cd "$S"
# Each placeholder is rewritten only while present, so a rerun leaves mtimes (and ninja) alone.
# shellcheck disable=SC2016 # the ${...} placeholders are literal text FreeBSD left in the files
for f in build/linux/strip_binary.gni build/rust/rust_bindgen.gni build/rust/rust_bindgen_generator.gni v8/BUILD.gn; do
  if grep -q -e '${LOCALBASE}' -e '${MODCLANG_VERSION}' "$f"; then
    sed -i -e "s|\${LOCALBASE}|$LB|g; s|\${MODCLANG_VERSION}|23|g" "$f"
  fi
done
if grep -q '"/usr/local/bin/rustc"' build/config/rust.gni; then
  sed -i -e "s|\"/usr/local/bin/rustc\"|\"$LB/bin/rustc\"|" build/config/rust.gni
fi
# shellcheck disable=SC2016 # literal placeholder
if grep -q '${WRKSRC}' build/gn_run_binary.py; then
  sed -i -e "s|\${WRKSRC}|$S|g" build/gn_run_binary.py
fi
# Chromium's bundled libc++ (trunk, 24.0) takes S0's illumos arm (patches/libcxx-23-illumos.patch) unchanged.
if ! grep -q __sun third_party/libc++/src/include/__locale_dir/locale_base_api.h; then
  "$PATCH" -d third_party/libc++/src -p2 -s \
    < "$C3"/libcxx.patch
fi
# The bundled libwayland takes graphics/'s illumos peercred patch (getpeerucred(3C)), copied here unchanged.
if ! grep -q getpeerucred third_party/wayland/src/src/wayland-os.c; then
  "$PATCH" -d third_party/wayland/src -p1 -s \
    < "$C3"/wayland-illumos-peercred.patch
fi
(cd third_party/libc++/src/include && "$PY" "$C3"/libcxx-sentinel.py)
