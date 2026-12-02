# gcc-src.nix (aarch64) -- GCC 14.3.0 built FROM SOURCE on aarch64 illumos, the aarch64 twin of
# ../gcc-src.nix. Source: richlowe/gcc il-14_3_0-arm64 (upstream GCC has no aarch64-solaris
# target); that fork already carries OmniOS's 0032 -D_TS_ERRNO libstdc++ patch (checked: the
# repo's copy reports "previously applied"). stage0 = the frozen seed's gcc 14 wrapper (served; ./seed-main), as
# x86's gcc 15 takes the seed gcc 14 wrapper: it compiles cc1/cc1plus, then the new xgcc builds libgcc/libstdc++.
# So rebuilding this gcc needs no host compiler (/opt/gcc-14); the host's GNU as stays (no aarch64-solaris binutils).
# Configure follows the arm64-gate harness (Makefile COMMON_GCC_OPTS + gcc target flags):
# LP64 only, illumos ld (not GNU ld), GNU as, -mno-outline-atomics -mtls-dialect=trad for the
# target libs (illumos aarch64 ld has no TLSDESC relocations: measured on nix's libnixutil).
# Outputs as x86: out = the compiler (build-time only), lib = libstdc++/libgcc_s/libatomic.
# ld: the store link-editor slice (default.nix ld). collect2 runs it, so every store build links with the
# gate ld of THIS proto, not the build host's /usr/bin/ld (an older host ld left GD TLS code on an IE slot).
# tools: store bin dirs, the whole PATH (no /usr/gnu, /usr/bin or /usr/sbin, as x86 gcc15-src.nix); bash: CONFIG_SHELL; m4: M4.
# The host tools left are absolute fixed paths, as mk-src-pkg uses them: gas (no aarch64-solaris binutils), GNU ar/ranlib/strip
# for the deterministic-archive wrappers, and the illumos elfedit/elfdump/nm/ldd/digest/psrinfo.
{ gate, libcSlice, ld, stage0, tools, bash, m4, system ? "aarch64-solaris" }:

let
  version = "14.3.0";
  rev = "1e3768925a27b275e083db134dcacd6639501c7b";
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  gccSrc = fetch "https://github.com/richlowe/gcc/archive/${rev}.tar.gz"
    "3215ce72913cf5b1d2240dabfe154c598daf0f20611ff53ee1f8216b8854812b";
  gmpSrc = fetch "https://mirrors.kernel.org/gnu/gmp/gmp-6.3.0.tar.xz"
    "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898";
  mpfrSrc = fetch "https://mirrors.kernel.org/gnu/mpfr/mpfr-4.2.1.tar.xz"
    "277807353a6726978996945af13e52829e3abd7a9a5b7fb2793894e18f1fcbb2";
  mpcSrc = fetch "https://mirrors.kernel.org/gnu/mpc/mpc-1.3.1.tar.gz"
    "ab642492f5cf882b74aa0cb730cd410a81edcdbec895183ce930e706c1c759b8";
  tflags = "-g -O2 -mno-outline-atomics -mtls-dialect=trad";
  drvAttrs = {
  name = "gcc-${version}";
  inherit system gate stage0 gccSrc gmpSrc mpfrSrc mpcSrc version rev tflags tools bash m4;
  pathGate = ../path-gate.sh;
  libcDir = "${libcSlice}/lib";
  ldBin = "${ld}/usr/bin/ld";
  SOURCE_DATE_EPOCH = "315532800";  # as NixOS stdenv (repro2 fix 2)
  zeroChecksum = ./zero-checksum.sh; # DT_CHECKSUM -> 0 (repro2 fix 4; this copy works on GNU-stripped aarch64 ELF)
  outputs = [ "out" "lib" ];
  builder = "/usr/bin/bash";
  PATH = tools;
  args = [ ./gcc-src-build.sh ];
  };
# buildKey: 1:1 with the drv, the same on every host and under --check (../mk-src-pkg.nix explains why).
in derivation (drvAttrs // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON drvAttrs)); })
