#!/bin/bash
# crubit.sh: build cc_bindings_from_rs with the rustc-dev rust (on the host, background).
R=/nix/store/x1fr1szmsb0lmkg8czvyrnb4zlaqmsqd-rust-1.99.1
C=/nix/store/qhpf132lq7l38y39mxw2kcpgjcb3w2rh-clang-wrapper-23.1.4/bin
export PATH=$R/bin:$C:$PATH CARGO_HOME=/var/tmp/chr7/cargo RUSTC_BOOTSTRAP=1 CARGO_TARGET_DIR=/var/tmp/chr8/crubit-target
export CC=$C/cc CXX=$C/c++ CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=$C/cc
# rustc_driver is a dylib in the rust out: give the binary a run path to it.
export RUSTFLAGS="-C link-arg=-Wl,-R,$R/lib"
cd /var/tmp/chr2/src/third_party/rust-toolchain/lib/third_party/crubit || exit 1
cargo build --release --offline -j 32 -p cc_bindings_from_rs
echo "rc=$?"
