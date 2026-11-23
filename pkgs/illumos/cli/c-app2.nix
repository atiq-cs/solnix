# cli/c-app2.nix -- the C/C++ libraries under the COSMIC desktop apps solnix lacked (app2 lane, 2026-11-22): icu4c and
# libqalculate (qalc, which cosmic-ext-calculator runs for every result), libde265, x265 and libheif (cosmic-viewer's HEIF/HEIC
# decoding). A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-qnew.nix. Store-only builds
# (nativeTools), each with an in-build check that runs it on real input. Versions, sources, patches and flags are nixpkgs
# f4a03c0's, pinned by sha256 (equal to nixpkgs' flat hash); where a recipe departs from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, autoreconfTools, autoreconf, cmake, perl, python3, gnupatch, gmp6, mpfr, readline, dav1d, lcms2, openjpeg, gtkMeson, ... }:
let
  inherit (base) zlib libxml2 pkgconf gettext libiconv openssl;
  curl = base.nixChain.curl;
  libpng = gtkMeson.libpng; libjpeg-turbo = gtkMeson.libjpeg-turbo; nasm = gtkMeson.nasm;
  inherit (gtkMeson) freetype harfbuzz glib pcre2 ftPriv;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # a file of nixpkgs f4a03c0's pkgs/by-name (a package's own patch), by its sha256
  npPatch = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/by-name/${p}" sha256;
  # cmake projects: the store cmake, store prefixes only, -j from --cores (c-qdeps.nix's cmakeB)
  cmakeB = extra: ''
    cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
      -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" ${extra} >&2
    cmake --build _b -j''${NIX_BUILD_CORES} >&2; cmake --install _b >&2
  '';
  # <cache var> <store prefix>: cmake found that dependency in the store (c-qdeps.nix's found)
  found = var: prefix: ''grep -Eq "^${var}(:[A-Z]+)?=${prefix}/" _b/CMakeCache.txt || { echo "FATAL: ${var} not from ${prefix}" >&2; grep -E "^${var}" _b/CMakeCache.txt >&2; exit 1; }'';
  # a C (or C++: <compiler> <ext>) test program against the just-installed library: <src> <link flags> (c-qnew5.nix's tprogX)
  tprogX = cc: ext: src: libs: ''
    cat > "$W/t.${ext}" <<'TPROG'
${src}
TPROG
    ${cc} -I"$out/include" "$W/t.${ext}" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
  tprog = tprogX ''"$CC"'' "c"; tprogxx = tprogX ''"$CXX"'' "cc";
  # <file> must hold exactly <n> lines with <fixed string> (the anchor of a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  noBuildDir = ''! grep -rlF "$W/" "$out" 2>/dev/null | grep . || { echo "FATAL: build dir in a shipped file" >&2; exit 1; }'';
