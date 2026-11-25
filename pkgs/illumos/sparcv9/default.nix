# pkgs/illumos/sparcv9 -- the native sparcv9 set (a sparcv9 build zone), first rung: the gate proto (./gate.nix), its libc slice, and a
# seed zlib built with OI's gcc 13 (stage0, a host build tool, as x86's seed used /usr/gcc/14), the ld slice and gcc 14.3.0 from
# source (sv9-2 S2a/S2b: /scratch/solnix/lixu3/SPARC-ROWS-PLAN.md). The seed build tools (S2c) and gcc 15 (S2d) come next.
# mk-src-pkg.nix's x86 text serves sparcv9 unchanged but for the LP64 lib dir (lib/amd64 -> lib/sparcv9), rewritten here (sparcv9Fix)
# so the shared file and every x86/aarch64 drv stay as they are.
{ system ? "sparcv9-solaris" }:
let
  gate = import ./gate.nix { };
  libc = import ../mk-illumos-component.nix {
    inherit gate system;
    name = "libc";
    originParts = [ "$ORIGIN" ];   # LP64 only: every sibling is in lib/sparcv9 with it
    files = map (l: "lib/sparcv9/${l}") [ "libc.so.1" "libm.so.2" "libm.so.1" "libsocket.so.1" "libnsl.so.1" "libresolv.so.2" "libelf.so.1"
        "libpthread.so.1" "librt.so.1" "libdl.so.1" "libmd.so.1" "libmp.so.2" "libcustr.so.1" "libofmt.so.1" "libumem.so.1"
        "libc.so" "libm.so" "libsocket.so" "libnsl.so" "libresolv.so" "libelf.so" ]
      ++ map (o: "usr/lib/sparcv9/${o}") [ "crt1.o" "crti.o" "crtn.o" "values-Xa.o" "values-Xc.o" "values-Xs.o" "values-Xt.o"
        "values-xpg4.o" "values-xpg6.o" "libc.so" "libm.so" "libsocket.so" "libnsl.so" "libresolv.so" "libelf.so" ]
      ++ [ "usr/include" ];
  };
  # usr/bin/ld: the proto tarball holds the proto's libraries and headers only (./mk-proto-tarball.sh), so the link-editor driver
  # (26 KB; its libld/liblddbg/libumem/libldstab are in the proto) is pinned on its own: OI developer/linker@0.5.11-2025.0.0.21764,
  # the proto's osnet build (31d3d510), packed in the sparcv9 build zone like the proto (pkg verify OK, sha1 == the IPS manifest's, two packs
  # byte-identical; banked /scratch/solnix-bank/sv9gcc-20261112/). The same builtin:unpack-channel as ./gate.nix: no host tool.
  # shortcut: until infra hosts the URL, `nix-store --add-fixed sha256 proto-ld_sparcv9.tar.gz` first (as ./gate.nix says).
  ldProto = derivation {
    name = "illumos-sparcv9-ld-proto"; system = "builtin"; builder = "builtin:unpack-channel"; channelName = "ld";
    src = import <nix/fetchurl.nix> {
      url = "https://s3.solnix.io/solnix-cache/ami/sparcv9-ld-oi202604-21764/proto-ld_sparcv9.tar.gz";
      sha256 = "d8b47fdf3fd0d4158ed0d6552d1e1537fb83b71a686d4bc80793b12485fc4edc";
    };
  };
  # ld: the Solaris link-editor as a store slice (x86's/aarch64's `ld`), so collect2 runs it, not the host's /usr/bin/ld (gcc -Qy
  # records the ld version in every ELF). usr/bin/ld reaches lib/sparcv9 by $ORIGIN/../../lib/sparcv9, libldstab by $out/usr/lib/sparcv9,
  # libelf + libc come from the libc slice.
  ld = import ../mk-illumos-component.nix {
    inherit gate system;
    name = "ld";
    originParts = [ "$ORIGIN" "$ORIGIN/../../lib/sparcv9" ];
    files = [ "lib/sparcv9/libld.so.4" "lib/sparcv9/liblddbg.so.4" "lib/sparcv9/libumem.so.1" "usr/lib/sparcv9/libldstab.so.1" ];
    extraFiles = [ { src = "${ldProto}/ld/usr/bin/ld"; dst = "usr/bin/ld"; } ];
    selfLibDirs = [ "usr/lib/sparcv9" ];
    depRunpaths = [ "${libc}/lib/sparcv9" ];
  };
  # the 64-bit ISA dir is lib/sparcv9 where x86's is lib/amd64; buildKey recomputed the way mk-src-pkg computes it
  sparcv9Fix = d: let
      # + the seed cc wrapper gets -YP,<the gate's lib dirs>: OI gcc-13's specs (link_arch64) add `-Y P,/usr/gcc/13/lib/sparcv9:..
      # -R /usr/gcc/13/lib/sparcv9` unless -YP is given, and the post-link RUNPATH edit leaves that string in .dynstr (publish-gate
      # B13; measured lixu3 2026-11-10: plain gcc -shared -> RUNPATH /usr/gcc/13/lib/sparcv9, with -YP,<dirs> -> none, 0 bytes)
      r = builtins.replaceStrings [ "*/amd64|" "lib/amd64" "$DL -static-libgcc \"\\$@\"" ]
        [ "*/sparcv9|" "lib/sparcv9" "$DL -YP,$(echo $GL | tr ' ' :) -static-libgcc \"\\$@\"" ];
      a = builtins.removeAttrs d.drvAttrs [ "buildKey" ];
      a' = a // { args = map r a.args; build = r a.build; };
      b = derivation (a' // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a')); });
    in if a'.args == a.args then throw "sparcv9Fix: no lib/amd64 in mk-src-pkg's text"
      else if builtins.match ".*-YP,.*" (toString a'.args) == null then throw "sparcv9Fix: the seed cc wrapper line moved (no -YP added)"
      else b;
  mkSrcPkg = args: sparcv9Fix (import ../mk-src-pkg.nix { inherit gate; gcc = "/usr/gcc/13"; stage0 = "/usr/gcc/13";
    runtimeLibDirs = [ "${libc}/lib/sparcv9" ]; } (args // { inherit system; }));
  # the store-only stdenv (sv9-2 S2c, ./stdenv.nix): seed tools by the store gcc, then store-only recipes on them
  sv9 = import ./stdenv.nix { inherit gate libc ld system; gcc = gccSrc; };
  gccSrc = import ./gcc-src.nix { inherit gate libc ld system; };
  # an in-build test program against the just-installed library (cli/c-recipes3.nix's tprog, lib/sparcv9)
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    gcc -I"$out/include" "$W/t.c" -L"$out/lib/sparcv9" ${libs} -Wl,-R,"$out/lib/sparcv9" -o "$W/t"
    [ "$("$W/t")" = "$want" ] || { echo "FATAL: in-build test printed '$("$W/t")', want '$want'" >&2; exit 1; }
  '';
in let top = {
  inherit libc ld;
  # the SV3 batch (sv9r): the queue's sparcv9 jobs on the store-only stdenv, zlib = the served zlib row's out below
  # the seed build tools (S2c), for the builder's drv_for and rows: packages.sparcv9-solaris.<tool> is the seed instance's
  inherit (sv9.seed) gnumake gnused gnugrep gawk coreutils findutils diffutils gnutar gzip gnupatch gnum4 xz binutils;
  # jansson, oniguruma: cli/c-recipes3.nix's recipes (the served sparcv9 rows' tarballs), store-only (drv-gate A1 PASS)
  jansson = sv9.mkSrcPkg {
    pname = "jansson"; version = "2.14";
    src = { url = "https://github.com/akheron/jansson/releases/download/v2.14/jansson-2.14.tar.gz";
            sha256 = "5798d010e41cf8d76b66236cfb2f2543c8d082181d16bc3085ab49538d4b9929"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j2; gmake install
      want=42
      ${tprog ''#include <jansson.h>
#include <stdio.h>
int main(void){json_error_t e; json_t *j=json_loads("{\"a\":[1,2,42]}",0,&e); if(!j) return 1;
printf("%lld\n",(long long)json_integer_value(json_array_get(json_object_get(j,"a"),2))); json_decref(j); return 0;}'' "-ljansson"}
    '';
  };
  oniguruma = sv9.mkSrcPkg {
    pname = "oniguruma"; version = "6.9.9";
    src = { url = "https://github.com/kkos/oniguruma/releases/download/v6.9.9/onig-6.9.9.tar.gz";
            sha256 = "60162bd3b9fc6f4886d4c7a07925ffd374167732f55dce8c491bfd9cd818a6cf"; };
    build = ''
      # illumos declares alloca() only in <alloca.h>, which regint.h does not include: the gcc builtin (as cli/c-recipes3.nix)
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-posix-api=yes CFLAGS="-O2 -Dalloca=__builtin_alloca"
      gmake -j2; gmake install
      want="3 6"
      ${tprog ''#include <oniguruma.h>
#include <stdio.h>
#include <string.h>
int main(void){regex_t *r; OnigErrorInfo ei; OnigEncoding e[1]={ONIG_ENCODING_UTF8}; onig_initialize(e,1);
const UChar *p=(const UChar*)"a(b+)c", *s=(const UChar*)"xxabbbcyy"; OnigRegion *g=onig_region_new();
if(onig_new(&r,p,p+strlen((const char*)p),ONIG_OPTION_DEFAULT,ONIG_ENCODING_UTF8,ONIG_SYNTAX_DEFAULT,&ei)) return 1;
if(onig_search(r,s,s+9,s,s+9,g,ONIG_OPTION_NONE)<0) return 1; printf("%d %d\n",g->beg[1],g->end[1]); return 0;}'' "-lonig"}
    '';
  };
  # gcc 14.3.0 from source (./gcc-src.nix), compiled by OI's /usr/gcc/13 (the `sv9gccseed` marker): gcc.lib is the C++/unwind runtime
  gcc = gccSrc;
  # as ../aarch64/src.nix's zlib (OI symbol-version mapfile), LP64 only; --libdir first: zlib's configure is not autoconf
  zlib = mkSrcPkg {
    pname = "zlib"; version = "1.3.2";
    src = { url = "https://zlib.net/fossils/zlib-1.3.2.tar.gz";
            sha256 = "bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16"; };
    build = ''
      CFLAGS="-O2 -fPIC" LDSHARED="$CC -shared -Wl,-h,libz.so.1 -Wl,-M,${../patches/zlib-illumos.mapfile}" \
        ./configure --libdir="$out/$LIBSUB" --prefix="$out" --sharedlibdir="$out/$LIBSUB" --includedir="$out/include"
      # GNU ar (gnu-binutils 2.46.1) bus-errors on sparcv9 archives of this size (15 objects: 6/6 in the zone; 3 small ones pass);
      # illumos ar is fine (lixu3 2026-11-10; sparc-nix224-setup.sh FIX C). A seed host tool, like gstrip.
      gmake -j2 AR=/usr/bin/ar libz.so.1.3.2
      gmake AR=/usr/bin/ar install
      /usr/bin/elfdump -e "$out/$LIBSUB/libz.so.1.3.2" | grep -q 'EM_SPARCV9' || { echo "FATAL: libz is not sparcv9" >&2; exit 1; }
    '';
  };
}; sv3 = import ./sv3-pkgs.nix { inherit (sv9) mkSrcPkg seed; inherit (top) zlib; };
  sv4 = import ./sv4-pkgs.nix { inherit (sv9) mkSrcPkg; inherit (top) zlib; inherit sv3; };
  sv5 = import ./sv5-pkgs.nix { inherit (sv9) mkSrcPkg seed; inherit (top) zlib; inherit sv3 sv4; };
  sv7 = import ./sv7-pkgs.nix { inherit (sv9) mkSrcPkg seed; inherit (top) zlib; inherit sv3 sv5; };
in top // sv3 // sv4 // sv5
  // import ./sv6-pkgs.nix { inherit (sv9) mkSrcPkg; inherit sv3; }
  // sv7
  // import ./sv8-pkgs.nix { inherit (sv9) mkSrcPkg seed; inherit gate libc; inherit (top) zlib; inherit sv3 sv5 sv7; }
