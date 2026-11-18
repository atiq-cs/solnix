# cli/c-dd1-emacs.nix -- the TLS stack GNU Emacs needs, for the maintainer's nix-config (lane dd1, 2026-11-18): nettle here; GnuTLS
# and emacs follow (GnuTLS waits on a B18 allowlist review of two upstream test keys). drv pnames and versions are the x86 queue jobs'. Sources and flags are nixpkgs
# f4a03c0's, pinned by sha256 (equal to nixpkgs' flat hashes, measured). A new file, so no served drv moves; x86 only, as ./c-dd1.nix.
{ mkSrcPkg, world, chk, hostTools, gnum4, gmp6, ... }:
{
  # nettle (LGPL-3.0-or-later or GPL-2.0-or-later): the low-level crypto library GnuTLS uses, as nixpkgs (--enable-fat). Its
  # solaris arm sets libdir lib/64; the store layout is lib/amd64. Check: sha256 of "abc" through nettle-hash, and a hogweed link.
  nettle = mkSrcPkg {
    pname = "nettle"; version = "3.10.2";
    src = { url = "https://ftpmirror.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz"; sha256 = "fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5"; };
    deps = [ world gmp6 ]; nativeTools = [ gnum4 ] ++ hostTools;
    # configure's LSH_RPATH_INIT tests a fixed list of candidate run-path dirs (it adds none that do not exist): config.log names them
    hostPathAllow = "^[0-9]+:configure:[0-9]+: checking (/usr/local/lib|/usr/gnu/lib|/opt/gnu/lib)$";
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-fat --disable-documentation \
        CPPFLAGS="-I${gmp6}/include" LDFLAGS="-L${gmp6}/lib/amd64"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      ${chk ''printf abc | "$out/bin/nettle-hash" -a sha256'' "ba7816bf ?8f01cfea ?414140de ?5dae2223 ?b00361a3 ?96177a9c ?b410ff61 ?f20015ad"}
      ls "$out/lib/amd64/libhogweed.so.6" "$out/lib/amd64/pkgconfig/nettle.pc" > /dev/null
    '';
  };
}
