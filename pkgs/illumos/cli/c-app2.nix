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

  # libde265 (LGPL-3.0): the H.265/HEVC decoder libheif decodes HEIC with, cmake, as nixpkgs (decoder on, encoder off, no SDL:
  # nixpkgs builds dec265 without SDL too). SIMD (SSE/AVX2) on. The check decodes a real HEIC through libheif below; here dec265
  # runs on a raw stream libde265 cannot parse, and must say so rather than crash.
  libde265 = mkSrcPkg {
    pname = "libde265"; version = "1.1.3";
    src = { url = "https://github.com/strukturag/libde265/releases/download/v1.1.3/libde265-1.1.3.tar.gz";
            sha256 = "554228bd17788c99a7e63b37ab5634722190e6e2bf60c1dcb01cef328e133905"; };
    deps = [ world ]; nativeTools = [ cmake pkgconf ] ++ hostTools;
    build = ''
      # the sources include <alloca.h> under HAVE_ALLOCA_H, which the cmake never defines (glibc's <stdlib.h> declares alloca, so
      # Linux never notices); illumos' declares it only in <alloca.h>
      ${cmakeB "-DENABLE_SDL=OFF -DENABLE_DECODER=ON -DENABLE_ENCODER=OFF -DCMAKE_C_FLAGS=-DHAVE_ALLOCA_H=1 -DCMAKE_CXX_FLAGS=-DHAVE_ALLOCA_H=1"}
      [ -x "$out/bin/dec265" ] && [ -f "$out/lib/amd64/pkgconfig/libde265.pc" ] || { echo "FATAL: libde265: no dec265/.pc" >&2; exit 1; }
      ${chk ''"$out/bin/dec265" -h'' "dec265  v1\\.1\\.3"}
      ${noBuildDir}
    '';
  };

  # x265 (GPL-2.0+): the H.265/HEVC encoder libheif encodes HEIC with, cmake from source/, nixpkgs' three patches and flags
  # (alpha, multiview, SCC, HDR10+, CLI, the 8-bit main library linking the 10- and 12-bit static builds), nasm x86-64 asm on.
  # No libnuma on illumos (nixpkgs: numaSupport Linux only). The unit-test TestBench runs, as nixpkgs' checkPhase on x86_64.
  x265 = mkSrcPkg {
    pname = "x265"; version = "4.2";
    src = { url = "https://download.videolan.org/videolan/x265/x265_4.2.tar.gz";   # == nixpkgs bitbucket tarball (sha256); bitbucket S3 redirect broke builtin fetchurl
            sha256 = "40b1ea0453e0309f0eba934e0ddf533f8f6295966679e8894e8f1c1c8d5e1210"; };
    deps = [ world ]; nativeTools = [ cmake gnupatch nasm ] ++ hostTools;
    build = ''
      cd source
      patch -p1 < ${npPatch "x2/x265/darwin-__rdtsc.patch" "487231034c565d19d364df21b3a3f75a2ba570b1c13458753f2caea624da523b"} >&2
      patch -p1 < ${npPatch "x2/x265/gcc15-fixes.patch" "1cfbb25a2ff856d5182026bf74d3741a11de0ee23e07466863d872c082a2b230"} >&2
      patch -p1 < ${npPatch "x2/x265/fix-plt-rel.patch" "468ec7924ffcc0c446fbc657c86cd5b3d6723c2730cef80457e6d0d7a83c0932"} >&2
      ${anchor "cmake/Version.cmake" 1 "unknown"}
      sed -i -e 's/"unknown"/"4.2"/; s/"0\.0"/"4.2"/' cmake/Version.cmake
      # LINKER_OPTIONS "-Wl,-Bsymbolic,-znoexecstack" goes to libx265 and to the TestBench and x265 executables: illumos ld rejects
      # -znoexecstack (a GNU ld option; illumos makes no executable stack anyway) and -Bsymbolic on an executable (GNU ld ignores
      # it there), both ld: fatal (measured). -Bsymbolic stays on the shared library alone, by CMAKE_SHARED_LINKER_FLAGS below.
      ${anchor "CMakeLists.txt" 1 "-Wl,-Bsymbolic,-znoexecstack"}
      sed -i 's/ *list(APPEND LINKER_OPTIONS "-Wl,-Bsymbolic,-znoexecstack")//' CMakeLists.txt
      # x265cli.cpp calls alloca() with no <alloca.h> (glibc's <stdlib.h> declares it; illumos' only <alloca.h>, measured)
      ${anchor "x265cli.cpp" 1 "#include \"x265cli.h\""}
      sed -i 's/^#include "x265cli.h"$/#include <alloca.h>\n#include "x265cli.h"/' x265cli.cpp
      # nasm names each object's STT_FILE symbol after its input path as given, and cmake passes absolute sources, so libx265
      # named the build dir (measured); the wrapper hands nasm the path relative to its cwd (desktop/gtk/base.nix libjpeg-turbo's)
      printf '%s\n' '#!/usr/bin/bash' \
        'rel() { local d=$PWD up=; while [ "''${1#"$d"/}" = "$1" ]; do d=''${d%/*}; up=../$up; done; printf %s "$up''${1#"$d"/}"; }' \
        "a=(); for x in \"\$@\"; do case \"\$x\" in $W/*) x=\$(rel \"\$x\");; esac; a+=(\"\$x\"); done" \
        'exec ${nasm}/bin/nasm "''${a[@]}"' > "$W/nasm"
      chmod +x "$W/nasm"
      F="-DENABLE_ALPHA=ON -DENABLE_MULTIVIEW=ON -DENABLE_SCC_EXT=ON -Wno-dev -DDETAILED_CU_STATS=OFF -DCHECKED_BUILD=OFF -DENABLE_PPA=OFF
         -DENABLE_VTUNE=OFF -DWARNINGS_AS_ERRORS=OFF -DENABLE_LIBNUMA=OFF -DNASM_EXECUTABLE=$W/nasm -DLIB_INSTALL_DIR=lib/amd64
         -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_C_COMPILER=$CC -DCMAKE_CXX_COMPILER=$CXX
         -DCMAKE_IGNORE_PREFIX_PATH=/usr;/usr/local;/opt"
      S="-DHIGH_BIT_DEPTH=ON -DENABLE_CLI=OFF -DENABLE_SHARED=OFF -DEXPORT_C_API=OFF"
      cmake -S . -B ../b10 $F $S >&2; cmake -S . -B ../b12 $F $S -DMAIN12=ON >&2
      gmake -C ../b10 -j''${NIX_BUILD_CORES} >&2; gmake -C ../b12 -j''${NIX_BUILD_CORES} >&2
      mkdir -p ../b8; ln -s ../b10/libx265.a ../b8/libx265-10.a; ln -s ../b12/libx265.a ../b8/libx265-12.a
      cmake -S . -B ../b8 $F -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 '-DEXTRA_LIB=x265-10.a;x265-12.a' \
        -DEXTRA_LINK_FLAGS=-L. -DLINKED_10BIT=ON -DLINKED_12BIT=ON -DGIT_ARCHETYPE=ON -DENABLE_SHARED=ON -DHIGH_BIT_DEPTH=OFF \
        -DENABLE_HDR10_PLUS=ON -DENABLE_CLI=ON -DENABLE_TESTS=ON -DCMAKE_SHARED_LINKER_FLAGS=-Wl,-Bsymbolic >&2
      grep -q "^ENABLE_ASSEMBLY:BOOL=ON" ../b8/CMakeCache.txt || { echo "FATAL: x265 built without its asm" >&2; exit 1; }
      gmake -C ../b8 -j''${NIX_BUILD_CORES} >&2
      ( cd ../b8 && ./test/TestBench ) > "$W/tb.out" 2>&1 || { echo "FATAL: x265 TestBench" >&2; tail -20 "$W/tb.out" >&2; exit 1; }
      gmake -C ../b8 install >&2; rm -f "$out"/lib/amd64/*.a
      ${chk ''"$out/bin/x265" --version 2>&1'' "x265 \\[info\\]: HEVC encoder version 4\\.2"}
      ${chk ''"$out/bin/x265" --version 2>&1'' "8bit\\+10bit\\+12bit"}
      ${noBuildDir}
    '';
  };

  # libheif (LGPL-3.0+): the HEIF/HEIC/AVIF container library and its tools (heif-dec = heif-convert, heif-enc, heif-info,
  # heif-thumbnailer), cmake, on libde265 + x265 (HEVC), dav1d (AV1 decode), libjpeg-turbo, libpng and zlib, as nixpkgs. Not
  # built: rav1e and libaom (solnix has neither; AV1 encode), and the gdk-pixbuf loader (nixpkgs' `lib` output; the gdk-pixbuf
  # loader cache is a separate module solnix does not wire). Codecs are built in, not plugins (nixpkgs builds them in too).
  # shortcut: no AV1 encode (heif-enc -A) and no gdk-pixbuf loader; add rav1e/libaom and the loader when an app needs them.
  libheif = mkSrcPkg {
    pname = "libheif"; version = "1.23.7";
    src = { url = "https://github.com/strukturag/libheif/releases/download/v1.23.7/libheif-1.23.7.tar.gz";
            sha256 = "f7483e818503ea6224c8863e4a56ac02c7089021a98472c811c12aa19faf2475"; };
    deps = [ world libde265 x265 dav1d libjpeg-turbo libpng zlib ]; nativeTools = [ cmake pkgconf python3 ] ++ hostTools;
    build = ''
      ${cmakeB "-DWITH_GDK_PIXBUF=OFF -DWITH_EXAMPLE_HEIF_VIEW=OFF -DBUILD_TESTING=OFF -DWITH_AOM_DECODER=OFF -DWITH_AOM_ENCODER=OFF -DWITH_RAV1E=OFF -DWITH_DAV1D=ON -DWITH_DAV1D_PLUGIN=OFF -DWITH_LIBDE265_PLUGIN=OFF -DWITH_X265_PLUGIN=OFF -DWITH_JPEG_DECODER=ON -DWITH_JPEG_ENCODER=ON -DWITH_LIBSHARPYUV=OFF -DENABLE_PLUGIN_LOADING=OFF"}
      ${found "LIBDE265_LIBRARY" libde265} ; ${found "X265_LIBRARY" x265} ; ${found "DAV1D_LIBRARY" dav1d} ; ${found "JPEG_LIBRARY_RELEASE" libjpeg-turbo}
      # nixpkgs' postInstall: the thumbnailer entry runs heif-thumbnailer by store path
      f="$out/share/thumbnailers/heif.thumbnailer"
      ${anchor "\"$f\"" 1 "TryExec=heif-thumbnailer"}
      sed -i -e "s|TryExec=heif-thumbnailer|TryExec=$out/bin/heif-thumbnailer|" -e "s|^Exec=heif-thumbnailer|Exec=$out/bin/heif-thumbnailer|" "$f"
      grep -q "^Exec=$out/bin/heif-thumbnailer " "$f" || { echo "FATAL: libheif thumbnailer Exec" >&2; exit 1; }
      [ -L "$out/bin/heif-convert" ] || [ -x "$out/bin/heif-convert" ] || { echo "FATAL: libheif: no heif-convert" >&2; exit 1; }
      ${chk ''"$out/bin/heif-info" examples/example.heic'' "image: 1280x854"}
      # HEVC decode (libde265): the upstream sample to PNG; then a lossless HEVC (x265) round trip of a PNG
      "$out/bin/heif-convert" examples/example.heic "$W/a.png" >&2
      # example.heic holds two images, so heif-convert writes a-1.png and a-2.png; the round trip takes the first
      [ -f "$W/a-1.png" ] && [ -f "$W/a-2.png" ] || { echo "FATAL: heif-convert did not write a-1.png/a-2.png" >&2; ls "$W" >&2; exit 1; }
      "$out/bin/heif-enc" -L -o "$W/b.heic" "$W/a-1.png" >&2 && "$out/bin/heif-convert" "$W/b.heic" "$W/b.png" >&2
      ${chk ''"$out/bin/heif-info" "$W/b.heic"'' "image: 1280x854"}
      # lossless: the decoded pixels of the PNG round trip equal the first decode (libpng's IDAT may differ, the pixels may not)
      printf 'import zlib,struct,sys\ndef px(p):\n d=open(p,"rb").read(); i=8; z=b""\n while i<len(d):\n  n=struct.unpack(">I",d[i:i+4])[0]; t=d[i+4:i+8]\n  if t==b"IHDR": hd=d[i+8:i+8+n]\n  if t==b"IDAT": z+=d[i+8:i+8+n]\n  i+=12+n\n return hd,zlib.decompress(z)\nprint("same" if px(sys.argv[1])==px(sys.argv[2]) else "differ")\n' > "$W/px.py"
      ${chk ''python3 "$W/px.py" "$W/a-1.png" "$W/b.png"'' "^same$"}
      ${noBuildDir}
    '';
  };

  # jbig2dec (AGPL-3.0): the JBIG2 decoder MuPDF links, autotools, nixpkgs' CVE-2026-38076 fix. nixpkgs runs ./autogen.sh on the
  # tag archive; the release tarball (the same code, with the configure upstream's autogen.sh generates) is used here, so no
  # autotools run. The check runs upstream's C unit tests (gmake check minus the python driver, which reads test files the
  # tarball does not ship) and decodes the bundled Annex H stream, the JBIG2 spec's own sample page.
  jbig2dec = mkSrcPkg {
    pname = "jbig2dec"; version = "0.20";
    src = { url = "https://github.com/ArtifexSoftware/jbig2dec/releases/download/0.20/jbig2dec-0.20.tar.gz";
            sha256 = "7b63ff6470289547e7a3a0f145cb8ea6c2afffdd65645b7d87d3b7febc96fb3a"; };
    deps = [ world libpng ]; nativeTools = [ gnupatch pkgconf ] ++ hostTools;
    build = ''
      patch -p1 < ${fetch "https://github.com/ArtifexSoftware/jbig2dec/commit/cc37d0931aa71582f7128736a068c92cd8712d9b.patch" "17db3ccd56a1849356f0084028dc81d88653617824621d9568766130674e1068"} >&2
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static >&2
      gmake -j''${NIX_BUILD_CORES} >&2
      gmake check TESTS="test_sha1 test_huffman test_arith" >&2
      gmake install >&2
      "$out/bin/jbig2dec" -t pbm -o "$W/h.pbm" annex-h.jbig2 >&2
      ${chk ''head -2 "$W/h.pbm" | tr '\n' ' ' '' "^P4 64 56 $"}
      ${chk ''"$out/bin/jbig2dec" --version'' "jbig2dec 0\\.20"}
      ${noBuildDir}
    '';
  };

  # gumbo (Apache-2.0): the HTML5 parser MuPDF's HTML/EPUB reader links, 0.14.1 from Codeberg (the gumbo-parser fork nixpkgs
  # follows), autotools from the tag (autoreconf), as nixpkgs. No gtest unit tests (nixpkgs runs none); the check parses a
  # document through the installed library.
  gumbo = mkSrcPkg {
    pname = "gumbo"; version = "0.14.1";
    src = { url = "https://codeberg.org/gumbo-parser/gumbo-parser/archive/0.14.1.tar.gz";
            sha256 = "ba5d13b9b508ec693613b3b61518163aced38f8e885f7e28dc047348a4e61365"; };
    deps = [ world ]; nativeTools = autoreconfTools ++ [ pkgconf ] ++ hostTools;
    build = ''
      ${autoreconf}
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-examples >&2
      gmake -j''${NIX_BUILD_CORES} >&2; gmake install >&2
      ${tprog ''#include <gumbo.h>
#include <stdio.h>
int main(void){ GumboOutput *o = gumbo_parse("<p class=x>solnix<b>gumbo");
GumboNode *body = o->root->v.element.children.data[1]; GumboNode *p = body->v.element.children.data[0];
GumboNode *t = p->v.element.children.data[0];
printf("ok %s %s %d\n", gumbo_normalized_tagname(p->v.element.tag), t->v.text.text, p->v.element.children.length);
gumbo_destroy_output(&kGumboDefaultOptions, o); return 0; }'' "-lgumbo"}
      ${chk ''"$W/t"'' "^ok p solnix 2$"}
      ${noBuildDir}
    '';
  };

  # mupdf (AGPL-3.0): the PDF/XPS/EPUB/CBZ renderer, libmupdf + mutool, shared, nixpkgs' USE_SYSTEM_LIBS=yes (freetype,
  # harfbuzz, openjpeg, jbig2dec, libjpeg-turbo, gumbo and zlib from the store; lcms2mt, mujs and extract stay bundled, as in
  # nixpkgs: they are MuPDF's own forks) and its mupdf.pc. Departures, each one of nixpkgs' own switches: no X11 and no GL
  # viewer (enableX11/enableGL false: COSMIC is Wayland, and the mupdf-x11/mupdf-gl viewers would only pull libX11 and freeglut),
  # no curl (enableCurl false: that is mupdf-x11's progressive HTTP loading), brotli bundled (solnix's brotli is the nix chain's,
  # not a public attr). The check draws a page with mutool and checks its pixels, and a C program opens the PDF through libmupdf.
  mupdf = mkSrcPkg {
    pname = "mupdf"; version = "1.28.5";
    src = { url = "https://mupdf.com/downloads/archive/mupdf-1.28.5-source.tar.gz";
            sha256 = "98a5c10cda20c3992cdf76ff6b2a1149c32bd79cc796d3f703230b1185b7e934"; };
    # glib, pcre2 and freetype's private set: harfbuzz.pc's and freetype2.pc's Requires(.private), which pkg-config resolves
    deps = [ world freetype harfbuzz openjpeg jbig2dec libjpeg-turbo gumbo zlib ]; linkDeps = [ glib pcre2 ] ++ ftPriv;
    nativeTools = [ pkgconf python3 ] ++ hostTools;
    build = ''
      # nixpkgs' preConfigure, plus the two bundled copies its buildInputs replace too (gumbo; freeglut, with no GL)
      for d in curl freetype glfw harfbuzz jbig2dec libjpeg openjpeg zlib gumbo-parser freeglut; do
        [ -e thirdparty/$d ] && find thirdparty/$d -depth -delete; done
      # OS=SunOS takes Makerules' generic Unix arm. Three of its GNU-toolchain assumptions are illumos-wrong (each measured):
      # USE_ARGUMENT_FILE (GNU make >= 4) hands ar an @file, which illumos ar does not read; LDREMOVEUNREACH is
      # -Wl,--gc-sections, which illumos ld rejects (left empty: no section GC, a larger library); and the non-Linux LIB_LDFLAGS sets
      # no soname, so the library is named as Linux names it ($(notdir $@), libmupdf.so.28.5), by -h.
      M=(prefix="$out" libdir="$out/lib/amd64" shared=yes USE_SYSTEM_LIBS=yes USE_SYSTEM_BROTLI=no HAVE_X11=no HAVE_GLUT=no
         HAVE_CURL=no build=release verbose=yes CC="$CC" CXX="$CXX" OS=SunOS USE_ARGUMENT_FILE=no
         LDREMOVEUNREACH= 'LIB_LDFLAGS=-shared -Wl,-h,$(notdir $@)')
      gmake -j''${NIX_BUILD_CORES} "''${M[@]}" >&2
      gmake "''${M[@]}" install-libs install-apps install-docs >&2
      elfdump -d "$out/lib/amd64/libmupdf.so.28.5" | grep -q "SONAME.*libmupdf\.so\.28\.5" || { echo "FATAL: libmupdf soname" >&2; exit 1; }
      find "$out/share/doc" -depth -delete
      # nixpkgs' postInstall: a pkg-config file (upstream installs none)
      mkdir -p "$out/lib/amd64/pkgconfig"
      cat > "$out/lib/amd64/pkgconfig/mupdf.pc" <<EOF
prefix=$out
libdir=$out/lib/amd64
includedir=$out/include

Name: mupdf
Description: Library for rendering PDF documents
Version: 1.28.5
Libs: -L$out/lib/amd64 -lmupdf
Cflags: -I$out/include
EOF
      # the store libraries, not bundled copies: libmupdf NEEDs each one
      for l in libfreetype libharfbuzz libopenjp2 libjbig2dec libjpeg libgumbo libz; do
        elfdump -d "$out/lib/amd64/libmupdf.so.28.5" | grep -q "NEEDED.*$l\." || { echo "FATAL: libmupdf does not link $l" >&2; exit 1; }
      done
      ${chk ''"$out/bin/mutool" -v 2>&1'' "mutool version 1\\.28\\.5"}
      # a one-page PDF, with a real xref table: a red square, x 10..60 and y 40..90 in PDF space (top-down rows 10..60), on a
      # 100x100 page, drawn at 72 dpi
      printf '%s\n' 'import sys' 'c = b"1 0 0 rg 10 40 50 50 re f"' \
        'objs = [b"<</Type/Catalog/Pages 2 0 R>>", b"<</Type/Pages/Kids[3 0 R]/Count 1>>",' \
        '        b"<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]/Contents 4 0 R>>",' \
        '        b"<</Length %d>>stream\n" % len(c) + c + b"\nendstream"]' \
        'out = b"%PDF-1.4\n"; offs = []' \
        'for n, o in enumerate(objs, 1): offs.append(len(out)); out += b"%d 0 obj\n" % n + o + b"\nendobj\n"' \
        'x = len(out); out += b"xref\n0 %d\n0000000000 65535 f \n" % (len(objs) + 1)' \
        'out += b"".join(b"%010d 00000 n \n" % o for o in offs)' \
        'out += b"trailer\n<</Size %d/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n" % (len(objs) + 1, x)' \
        'open(sys.argv[1], "wb").write(out)' > "$W/mkpdf.py"
      python3 "$W/mkpdf.py" "$W/t.pdf"
      "$out/bin/mutool" draw -q -c rgb -r 72 -o "$W/t.pnm" "$W/t.pdf" 1 >&2
      # P6 header, then 3 bytes a pixel: (30,30) red, (90,90) white
      printf '%s\n' 'import sys' 'd = open(sys.argv[1], "rb").read().split(b"\n", 3)' 'px = d[3]' \
        'print(d[0].decode(), d[1].decode(), px[(30*100+30)*3:(30*100+30)*3+3].hex(), px[(90*100+90)*3:(90*100+90)*3+3].hex())' > "$W/px.py"
      ${chk ''python3 "$W/px.py" "$W/t.pnm"'' "^P6 100 100 ff0000 ffffff$"}
      ${chk ''"$out/bin/mutool" info "$W/t.pdf"'' "Pages: 1"}
      ${tprog ''#include <mupdf/fitz.h>
#include <stdio.h>
int main(int c, char **v){ fz_context *x = fz_new_context(NULL, NULL, FZ_STORE_UNLIMITED); fz_register_document_handlers(x);
fz_document *d = fz_open_document(x, v[1]); fz_page *p = fz_load_page(x, d, 0); fz_rect r = fz_bound_page(x, p);
printf("ok %s %d %g %g\n", FZ_VERSION, fz_count_pages(x, d), r.x1, r.y1); fz_drop_page(x, p); fz_drop_document(x, d); fz_drop_context(x); return 0; }'' "-lmupdf"}
      ${chk ''"$W/t" "$W/t.pdf"'' "^ok 1\\.28\\.5 1 100 100$"}
      ${noBuildDir}
    '';
  };
}
