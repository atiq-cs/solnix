#!/bin/bash
# localbase.sh: FreeBSD's port points at /usr/local (LOCALBASE) for rustc, bindgen, rustfmt and llvm; on solnix
# those live in /nix/store.  Build a LOCALBASE symlink farm at $LB and substitute the placeholders FreeBSD's
# Makefile REINPLACEs (pre-configure), plus the two literal /usr/local paths the build needs.  Idempotent.
set -eu
S=${S:-/var/tmp/chr2/src}; LB=${LB:-/var/tmp/chr3/lb}
RUST=/nix/store/j977pz9d1cx1s0d2l5nkvv8f2clc2ykp-rust-1.99.1
CLANG=/nix/store/p4bqzapw0dbgrg3di51d21bf700s7abz-clang-23.1.4
LLVM=/nix/store/1ikvsnhvpb4qlm06p92cw7zm02kpf385-llvm-23.1.4
mkdir -p "$LB"/bin "$LB"/llvm23
ln -sfn $RUST/bin/rustc "$LB"/bin/rustc
ln -sfn $RUST/bin/cargo "$LB"/bin/cargo
ln -sfn /nix/store/31j579fzm5rj8r3dq7qsj78zp4xksynr-bindgen-cli-0.72.1/bin/bindgen "$LB"/bin/bindgen
# shortcut: the rust 1.99.1 package ships no rustfmt; run_bindgen.py only pretty-prints with it.  Package rustfmt
# when generated bindings need reading.
printf '#!/bin/sh\nexit 0\n' > "$LB"/bin/rustfmt; chmod +x "$LB"/bin/rustfmt
ln -sfn $LLVM/bin "$LB"/llvm23/bin
# FreeBSD's clang_toolchain calls cc/c++/readelf/ar/nm from PATH (its Makefile sets CC=clang etc.).
CW=/nix/store/r4kgk755c0gsnixq5a02bkavyb71z5c5-clang-wrapper-23.1.4/bin
ln -sfn $CW/clang "$LB"/bin/cc; ln -sfn $CW/clang++ "$LB"/bin/c++
for t in readelf ar nm; do ln -sfn $CW/llvm-$t "$LB"/bin/$t; done
ln -sfn $CLANG/lib "$LB"/llvm23/lib
# As FreeBSD do-configure: rustc and rustfmt also under third_party/rust-toolchain/bin.
mkdir -p "$S"/third_party/rust-toolchain/bin
ln -sfn "$LB"/bin/rustc "$S"/third_party/rust-toolchain/bin/rustc
ln -sfn "$LB"/bin/rustfmt "$S"/third_party/rust-toolchain/bin/rustfmt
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
  /nix/store/rkfc9l75s8j4xcy43n7ah22qkbih1mny-gnupatch-2.8/bin/patch -d third_party/libc++/src -p2 -s \
    < /var/tmp/chr3/libcxx.patch
fi
(cd third_party/libc++/src/include && /nix/store/lamwk20ndz2wp83m0x56crcbnivlsrrn-python3-3.13.18/bin/python3 /var/tmp/chr3/libcxx-sentinel.py)