in rec {
  # icu4c (Unicode-3.0): ICU 78.3, nixpkgs' `icu` (icu78), autotools from source/, its flags (--disable-debug, no --enable-rpath
  # on illumos) and its postInstall (install-sh/mkinstalldirs out of share/icu). One output: icu-config
  # and the .pc files name $out, as every solnix recipe. config/mh-solaris-gcc is ICU's own illumos/gcc fragment. Python on
  # PATH: configure regenerates data/rules.mk with it (the source tarball's data/in/icudt78l.dat is used, nothing downloads).
  icu4c = mkSrcPkg {
    pname = "icu4c"; version = "78.3";
    src = { url = "https://github.com/unicode-org/icu/releases/download/release-78.3/icu4c-78.3-sources.tgz";
            sha256 = "3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0"; };
    deps = [ world ]; nativeTools = [ python3 ] ++ hostTools;
    build = ''
      cd source
      export PYTHONDONTWRITEBYTECODE=1
      sed -i -e "s|/bin/sh|$BASH|" configure
      # genccode's assembly choice keys on i*86-*-solaris* only, so x86_64-pc-solaris2.11 got none and pkgdata packed the data
      # as C (libicudata then failed to load: genrb "can not initialize ICU", U_INVALID_FORMAT_ERROR, measured). The gcc here
      # uses GNU as (the store binutils), the case ICU's own arm answers with "-a gcc", as on Linux.
      ${anchor "configure" 1 "i*86-*-solaris*)"}
      sed -i 's/^i\*86-\*-solaris\*)$/i*86-*-solaris*|x86_64-*-solaris*)/' configure
      sed -i -e 's|^\(CPPFLAGS = .*\) -I\$(prefix)/include|\1 -I$(includedir)|' config/Makefile.inc.in
      # libicudata links -nodefaultlibs -nostdlib (no crt objects): illumos ld then lays out an ELF whose program headers GNU
      # strip cannot rewrite ("not enough room for program headers", measured; the builder's split-debug strips every ELF).
      # The data library linked as a normal shared object, as nixpkgs does on aarch32 (sed on config/mh-linux there).
      ${anchor "config/mh-solaris-gcc" 1 "LDFLAGSICUDT=-nodefaultlibs -nostdlib"}
      sed -i 's/^LDFLAGSICUDT=-nodefaultlibs -nostdlib$/LDFLAGSICUDT=/' config/mh-solaris-gcc
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-debug --disable-static --disable-samples --disable-tests >&2
      grep -q "^GENCCODE_ASSEMBLY = -a gcc$" icudefs.mk || { echo "FATAL: icu: genccode assembly is not -a gcc" >&2; grep GENCCODE icudefs.mk >&2; exit 1; }
      gmake -j''${NIX_BUILD_CORES} >&2; gmake install >&2
      v=78.3; rm -f "$out/share/icu/$v/install-sh" "$out/share/icu/$v/mkinstalldirs"
      # icu-config is #!/bin/sh but configure measured its ECHO_N (-n) under bash: illumos' sh echo prints "-n 78.3" (measured).
      # Made #!/bin/bash, which the builder's patchShebangs (patch-shebangs.sh) then points at the PATH's store bash, as NixOS.
      ${anchor "\"$out/bin/icu-config\"" 1 "#!/bin/sh"}
      sed -i "1s|^#!/bin/sh$|#!/bin/bash|" "$out/bin/icu-config"
      ${chk ''"$BASH" "$out/bin/icu-config" --version'' "^78\\.3$"}
      [ -f "$out/lib/amd64/libicuuc.so.78" ] && [ -f "$out/lib/amd64/pkgconfig/icu-uc.pc" ] || { echo "FATAL: icu: no libicuuc/icu-uc.pc" >&2; exit 1; }
      ${chk ''"$out/bin/uconv" -f utf-8 -t utf-16be < /dev/null && printf 'Stra\303\237e' | "$out/bin/uconv" -f utf-8 -t utf-8 -x Any-Upper'' "^STRASSE$"}
      ${chk ''printf '\316\261\316\262\316\263' | "$out/bin/uconv" -f utf-8 -t utf-8 -x Greek-Latin'' "^abg$"}
      ${chk ''"$out/bin/icuinfo"'' "name=\"version\">78\\.3<"}
      ${tprogxx ''#include <unicode/unistr.h>
#include <unicode/uversion.h>
#include <iostream>
int main() { icu::UnicodeString s = icu::UnicodeString::fromUTF8("\xc3\x89t\xc3\xa9"); std::string o; s.foldCase().toUTF8String(o);
std::cout << "ok " << U_ICU_VERSION << " " << o << " " << s.length() << std::endl; return 0; }'' "-licuuc -licudata"}
      ${chk ''"$W/t"'' "^ok 78\\.3 été 3$"}
      ${noBuildDir}
    '';
  };

  # libqalculate (GPL-2.0+): the Qalculate! engine and its CLI qalc, autotools from the tag (autoreconf: nixpkgs' autoreconfHook;
  # the release tarball is the same code with configure generated, used here), on curl (exchange rates), gettext (NLS: msgfmt
  # builds data/*.xml from the .xml.in templates), libiconv, readline (qalc's line editor), libxml2, mpfr and icu4c, as nixpkgs.
  # No doxygen: the API reference is nixpkgs' "doc" output, not shipped. gnuplot: nixpkgs bakes lib.getExe gnuplot into the
  # plot() call; solnix has no gnuplot, so plot() stays the name lookup it is upstream (nixpkgs' gnuplotBinary = "" setting).
  # shortcut: plot() finds gnuplot on PATH, as upstream; bake the store path once solnix ships gnuplot.
  libqalculate = mkSrcPkg {
    pname = "libqalculate"; version = "5.13.2";
    src = { url = "https://github.com/Qalculate/libqalculate/releases/download/v5.13.2/libqalculate-5.13.2.tar.gz";
            sha256 = "81af6c54018d5cbc9ce4df5a82c3ffb7b195193d72dcabb904f522b69936f3e6"; };
    # openssl, zlib: libcurl.pc's Requires.private, which pkg-config resolves even for a shared link
    deps = [ gettext world curl openssl zlib libiconv readline libxml2 mpfr gmp6 icu4c ]; nativeTools = [ pkgconf gettext ] ++ hostTools;
    build = ''
      # CXX_FOR_BUILD builds po-defs-fixed/fixpo (run at build time only): the same wrapper as CXX, so no host compiler is probed
      # --with-libintl-prefix: AM_GNU_GETTEXT(external) looks for libintl under the prefix's lib/, not lib/amd64 (gettext's
      # libdir here), so it found none and turned NLS off; the prefix plus LDFLAGS -L lib/amd64 is gettext's documented way
      # -Usun: gcc predefines `sun` (= 1) on illumos, and QalculateDateTime.cc names a variable sun (a compile error, measured)
      # -L$gccLib/amd64: libtool found libstdc++.la in the compiler out and baked that libdir into the RUNPATH (gmp6's fix,
      # cli/c-recipes2.nix; measured: closure gate "names build-time path" gcc). LIBS=-lintl: qalc.o calls libintl_* (gettext's libintl.h renames them), and src/Makefile.am links qalc without $(LIBINTL)
      # (glibc has them in libc, so Linux never notices; measured: ld "symbol referencing errors"). gettext is deps' first entry:
      # the compiler wrapper's -L order is deps order, and the world's libintl.so (illumos' libc filter) has no libintl_* symbols.
      CXX_FOR_BUILD="$CXX" CPPFLAGS="-Usun" LDFLAGS="-L${gettext}/lib/amd64 -L$gccLib/amd64" LIBS="-lintl" ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static \
        --with-readline --with-icu --with-libcurl --with-libintl-prefix=${gettext} >&2
      for d in HAVE_LIBCURL HAVE_ICU HAVE_LIBREADLINE ENABLE_NLS; do
        grep -q "^#define $d 1" config.h || { echo "FATAL: libqalculate built without $d" >&2; exit 1; }
      done
      gmake -j''${NIX_BUILD_CORES} >&2; gmake install >&2
      # HOME: qalc writes its preferences there (and said so on stderr, into the output these checks read)
      export HOME="$W/home"; mkdir -p "$HOME"
      ${chk ''"$out/bin/qalc" -t 2+2'' "^4$"}
      # exact arithmetic (gmp), functions and constants (mpfr), units read from $out's definitions, one expression a run
      q() { "$out/bin/qalc" -t -defaults "$1"; }
      ${chk ''{ q "sqrt(2)^2"; q "10!"; q "1 mile to km"; q "2^100 to decimal" ; q pi; } | tr '\n' ' ' '' "^2 3628800 1\\.609344 km 1267650600228229401496703205376 3\\.141592654 $"}
      # the 5.13.2 release tarball's configure.ac still says AC_INIT([libqalculate],[5.13.1]): qalc reports what upstream built
      ${chk ''"$out/bin/qalc" --version'' "^5\\.13\\.1$"}
      [ -f "$out/share/qalculate/units.xml" ] && [ -f "$out/lib/amd64/pkgconfig/libqalculate.pc" ] || { echo "FATAL: libqalculate: no units.xml/.pc" >&2; exit 1; }
      ${noBuildDir}
    '';
  };

}
