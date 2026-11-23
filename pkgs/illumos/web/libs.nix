# web/libs.nix -- the image, font and text libraries WebKitGTK links that solnix lacked (lane wk1): libjxl (JPEG XL), libavif
# (AVIF, dav1d decoder), hyphen (CSS hyphens: auto), a harfbuzz with ICU (WebKit's text shaping needs HarfBuzz::ICU; solnix's
# harfbuzz is ICU-less and stays so, as every harfbuzz user would move), and ruby + libyaml (WebKit's offlineasm and code
# generators are Ruby scripts, build-time only). nixpkgs 7f81d69's versions and flags; departures are commented.
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, tprog, mesonTools, mesonBuild, giNative, giSh
, fetch, ... }:
let
  inherit (base) zlib libxml2 openssl;
  inherit (base.nixChain) brotli;
  inherit (graphics) libffi;
  inherit (gtk) glib pcre2 freetype libpng libjpeg-turbo;
  inherit (cli) cmake gnupatch lcms2 libhwy libwebp giflib dav1d icu4c readline gdbm gmp6 python3;
  gh = repo: tag: sha256: fetch "https://codeload.github.com/${repo}/tar.gz/refs/tags/${tag}" sha256;
  ftPriv = [ zlib libpng brotli base.nixChain.bzip2 ];
  # cmake projects: the store cmake, store prefixes only (cli/c-qdeps.nix's cmakeB)
  cmakeB = extra: ''
    cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
      -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" ${extra} >&2
    cmake --build _b -j''${NIX_BUILD_CORES} >&2; cmake --install _b >&2
  '';
  # <cache var> <store prefix>: cmake found that dependency in the store, not a bundled copy (cli/c-qdeps.nix's found)
  found = var: prefix: ''grep -Eq "^${var}(:[A-Z]+)?=${prefix}/" _b/CMakeCache.txt || { echo "FATAL: ${var} not from ${prefix}" >&2; grep -E "^${var}" _b/CMakeCache.txt >&2; exit 1; }'';
