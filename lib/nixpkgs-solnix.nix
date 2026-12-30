# nixpkgs-solnix.nix -- nixpkgs' own package set for x86_64-solaris, on solnix's served toolchain.
#
# The solnix-pkgs fork's patch 0008 (pkgs/stdenv/illumos/solnix.nix) builds nixpkgs' stdenv from solnix's own
# derivations instead of the 2026-07 gcc-10 seed: gcc 15, binutils, the Solaris ld, the world libc slice, the world's
# ELF tools, and the store-only GNU base tools.  This file is the caller half of that contract: it takes them from
# solnix's package set (./host-pkgs.nix, the same instance systems use) and passes them in config.solnixBootstrap.
#
# Usage, given the fork's patched nixpkgs source (solnix-pkgs' lib.nixpkgsSrc, which must carry patch 0008):
#   (import ./lib/nixpkgs-solnix.nix { nixpkgs = <patched src>; }).hello
# Every nixpkgs drv then depends on the solnix toolchain's drvs, so their outs come from cache.solnix.io when served.
{ nixpkgs
, solnixPkgs ? (import ./host-pkgs.nix { system = "x86_64-solaris"; }).solnix
, config ? { }
, overlays ? [ ]
}:

import nixpkgs {
  system = "x86_64-solaris";
  inherit overlays;
  config = config // {
    solnixBootstrap = {
      inherit (solnixPkgs) bash coreutils diffutils findutils gnused gnugrep gawk gnutar gzip xz gnumake curl world
        binutils ld libc;
      bzip2 = solnixPkgs.bzip2-bin;
      patch = solnixPkgs.gnupatch;
      gcc = solnixPkgs.gcc15;
      # M2 (patch 0009): nixpkgs packages that run autoreconfHook need the autotools/doc
      # build tools, and building them from nixpkgs source cycles; solnix serves them.
      inherit (solnixPkgs) autoconf automake libtool texinfo help2man bison gettext;
      m4 = solnixPkgs.gnum4;
    };
  };
}
