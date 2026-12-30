# rust-src.nix -- rustc + cargo + std for x86_64-unknown-illumos, built FROM SOURCE
# by x.py: one hop of the N-1 chain (1.97.1 seed -> 1.98.0 -> 1.99.0) in
# docs/rust-illumos-bootstrap.md, as a real derivation instead of a staged
# `nix-store --add` tree (which has no deriver and could not be published).
#
# Like nixpkgs' rustc: the previous hop is the stage0 input, the release tarball
# is offline-vendored, LLVM is the bundled one. Like gcc-src.nix: host build
# tools (python3, cmake, gmake, /usr/bin/ar) under sandbox=false, never shipped.
# The compiler is the from-source gcc; every ELF is linked with a store -R
# (libc, world, gcc.lib, openssl, zlib), so nothing resolves from /usr/gcc or
# /usr/openssl, and those five are the runtime references. rustc carries no
# default linker: it runs `cc` from PATH, as nixpkgs' rustc does with stdenv.cc.
let
  # The builder with more of upstream's components: clippy, rust-analyzer (with the proc-macro server that matches this rustc) and the std
  # source rust-analyzer reads.  Made from rust-src-build.sh by substitution, because an edit there moves rust199 and every package on it.
  # shortcut: fold this into rust-src-build.sh in the next wave that moves rust199 anyway.
  fullBuild = let
    s = builtins.readFile ./rust-src-build.sh;
    from = [ ''tools = ["cargo", "rustfmt"]'' "install rustc cargo std rustfmt -j" ''rm -f "$out/lib/rustlib/install.log"'' ];
    to = [ ''tools = ["cargo", "rustfmt", "clippy", "rust-analyzer", "rust-src"]'' "install rustc cargo std rustfmt clippy rust-analyzer rust-src -j"
      # the std source ships CI scripts (#!/bin/bash) that nothing runs from a store path: keep the text, drop the execute bit
      ''find "$out/lib/rustlib/src" -type f -exec chmod a-x {} +; rm -f "$out/lib/rustlib/install.log"'' ];
    len = builtins.stringLength;
    once = f: len s - len (builtins.replaceStrings [ f ] [ "" ] s) == len f;
  in assert builtins.all once from; builtins.toFile "rust-src-build.sh" (builtins.replaceStrings from to s);
in
{ version, sha256
, full ? false           # also clippy, rust-analyzer and the std source (fullBuild above)
, stage0 ? null          # previous hop's output (bin/rustc, bin/cargo, lib/rustlib)
, binStage0 ? null       # or upstream's stage0 dist tarballs { rustc, std, cargo } (fixed-output: nixpkgs' rustc-bootstrap)
, seedStage0 ? false     # stage0 is the OI 1.97.1 seed tree (prune + re-RUNPATH it)
, gcc, gate, libc, world, openssl, zlib, tools, python3
}:
(a: derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); zeroChecksum = ./zero-checksum.sh; })) {
  name = "rust-${version}"; pname = "rust";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  args = [ (if full then fullBuild else ./rust-src-build.sh) ];
  inherit version gcc gate libc world openssl zlib tools python3;
  stage0 = if binStage0 != null then "" else stage0;
  stage0Tars = if binStage0 != null then [ binStage0.rustc binStage0.std binStage0.cargo ] else [ ];
  binStage0 = if binStage0 != null then "1" else "";
  gccLib = gcc.lib;
  src = import <nix/fetchurl.nix> {
    url = "https://static.rust-lang.org/dist/rustc-${version}-src.tar.xz";
    inherit sha256;
  };
  srcSha256 = sha256;
  seedStage0 = if seedStage0 then "1" else "";
  tsErrnoGate = ./ts-errno-gate.sh; pathGate = ./path-gate.sh; illumosBin = ./illumos-bin.sh;
}