in
rec {
  # libyaml (MIT): the YAML parser Ruby's psych extension binds (WebKit's GenerateSettings.rb and GeneratePreferences.rb read
  # YAML). autotools, shared. The check parses a document with a mapping.
  libyaml = mkSrcPkg {
    pname = "libyaml"; version = "0.2.5";
    src = fetch "https://github.com/yaml/libyaml/releases/download/0.2.5/yaml-0.2.5.tar.gz" "c642ae9b75fee120b2d96c712538bd2cf283228d2337df2cf2988e3c02678ef4";
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2; gmake install >&2
      ${tprog ''#include <yaml.h>
#include <stdio.h>
#include <string.h>
int main(void){ const char *d = "solnix: [1, 2]\n"; yaml_parser_t p; yaml_event_t e; int n = 0; yaml_parser_initialize(&p);
yaml_parser_set_input_string(&p, (const unsigned char *)d, strlen(d));
int end = 0; do { if (!yaml_parser_parse(&p, &e)) return 1; if (e.type == YAML_SCALAR_EVENT) n++; end = e.type == YAML_STREAM_END_EVENT; yaml_event_delete(&e); } while (!end);
printf("ok %s %d\n", yaml_get_version_string(), n); return 0; }'' "-lyaml"}
      ${chk ''"$W/t"'' "^ok 0\\.2\\.5 3$"}
    '';
  };

  # Ruby 3.4.11 (Ruby or BSD-2-Clause), nixpkgs' ruby_3_4, shared libruby, as a build tool: WebKit runs offlineasm (JavaScriptCore's
  # LLInt assembler) and its Settings/Preferences generators with it. Extensions it needs: yaml (psych, on libyaml), json,
  # digest, erb, fileutils, optparse, set, strscan, pathname (all in the tree). openssl, zlib, readline and gdbm extensions on,
  # as nixpkgs. No YJIT (needs Rust; nixpkgs turns it on), no docs (rdoc/ri: no install-doc, as nixpkgs' docSupport off is not
  # its default but nothing here reads them), no jemalloc. --with-baseruby=no: the tarball ships its generated files. The
  # check runs the YAML, JSON, digest and erb paths WebKit's generators use.
  ruby = mkSrcPkg {
    pname = "ruby"; version = "3.4.11";
    src = fetch "https://cache.ruby-lang.org/pub/ruby/3.4/ruby-3.4.11.tar.gz" "5c22be44524312b3d433d68739bcc530633b1da5ef8ba0afa0a37680da17d3de";
    deps = [ world libyaml openssl zlib readline gdbm libffi gmp6 ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --enable-shared --disable-install-doc --disable-yjit --disable-dtrace \
        --with-baseruby=no --without-jemalloc --with-openssl-dir=${openssl} --with-libyaml-dir=${libyaml} \
        --with-readline-dir=${readline} --with-gmp-dir=${gmp6} >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2; gmake install >&2
      ${chk ''"$out/bin/ruby" --version'' "^ruby 3\\.4\\.11"}
      ${chk ''"$out/bin/ruby" -e 'require "yaml"; require "json"; require "digest/sha1"; require "erb"; require "openssl"; require "set"; require "strscan"; h = YAML.load("a: [1, 2]"); puts "ok #{h.to_json} #{Digest::SHA1.hexdigest("x")[0, 8]} #{ERB.new("<%= 6 * 7 %>").result} #{OpenSSL::VERSION != nil}"' '' "^ok \\{\"a\":\\[1,2\\]\\} 11f6ad8e 42 true$"}
    '';
  };

  # hyphen (GPL-2.0 / LGPL-2.1 / MPL-1.1): Hunspell's hyphenation library (WebKit's CSS hyphens: auto). autotools; as nixpkgs,
  # no en_US dictionary installed (only the library, substrings.pl and the header). The check hyphenates a word with the
  # tarball's en_US patterns.
  hyphen = mkSrcPkg {
    pname = "hyphen"; version = "2.8.8";
    src = fetch "https://sourceforge.net/projects/hunspell/files/Hyphen/2.8/hyphen-2.8.8.tar.gz" "304636d4eccd81a14b6914d07b84c79ebb815288c76fe027b9ebff6ff24d5705";
    deps = [ world ]; nativeTools = [ cli.perl gnupatch cli.gawk ] ++ hostTools;
    build = ''
      # lig.awk (the en_US patterns the check reads) calls gensub(): GNU awk, not the world's nawk
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static AWK=gawk >&2
      gmake -j''${NIX_BUILD_CORES:-8} >&2
      gmake install-libLTLIBRARIES install-binSCRIPTS install-includeHEADERS >&2
      sed -i "1s@^#!.*perl.*@#!${cli.perl}/bin/perl@" "$out/bin/substrings.pl"
      ${tprog ''#include <hyphen.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int c, char **v){ HyphenDict *d = hnj_hyphen_load(v[1]); if (!d) return 1; const char *w = "hyphenation"; int n = strlen(w);
char *h = calloc(n + 5, 1), *hw = calloc(2 * n, 1); char **rep = NULL; int *pos = NULL, *cut = NULL;
hnj_hyphen_hyphenate2(d, w, n, h, hw, &rep, &pos, &cut); printf("ok %s\n", hw); return 0; }'' "-lhyphen"}
      ${chk ''"$W/t" hyph_en_US.dic'' "^ok hy=phen=ation$"}
    '';
  };

  # harfbuzz 13.2.1 with ICU, NixOS's harfbuzzFull name and role (nixpkgs builds webkitgtk on harfbuzzFull): solnix's harfbuzz
  # (desktop/gtk/base.nix) with -Dicu=enabled, as its own attr so no other harfbuzz user moves; cairo, graphite2 and the GIR
  # stay off here (WebKit needs libharfbuzz-icu, nothing else of harfbuzzFull's extras). Same tarball and flags as the base
  # attr otherwise. The check shapes a word and maps an ICU script code to a harfbuzz script.
  harfbuzzFull = mkSrcPkg {
    pname = "harfbuzz-full"; version = "13.2.1";
    src = fetch "https://github.com/harfbuzz/harfbuzz/releases/download/13.2.1/harfbuzz-13.2.1.tar.xz" "6695da3eb7e1be0aa3092fe4d81433a33b47f4519259c759d729e3a9a55c1429";
    deps = [ world glib freetype icu4c ]; linkDeps = [ pcre2 libffi ] ++ ftPriv;
    nativeTools = [ glib ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      ${mesonBuild "-Dcairo=disabled -Dchafa=disabled -Dicu=enabled -Dgraphite=disabled -Dgraphite2=disabled -Dintrospection=disabled -Ddocs=disabled -Dtests=disabled -Dbenchmark=disabled -Dglib=enabled -Dgobject=enabled -Dfreetype=enabled -Draster=disabled '-Dc_link_args=-lm' '-Dcpp_link_args=-lm'"}
      [ -f "$out/lib/amd64/libharfbuzz-icu.so.0" ] && [ -f "$out/lib/amd64/pkgconfig/harfbuzz-icu.pc" ] || { echo "FATAL: no harfbuzz-icu" >&2; exit 1; }
      "$out/bin/hb-shape" test/api/fonts/OpenSans-Regular.ttf 'fi' | grep -q '^\[' || { echo "FATAL: hb-shape" >&2; exit 1; }
      ${tprog ''#include <hb-icu.h>
#include <stdio.h>
int main(void){ char t[5] = { 0 }; hb_tag_to_string(hb_script_to_iso15924_tag(hb_icu_script_to_script(USCRIPT_GREEK)), t); printf("ok %s %s\n", hb_version_string(), t); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs harfbuzz-icu)"}
      ${chk ''"$W/t"'' "^ok 13\\.2\\.1 Grek$"}
    '';
  };

  # libjxl 0.11.2 (BSD-3-Clause): the JPEG XL codec, cmake, as nixpkgs on the store brotli, highway and lcms2 (FORCE_SYSTEM_*,
  # no skcms), libpng/libjpeg-turbo/giflib/libwebp for the tools. Departures: no gdk-pixbuf plugin (nixpkgs on; WebKit decodes
  # through libjxl itself), no OpenEXR, no tcmalloc, no docs/man pages (asciidoc, doxygen), no jpegli, benchmark, examples or
  # tests (gtest/sjpeg submodules: the release archive has none). The jxl.version script goes through ../version-script-mapfile.sh.
  # The check round-trips a PNG through cjxl lossless and djxl, comparing pixels.
  libjxl = mkSrcPkg {
    pname = "libjxl"; version = "0.11.2";
    src = gh "libjxl/libjxl" "v0.11.2" "ab38928f7f6248e2a98cc184956021acb927b16a0dee71b4d260dc040a4320ea";
    deps = [ world brotli libhwy lcms2 libpng libjpeg-turbo giflib libwebp zlib ]; nativeTools = [ cmake pkgconf python3 ] ++ hostTools;
    build = ''
      # jxl.version exports Jxl* and hides extern "C++" *std::*, which the mapfile shim refuses (no C++ blocks); with Jxl* the
      # only global, a bare `local: *` hides the same names, so the script is rewritten to that before the shim reads it
      ${anchor "lib/jxl/jxl.version" 1 "*std::*;"}
      printf 'JXL_0 {\n  global:\n    Jxl*;\n  local:\n    *;\n};\n' > lib/jxl/jxl.version
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${cmakeB "-DBUILD_SHARED_LIBS=ON -DBUILD_TESTING=OFF -DJPEGXL_FORCE_SYSTEM_BROTLI=ON -DJPEGXL_FORCE_SYSTEM_HWY=ON -DJPEGXL_FORCE_SYSTEM_LCMS2=ON -DJPEGXL_ENABLE_SKCMS=OFF -DJPEGXL_ENABLE_PLUGINS=OFF -DJPEGXL_ENABLE_OPENEXR=OFF -DJPEGXL_ENABLE_TCMALLOC=OFF -DJPEGXL_ENABLE_DOXYGEN=OFF -DJPEGXL_ENABLE_MANPAGES=OFF -DJPEGXL_ENABLE_JPEGLI=OFF -DJPEGXL_ENABLE_BENCHMARK=OFF -DJPEGXL_ENABLE_EXAMPLES=OFF -DJPEGXL_ENABLE_SJPEG=OFF -DJPEGXL_ENABLE_JNI=OFF -DJPEGXL_BUNDLE_LIBPNG=OFF"}
      ${found "HWY_INCLUDE_DIR" libhwy} ; ${found "LCMS2_INCLUDE_DIR" lcms2}
      printf 'P6\n4 2\n255\n' > "$W/a.ppm"; printf '\377\000\000\000\377\000\000\000\377\377\377\377\000\000\000\200\200\200\001\002\003\375\376\377' >> "$W/a.ppm"
      "$out/bin/cjxl" -d 0 "$W/a.ppm" "$W/a.jxl" >&2 && "$out/bin/djxl" "$W/a.jxl" "$W/b.ppm" >&2
      cmp "$W/a.ppm" "$W/b.ppm" || { echo "FATAL: libjxl lossless round trip" >&2; exit 1; }
      ${chk ''"$out/bin/jxlinfo" "$W/a.jxl"'' "4x2"}
    '';
  };

  # libavif 1.4.2 (BSD-2-Clause): AVIF images, cmake, shared, with dav1d as the decoder (nixpkgs' choice) and libsharpyuv from
  # the store libwebp; libxml2 for the gain-map metadata, as nixpkgs. Departures: no aom encoder (nixpkgs links libaom: solnix
  # has none, and WebKit only decodes), no libyuv (nixpkgs on: an optional speed-up of the YUV conversion; libavif has its own
  # path), no gdk-pixbuf loader, apps or tests. The check decodes the source tree's 1x1 white AVIF.
  libavif = mkSrcPkg {
    pname = "libavif"; version = "1.4.2";
    src = gh "AOMediaCodec/libavif" "v1.4.2" "2b645287340ba5a631d268b551dc2d72bd73ac33335962dd36dcdb6d8366921d";
    deps = [ world dav1d libwebp libxml2 ]; linkDeps = [ zlib ]; nativeTools = [ cmake pkgconf ] ++ hostTools;
    build = ''
      ${cmakeB "-DBUILD_SHARED_LIBS=ON -DAVIF_CODEC_DAV1D=SYSTEM -DAVIF_CODEC_AOM=OFF -DAVIF_LIBYUV=OFF -DAVIF_LIBSHARPYUV=SYSTEM -DAVIF_LIBXML2=SYSTEM -DAVIF_BUILD_APPS=OFF -DAVIF_BUILD_TESTS=OFF -DAVIF_BUILD_GDK_PIXBUF=OFF"}
      ${tprog ''#include <avif/avif.h>
#include <stdio.h>
int main(int c, char **v){ avifDecoder *d = avifDecoderCreate(); avifImage *im = avifImageCreateEmpty(); avifResult r = avifDecoderReadFile(d, im, v[1]);
if (r != AVIF_RESULT_OK) { printf("decode: %s\n", avifResultToString(r)); return 1; } char cs[256]; avifCodecVersions(cs);
printf("ok %s %ux%u %s\n", avifVersion(), im->width, im->height, cs); return 0; }'' "-lavif"}
      ${chk ''"$W/t" tests/data/white_1x1.avif'' "^ok 1\\.4\\.2 1x1 .*dav1d"}
    '';
  };
}
