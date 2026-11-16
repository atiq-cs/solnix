# sparcv9/sv3-pkgs.nix -- the SV3 batch (sv9r): the queue's sparcv9 jobs at its versions, store-only (./stdenv.nix's mkSrcPkg: the
# seed farm + store coreutils/findutils, no /usr), on gcc 14.3.0 + the libc slice. Sources and hashes are the served x86 rows'.
# The recipes are x86's (file named per recipe), with --libdir lib/amd64 (sv9 rewrites it to lib/sparcv9) and nothing that links a
# library the libc slice lacks (libsec/libgen/libkstat: stdenv.nix's noAcl/noGen note).
{ mkSrcPkg, zlib, seed }:
let
  gnu = n: "https://mirrors.kernel.org/gnu/${n}";
  # the gate's K&R sa_handler (sv9q2): pin C23 off where a configure opts into it
  noC23 = "ac_cv_prog_cc_c23=no";
in rec {
  # nix-src.nix's bzip2 (Makefile-libbz2_so, soname libbz2.so.1.0) + the bzip2 binary
  bzip2 = mkSrcPkg {
    pname = "bzip2"; version = "1.0.8";
    src = { url = "https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz";
            sha256 = "ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269"; };
    build = ''
      gmake -f Makefile-libbz2_so CC="$CC" >&2
      mkdir -p "$out/lib/amd64" "$out/include" "$out/bin"
      cp libbz2.so.1.0.8 "$out/lib/amd64/"
      ln -s libbz2.so.1.0.8 "$out/lib/amd64/libbz2.so.1.0"
      ln -s libbz2.so.1.0.8 "$out/lib/amd64/libbz2.so.1"
      ln -s libbz2.so.1.0.8 "$out/lib/amd64/libbz2.so"
      cp bzlib.h "$out/include/"
      cp bzip2-shared "$out/bin/bzip2"; ln -s bzip2 "$out/bin/bunzip2"; ln -s bzip2 "$out/bin/bzcat"
      [ "$(echo sv3 | "$out/bin/bzip2" | "$out/bin/bzip2" -d)" = sv3 ] || { echo "FATAL: bzip2 round trip" >&2; exit 1; }
    '';
  };
  # graphics/libs.nix's libffi, --disable-symvers: its Sun version map is made by make_sunver.pl and sparcv9 has no perl yet (rc 1:
  # perl: not found, sv9r b1); the symbols stay global, unversioned (nixpkgs' libffi on darwin builds the same way)
  libffi = mkSrcPkg {
    pname = "libffi"; version = "3.4.6";
    src = { url = "https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz";
            sha256 = "b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-docs --disable-multi-os-directory --disable-symvers
      gmake -j2; gmake install
    '';
  };
  # packages.nix's expat version (the queue's 2.6.4)
  expat = mkSrcPkg {
    pname = "expat"; version = "2.6.4";
    src = { url = "https://github.com/libexpat/libexpat/releases/download/R_2_6_4/expat-2.6.4.tar.xz";
            sha256 = "a695629dae047055b37d50a0ff4776d1d45d0a4c842cf4ccee158441f55ff7ee"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --without-docbook --without-examples --without-tests
      gmake -j2; gmake install
    '';
  };
  # desktop/gtk/base.nix's pcre2, without the JIT (sljit has no sparc64 port)
  pcre2 = mkSrcPkg {
    pname = "pcre2"; version = "10.48";
    src = { url = "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.48/pcre2-10.48.tar.gz";
            sha256 = "ebcc25aadf2a51fa1fefa9b8bc9e7a79b3dae86870a0f1152a22e42befd46888"; };
    deps = [ zlib ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-pcre2-16 --enable-pcre2-32
      gmake -j2; gmake install
    '';
  };
  # cli/c-recipes3.nix's popt
  popt = mkSrcPkg {
    pname = "popt"; version = "1.19";
    src = { url = "https://ftp.osuosl.org/pub/rpm/popt/releases/popt-1.x/popt-1.19.tar.gz";
            sha256 = "c25a4838fc8e4c1c8aacb8bd620edb3084a3d63bf8987fdad3ca2758c63240f9"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-nls CFLAGS="-O2 -Wno-error=incompatible-pointer-types"
      gmake -j2; gmake install
    '';
  };
  # nix-src.nix's libsodium (--disable-ssp: gcc's libssp)
  libsodium = mkSrcPkg {
    pname = "libsodium"; version = "1.0.20";
    src = { url = "https://download.libsodium.org/libsodium/releases/libsodium-1.0.20.tar.gz";
            sha256 = "ebb65ef6ca439333c2bb41a0c1990587288da07f6c7fd07cb3a18cc18d30ce19"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-ssp
      gmake -j2; gmake install
    '';
  };
  # base-src.nix's libiconv
  libiconv = mkSrcPkg {
    pname = "libiconv"; version = "1.17";
    src = { url = "https://ftp.gnu.org/gnu/libiconv/libiconv-1.17.tar.gz";
            sha256 = "8f74213b56238c85a50a5329f77e06198771e70dd9a739779f4c02f65d971313"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-nls
      gmake -j2; gmake install
    '';
  };
  # base-src.nix's ncurses (wide, shared, its own terminfo)
  ncurses = mkSrcPkg {
    pname = "ncurses"; version = "6.5";
    src = { url = gnu "ncurses/ncurses-6.5.tar.gz"; sha256 = "136d91bc269a9a5785e5f9e980bc76ab57428f604ce3e5a5a90cebc767971cc6"; };
    build = ''
      L="$out/lib/amd64"
      # run_tic runs tic as `sh shlib tic`: the store-only PATH has no sh (sv9r b1: "sh: not found"); /bin/sh by absolute path,
      # as stdenv.nix names /usr/bin/bash (a build-time host shell, not on PATH, not in the out)
      sed -i 's|SHLIB="sh |SHLIB="/bin/sh |' misc/run_tic.in; grep -q 'SHLIB="/bin/sh ' misc/run_tic.in || { echo "FATAL: run_tic.in" >&2; exit 1; }
      ./configure --prefix="$out" --libdir="$L" --with-shared --without-normal --without-debug \
        --enable-widec --enable-overwrite --enable-pc-files --with-pkg-config-libdir="$L/pkgconfig" \
        --without-ada --without-tests --without-cxx-binding --disable-stripping \
        --with-default-terminfo-dir="$out/share/terminfo" --with-terminfo-dirs="$out/share/terminfo"
      gmake -j2; gmake install
      ln -s . "$out/include/ncursesw"; ln -s . "$out/include/ncurses"
      for l in ncurses curses tinfo; do ln -s libncursesw.so "$L/lib$l.so"; done
      ln -s ncursesw.pc "$L/pkgconfig/ncurses.pc"
      for t in xterm-256color sun-color vt100 screen-256color tmux-256color; do
        [ -n "$(find "$out/share/terminfo" -name "$t")" ] || { echo "FATAL: terminfo $t missing" >&2; exit 1; }
      done
    '';
  };
  # cli/c-recipes2.nix's gmp6 (C only: libtool's CXX tag on this gcc is mk-src-pkg's g++ -v note)
  gmp6 = mkSrcPkg {
    pname = "gmp6"; version = "6.3.0";
    src = { url = gnu "gmp/gmp-6.3.0.tar.xz"; sha256 = "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898"; };
    build = ''
      ( unset ABI; ./configure --prefix="$out" --libdir="$out/lib/amd64" --build=sparcv9-sun-solaris2.11 --disable-static --with-pic \
          ABI=64 CFLAGS="-std=gnu99 -O2" )
      gmake -j2; gmake install
    '';
  };
  # cli/c-dev.nix's gdbm, without readline (tier 2 would need it; the tool's line editing only)
  gdbm = mkSrcPkg {
    pname = "gdbm"; version = "1.24";
    src = { url = gnu "gdbm/gdbm-1.24.tar.gz"; sha256 = "695e9827fdf763513f133910bc7e6cfdb9187943a4fec943e57449723d2b8dbf"; };
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-libgdbm-compat --disable-nls --without-readline
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
    '';
  };
  # base-src.nix's pkgconf
  pkgconf = mkSrcPkg {
    pname = "pkgconf"; version = "2.3.0";
    src = { url = "https://distfiles.ariadne.space/pkgconf/pkgconf-2.3.0.tar.xz";
            sha256 = "3a9080ac51d03615e7c1910a0a2a8df08424892b5f13b0628a204d3fcce0ea8b"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j2; gmake install
    '';
  };
  # cli/c-base.nix's bison (GNU m4 from the seed farm)
  bison = mkSrcPkg {
    pname = "bison"; version = "3.8.2";
    src = { url = gnu "bison/bison-3.8.2.tar.xz"; sha256 = "9bba0214ccf7f1079c5d59210045227bcf619519840ebfa80cd3849cff5a5bf2"; };
    build = ''
      # M4 by its served store path: found on PATH it would be the farm's link (a build-time dir with no row) baked into bison
      MAKEINFO=true HELP2MAN=true ./configure --prefix="$out" --disable-nls ${noC23} M4=${seed.gnum4}/bin/m4
      gmake -j2 MAKEINFO=true HELP2MAN=true; gmake install MAKEINFO=true HELP2MAN=true
    '';
  };
  # desktop/gtk/tools.nix's gperf (C++)
  gperf = mkSrcPkg {
    pname = "gperf"; version = "3.3";
    src = { url = gnu "gperf/gperf-3.3.tar.gz"; sha256 = "fd87e0aba7e43ae054837afd6cd4db03a3f2693deb3619085e6ed9d8d9604ad8"; };
    build = ''
      ./configure --prefix="$out" CXX="$CXX"
      gmake -j2; gmake install
    '';
  };
  # cli/c-recipes4.nix's libconfig (C++ too: libconfig++)
  libconfig = mkSrcPkg {
    pname = "libconfig"; version = "1.8.3";
    src = { url = "https://hyperrealm.github.io/libconfig/dist/libconfig-1.8.3.tar.gz";
            sha256 = "0ed3e37db12e38b6fd7ca85775283412043069da2edcdb0c0ddcf9160a5dcc71"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-examples --disable-tests LDFLAGS="-L$gccLib/amd64"
      gmake -j2; gmake install
    '';
  };
  # packages.nix's libyaml source
  libyaml = mkSrcPkg {
    pname = "libyaml"; version = "0.2.5";
    src = { url = "https://github.com/yaml/libyaml/releases/download/0.2.5/yaml-0.2.5.tar.gz";
            sha256 = "c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j2; gmake install
    '';
  };
  # cli/c-recipes3.nix's c-ares source; its own configure (sparcv9 has no cmake)
  c-ares = mkSrcPkg {
    pname = "c-ares"; version = "1.34.7";
    src = { url = "https://github.com/c-ares/c-ares/releases/download/v1.34.7/c-ares-1.34.7.tar.gz";
            sha256 = "556f781dd188ad932dc8263fee0ad3aaba675b4cd8e54d86908681b43ce3e327"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-tests
      gmake -j2; gmake install
    '';
  };
  # tier 2: on tier 1
  readline = mkSrcPkg {   # cli/c-base.nix's (gcc's shobj-conf branch)
    pname = "readline"; version = "8.2";
    src = { url = gnu "readline/readline-8.2.tar.gz"; sha256 = "3feb7171f16a84ee82ca18a36d7b9be109a52c04f492a053331d7d1095007c35"; };
    deps = [ ncurses ];
    build = ''
      sed -i 's/^sunos5\*|solaris2\*)$/sunos5-suncc-only)/; s/^sunos5\*-\*gcc\*|solaris2\*-\*gcc\*)/sunos5*|solaris2*)/' support/shobj-conf
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --with-curses --disable-static --disable-install-examples
      gmake -j2 SHLIB_LIBS=-lncursesw; gmake install SHLIB_LIBS=-lncursesw
    '';
  };
  mpfr = mkSrcPkg {   # cli/c-recipes2.nix's
    pname = "mpfr"; version = "4.2.2";
    src = { url = gnu "mpfr/mpfr-4.2.2.tar.xz"; sha256 = "b67ba0383ef7e8a8563734e2e889ef5ec3c3b898a01d00fa0a6869ad81c6ce01"; };
    deps = [ gmp6 ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-gmp-include=${gmp6}/include --with-gmp-lib=${gmp6}/lib/amd64
      gmake -j2; gmake install
    '';
  };
  libmpc = mkSrcPkg {   # cli/c-recipes2.nix's
    pname = "libmpc"; version = "1.4.1";
    src = { url = gnu "mpc/mpc-1.4.1.tar.xz"; sha256 = "91204cd32f164bd3b7c992d4a6a8ce6519511aadab30f78b6982d0bf8d73e931"; };
    deps = [ gmp6 mpfr ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-gmp-include=${gmp6}/include --with-gmp-lib=${gmp6}/lib/amd64 \
        --with-mpfr-include=${mpfr}/include --with-mpfr-lib=${mpfr}/lib/amd64
      gmake -j2; gmake install
    '';
  };
  isl = mkSrcPkg {
    pname = "isl"; version = "0.20";
    src = { url = "https://libisl.sourceforge.io/isl-0.20.tar.xz"; sha256 = "a5596a9fb8a5b365cb612e4b9628735d6e67e9178fae134a816ae195017e77aa"; };
    deps = [ gmp6 ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-gmp-prefix=${gmp6} --with-gmp-exec-prefix=${gmp6} \
        LDFLAGS="-L${gmp6}/lib/amd64"
      gmake -j2; gmake install
    '';
  };
  flex = mkSrcPkg {   # cli/c-base.nix's (the gettext no-NLS patch; the farm has gnupatch)
    pname = "flex"; version = "2.6.5";
    src = { url = "https://github.com/westes/flex/releases/download/v2.6.5/flex-2.6.5.tar.gz";
            sha256 = "4dfb3d6095c0cd58f050dd66fa132ad52c118c5ae26a4bddd916557720920769"; };
    build = ''
      patch -p1 < ${../patches/flex-2.6.5-gettext-no-nls.patch} >&2
      MAKEINFO=true HELP2MAN=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-nls M4=${seed.gnum4}/bin/m4
      gmake -j2 MAKEINFO=true HELP2MAN=true; gmake install MAKEINFO=true HELP2MAN=true
    '';
  };
}
