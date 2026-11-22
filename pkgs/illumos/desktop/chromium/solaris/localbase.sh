#!/bin/bash
# localbase.sh: FreeBSD's port points at /usr/local (LOCALBASE) for rustc, bindgen, rustfmt and llvm; on solnix
# those live in /nix/store.  Build a LOCALBASE symlink farm at $LB and substitute the placeholders FreeBSD's
# Makefile REINPLACEs (pre-configure), plus the two literal /usr/local paths the build needs.  Idempotent.
set -eu
S=${S:-/var/tmp/chr2/src}; LB=${LB:-/var/tmp/chr3/lb}
# The rust with rustc-dev (crubit links rustc_driver; it must be the rustc that builds the crates).
RUST=/nix/store/x1fr1szmsb0lmkg8czvyrnb4zlaqmsqd-rust-1.99.1
CLANG=/nix/store/p4bqzapw0dbgrg3di51d21bf700s7abz-clang-23.1.4
LLVM=/nix/store/1ikvsnhvpb4qlm06p92cw7zm02kpf385-llvm-23.1.4
mkdir -p "$LB"/bin "$LB"/llvm23
ln -sfn $RUST/bin/rustc "$LB"/bin/rustc
ln -sfn $RUST/bin/cargo "$LB"/bin/cargo
ln -sfn /nix/store/31j579fzm5rj8r3dq7qsj78zp4xksynr-bindgen-cli-0.72.1/bin/bindgen "$LB"/bin/bindgen
ln -sfn $RUST/bin/rustfmt "$LB"/bin/rustfmt
ln -sfn $LLVM/bin "$LB"/llvm23/bin
# FreeBSD's clang_toolchain calls cc/c++/readelf/ar/nm from PATH (its Makefile sets CC=clang etc.).
# This wrapper's lld carries lld-tls-illumos.patch (6704cf8d): an older one put an executable's thread_locals
# where illumos ld.so.1 doesn't, and headless_shell crashed in its first thread_local (measured).
CW=/nix/store/qhpf132lq7l38y39mxw2kcpgjcb3w2rh-clang-wrapper-23.1.4/bin
ln -sfn $CW/clang "$LB"/bin/cc; ln -sfn $CW/clang++ "$LB"/bin/c++
for t in readelf ar nm; do ln -sfn $CW/llvm-$t "$LB"/bin/$t; done
ln -sfn $CLANG/lib "$LB"/llvm23/lib
# As FreeBSD do-configure: rustc and rustfmt also under third_party/rust-toolchain/bin.
mkdir -p "$S"/third_party/rust-toolchain/bin
ln -sfn "$LB"/bin/rustc "$S"/third_party/rust-toolchain/bin/rustc
ln -sfn "$LB"/bin/rustfmt "$S"/third_party/rust-toolchain/bin/rustfmt
# cc_bindings_from_rs, built from the bundled crubit by crubit.sh.
ln -sfn /var/tmp/chr8/crubit-target/release/cc_bindings_from_rs "$S"/third_party/rust-toolchain/bin/cc_bindings_from_rs
# node.py runs third_party/node/solaris/node-solaris/bin/node on illumos (gnarm.py).
mkdir -p "$S"/third_party/node/solaris/node-solaris/bin
ln -sfn /nix/store/ja2d3lf9acjhis7bkfkngmhfinb75q76-nodejs-24.18.0/bin/node "$S"/third_party/node/solaris/node-solaris/bin/node
# The evdev headers (gnarm.py adds -isystem $LB/include), the touchpad stack's BSD-2 copy, as gtk4's recipe uses.
mkdir -p "$LB"/include/linux
for h in input.h input-event-codes.h; do
  ln -sfn /nix/store/hnz3mmp893vbhpfz5ff9yz23avwcws37-solnix-evdev-headers/$h "$LB"/include/linux/$h
done
# The tree ships Linux ELF prebuilts in the host-tool slots that build scripts look in by path; put the store's
# illumos builds there.  gn and clang-format: bind_gen's formatter and v8's metagen; gperf: Blink's generators;
# libclang: v8's metagen (its bundled Python bindings are plain Python and stay).
ln -sfn /nix/store/cnpp17c9kfhm0qkzds4lqd0850m1c6kv-gn-0-unstable-2026-10-08/bin/gn "$S"/buildtools/linux64/gn
ln -sfn $CLANG/bin/clang-format "$S"/buildtools/linux64-format/clang-format
mkdir -p "$S"/third_party/gperf/cipd/bin
ln -sfn /nix/store/7fsl38a4ws0qi8xf0i840vmlzp13k37d-gperf-3.3/bin/gperf "$S"/third_party/gperf/cipd/bin/gperf
ln -sfn $CLANG/lib/libclang.so "$S"/third_party/llvm-libclang/lib/libclang.so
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
# The bundled libwayland takes graphics/'s illumos peercred patch (getpeerucred(3C)), copied here unchanged.
if ! grep -q getpeerucred third_party/wayland/src/src/wayland-os.c; then
  /nix/store/rkfc9l75s8j4xcy43n7ah22qkbih1mny-gnupatch-2.8/bin/patch -d third_party/wayland/src -p1 -s \
    < /var/tmp/chr3/wayland-illumos-peercred.patch
fi
(cd third_party/libc++/src/include && /nix/store/lamwk20ndz2wp83m0x56crcbnivlsrrn-python3-3.13.18/bin/python3 /var/tmp/chr3/libcxx-sentinel.py)
