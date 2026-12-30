# sparcv9/sv4-pkgs.nix -- the SV4 batch (idle1b): the next queue jobs the sparcv9 builder plans NO-RECIPE, at the queue's versions, on
# the same store-only stdenv as SV3 (./stdenv.nix's mkSrcPkg). Sources and hashes are the served x86 rows' for the same
# (pname, version). Each recipe is x86's (file named per recipe) without the world, the host tools and the x86-only flags. They
# need only what sparcv9 already serves: no perl, python, cmake, meson or bzip2-compressed source yet.
{ mkSrcPkg, zlib, sv3 }:
let
  inherit (sv3) gmp6 pkgconf;
  # xorg configure scripts find pkg-config by name; sparcv9's pkgconf installs only `pkgconf`
  pc = "PKG_CONFIG=${pkgconf}/bin/pkgconf";
  # cli/c-qalias.nix's islV, built as SV3's isl 0.20
  islV = pname: version: url: sha256: mkSrcPkg {
    inherit pname version; src = { inherit url sha256; };
    deps = [ gmp6 ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-gmp-prefix=${gmp6} --with-gmp-exec-prefix=${gmp6} \
        LDFLAGS="-L${gmp6}/lib/amd64"
      gmake -j2; gmake install
    '';
  };
in rec {
  # tier 1: no deps beyond libc and gcc
  # cli/c-recipes3.nix's util-macros (the m4 PATH anchor, as on x86)
  util-macros = mkSrcPkg {
    pname = "util-macros"; version = "1.20.2";
    src = { url = "https://xorg.freedesktop.org/releases/individual/util/util-macros-1.20.2.tar.xz"; sha256 = "9ac269eba24f672d7d7b3574e4be5f333d13f04a7712303b1821b2a51ac82e8e"; };
    build = ''
      grep -q '^   \[\$PATH:/usr/gnu/bin\])\])$' xorg-macros.m4.in || { echo "FATAL: util-macros M4 path anchor" >&2; exit 1; }
      sed -i 's|^   \[\$PATH:/usr/gnu/bin\])\])$|   [$PATH])])|' xorg-macros.m4.in
      ./configure --prefix="$out"
      gmake install
      ! grep -q /usr/gnu "$out/share/aclocal/xorg-macros.m4" || { echo "FATAL: util-macros still names /usr/gnu" >&2; exit 1; }
    '';
  };
  # base-src.nix's xorgproto (headers and .pc files only)
  xorgproto = mkSrcPkg {
    pname = "xorgproto"; version = "2024.1";
    src = { url = "https://www.x.org/releases/individual/proto/xorgproto-2024.1.tar.xz"; sha256 = "372225fd40815b8423547f5d890c5debc72e88b91088fbfb13158c20495ccb59"; };
    build = ''
      ./configure --prefix="$out" --datarootdir="$out/share" --without-xmlto --without-fop --disable-legacy ${pc}
      gmake install
    '';
  };
  # cli/c-recipes3.nix's libpthread-stubs (a .pc file only: illumos libc has the pthread symbols)
  libpthread-stubs = mkSrcPkg {
    pname = "libpthread-stubs"; version = "0.5";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libpthread-stubs-0.5.tar.xz"; sha256 = "59da566decceba7c2a7970a4a03b48d9905f1262ff94410a649224e33d2442bc"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" ${pc}
      gmake install
      [ -f "$out/lib/amd64/pkgconfig/pthread-stubs.pc" ] || { echo "FATAL: pthread-stubs.pc" >&2; exit 1; }
    '';
  };
  # cli/c-recipes4.nix's uthash (headers only)
  uthash = mkSrcPkg {
    pname = "uthash"; version = "2.4.0";
    src = { url = "https://codeload.github.com/troydhanson/uthash/tar.gz/refs/tags/v2.4.0"; sha256 = "387ba027946d7c64e9aa19cc53b2edcd714f8f9dca9fa8e3aaef17e0e8e3d736"; };
    build = ''
      mkdir -p "$out/include"; cp src/*.h "$out/include/"
      [ -f "$out/include/uthash.h" ] || { echo "FATAL: no uthash.h" >&2; exit 1; }
    '';
  };
  # cli/c-qalias.nix's libiconvReal (nixpkgs' standalone GNU libiconv; base-src.nix gnuTool's getlocalename_l fix)
  libiconvReal = mkSrcPkg {
    pname = "libiconvReal"; version = "1.19";
    src = { url = "https://mirrors.kernel.org/gnu/libiconv/libiconv-1.19.tar.gz"; sha256 = "88dd96a8c0464eca144fc791ae60cd31cd8ee78321e67397e25fc095c4a19aa6"; };
    build = ''
      for f in $(find . \( -name 'localename*.[ch]' -o -name 'getlocalename_l*.[ch]' -o -name 'setlocale_null*.c' \)); do
        sed -i 's/extern char \* *getlocalename_l/extern const char *getlocalename_l/;s/^char \* *getlocalename_l/const char *getlocalename_l/' "$f"
      done
      MAKEINFO=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-shared --disable-nls
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      [ "$(printf '\303\251' | "$out/bin/iconv" -f UTF-8 -t UTF-16LE | od -An -tx1 | tr -d ' ')" = e900 ] \
        || { echo "FATAL: libiconv UTF-8 -> UTF-16LE self-check" >&2; exit 1; }
    '';
  };
  # cli/c-recipes4.nix's libpipeline (no `gmake check`: sparcv9 has no check library yet)
  libpipeline = mkSrcPkg {
    pname = "libpipeline"; version = "1.5.8";
    src = { url = "https://download.savannah.gnu.org/releases/libpipeline/libpipeline-1.5.8.tar.gz"; sha256 = "1b1203ca152ccd63983c3f2112f7fe6fa5afd453218ede5153d1b31e11bb8405"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static ${pc}
      gmake -j2; gmake install
    '';
  };
  # desktop/gtk/tools.nix's nasm (an x86 assembler; it builds and runs on any host)
  nasm = mkSrcPkg {
    pname = "nasm"; version = "3.02";
    src = { url = "https://www.nasm.us/pub/nasm/releasebuilds/3.02/nasm-3.02.tar.xz"; sha256 = "87336eba53b4acfe917424ab5d500d2b0054d9f5148d35c2273ccf2cfb712f0d"; };
    build = ''
      ./configure --prefix="$out" ac_cv_header_stdbit_h=no
      gmake -j2; gmake install
      printf 'bits 64\nmov eax, 1\nret\n' > "$TMPDIR/t.asm"
      "$out/bin/nasm" -f elf64 "$TMPDIR/t.asm" -o "$TMPDIR/t.o"
      [ "$(od -An -tx1 -N4 "$TMPDIR/t.o" | tr -d ' \n')" = 7f454c46 ] || { echo "FATAL: nasm made no ELF" >&2; exit 1; }
    '';
  };
  # cli/c-recipes2.nix's giflib (its Makefile's SHELL=/bin/sh is the host's, as for SV3's configure scripts)
  giflib = mkSrcPkg {
    pname = "giflib"; version = "6.1.3";
    src = { url = "https://downloads.sourceforge.net/project/giflib/giflib-6.x/giflib-6.1.3.tar.gz"; sha256 = "b65b66b99f0424b93525f987386f22fc5efb9da2bfc92ad4a532249aaffbab0e"; };
    build = ''
      M="CC=$CC PREFIX=$out LIBDIR=$out/lib/amd64"
      gmake -j2 $M shared-lib gif2rgb gifbuild gifclrmp gifecho giffix gifinto giftext giftool gifsponge
      gmake $M install-bin install-include install-shared-lib
      mkdir -p "$out/share/man/man1"; cp doc/*.1 "$out/share/man/man1/"
      "$out/bin/giftext" < pic/porsche.gif | grep -q 'Screen Size - Width = 320, Height = 200' || { echo "FATAL: giftext" >&2; exit 1; }
    '';
  };

  # tier 2: on SV3's gmp6, zlib, or tier 1
  # the queue's two other isl versions
  isl_0_27 = islV "isl_0_27" "0.27" "https://libisl.sourceforge.io/isl-0.27.tar.xz" "6d8babb59e7b672e8cb7870e874f3f7b813b6e00e6af3f8b04f7579965643d5c";
  isl_0_23 = islV "isl_0_23" "0.23" "https://libisl.sourceforge.io/isl-0.23.tar.xz" "5efc53efaef151301f4e7dde3856b66812d8153dede24fab17673f801c8698f2";
  # cli/c-recipes2.nix's tcl (its byte-order check already names sparcv9)
  tcl = mkSrcPkg {
    pname = "tcl"; version = "8.6.16";
    src = { url = "https://downloads.sourceforge.net/project/tcl/Tcl/8.6.16/tcl8.6.16-src.tar.gz"; sha256 = "91cb8fa61771c63c262efb553059b7c7ad6757afa5857af6265e4b0bdc2a14a5"; };
    deps = [ zlib ];
    build = ''
      export CFLAGS="-O2 -Dalloca=__builtin_alloca"
      cd unix
      case "$system" in x86_64-*|aarch64-*) be=no;; sparcv9-*) be=yes;; *) echo "FATAL: tcl: byte order of $system?" >&2; exit 1;; esac
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --enable-threads --enable-man-symlinks --enable-64bit --enable-shared \
        --without-tzdata ac_cv_c_bigendian=$be
      got=no; grep -q WORDS_BIGENDIAN tclConfig.sh && got=yes
      [ "$got" = "$be" ] || { echo "FATAL: tcl configured bigendian=$got, $system is $be" >&2; exit 1; }
      gmake -j2; gmake install
      ln -s tclsh8.6 "$out/bin/tclsh"
      # x86's: tclConfig.sh, itclConfig.sh and tdbcConfig.sh record the build tree ($W, gate B8); map it to /build as NixOS's do
      for f in "$out"/lib/amd64/tclConfig.sh "$out"/lib/amd64/*/*Config.sh; do sed "s|$W/|/build/|g" "$f" > "$W/cfg" && cat "$W/cfg" > "$f"; done
    '';
  };
  # cli/c-recipes3.nix's libxau and libxdmcp, cli/c-recipes4.nix's libxshmfence and libfontenc (xorgproto's headers at build time)
  libxau = mkSrcPkg {
    pname = "libxau"; version = "1.0.12";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libXau-1.0.12.tar.xz"; sha256 = "74d0e4dfa3d39ad8939e99bda37f5967aba528211076828464d2777d477fc0fb"; };
    linkDeps = [ xorgproto ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static ${pc}
      gmake -j2; gmake install
    '';
  };
  libxdmcp = mkSrcPkg {
    pname = "libxdmcp"; version = "1.1.5";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libXdmcp-1.1.5.tar.xz"; sha256 = "d8a5222828c3adab70adf69a5583f1d32eb5ece04304f7f8392b6a353aa2228c"; };
    linkDeps = [ xorgproto ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-docs --without-xmlto --without-fop --without-xsltproc ${pc}
      gmake -j2; gmake install
    '';
  };
  libxshmfence = mkSrcPkg {
    pname = "libxshmfence"; version = "1.3.3";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libxshmfence-1.3.3.tar.xz"; sha256 = "d4a4df096aba96fea02c029ee3a44e11a47eb7f7213c1a729be83e85ec3fde10"; };
    linkDeps = [ xorgproto ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-shared-memory-dir=/tmp ${pc}
      gmake -j2; gmake install
    '';
  };
  libfontenc = mkSrcPkg {
    pname = "libfontenc"; version = "1.1.9";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libfontenc-1.1.9.tar.xz"; sha256 = "9d8392705cb10803d5fe1d27d236cbab3f664e26841ce01916bbbe430cf273e2"; };
    deps = [ zlib ]; linkDeps = [ xorgproto ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static ${pc}
      gmake -j2; gmake install
    '';
  };
}
