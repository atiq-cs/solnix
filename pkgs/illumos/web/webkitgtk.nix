# web/webkitgtk.nix -- WebKitGTK 2.54.3 for GTK 4 (API 6.0: webkitgtk-6.0, javascriptcoregtk-6.0, webkitgtk-web-process-extension-6.0),
# the browser engine under Hylki, GNOME Web-class apps and HTML help viewers (lane wk1). nixpkgs 7f81d69's webkitgtk_6_0 is the
# reference (2.54.1; 2.54.3 is the current stable and OpenIndiana's version). The illumos port is OpenIndiana's: oi-userland
# d87ae8ac's 47 patches (./webkitgtk-oi-patches.nix), all of which apply to 2.54.3; the GTK 3 / X11-only ones and OI's
# layout changes are left out (listed below with the reason). gcc (solnix's gcc 15), as OI; nixpkgs builds with clang.
#
# Flags against nixpkgs (Linux):
#  - no bubblewrap sandbox, no xdg-dbus-proxy, no seccomp (ENABLE_BUBBLEWRAP_SANDBOX is Linux-only upstream and off here by
#    default): WebKit's web processes run unsandboxed, as on the BSDs and OI. Lane sbx1 is designing illumos sandboxing.
#  - no libmanette (ENABLE_GAMEPAD), no geoclue (ENABLE_GEOLOCATION), no journald, no flite/spiel (ENABLE_SPEECH_SYNTHESIS):
#    none exists on solnix. No X11 target (solnix's GTK 4 is Wayland-only). No libbacktrace stack traces.
#  - libdrm and GBM off (USE_LIBDRM, USE_GBM): WebKit's DMA-BUF renderer paths need Linux dma-buf; OI turns both off and
#    renders through its EGL/shared-memory path (patches 25 and 43).
#  - bmalloc/libpas off (USE_SYSTEM_MALLOC), as OI: libpas has no illumos commit/decommit backend upstream (OI's patch 04
#    teaches pas_platform.h about Solaris but its Makefile still builds with the system malloc). JSC's JIT stays on.
#  - gstreamer: `media` (null = off) is the GStreamer set; without it there is no <video>, <audio>, Web Audio or WebCodecs.
#  - documentation (gi-docgen) off; introspection on; MiniBrowser and WebDriver off (nixpkgs ships WebKitWebDriver; nothing
#    on solnix runs it yet).
{ base, world, graphics, cli, gtk, apps, mkSrcPkg, hostTools, pkgconf, chk, giNative, giSh, fetch, fetchFile
, ruby, harfbuzzFull, libjxl, libavif, hyphen, libsoup_3, libsecret, libpsl, nghttp2, gnutls, p11-kit
, media ? null, ... }:
let
  inherit (base) zlib libxml2 openssl gettext;
  inherit (base.nixChain) brotli zstd bzip2 xz;
  inherit (graphics) wayland wayland-protocols libxkbcommon mesa libffi expat dbus pixman libdrm;
  inherit (gtk) glib pcre2 freetype fontconfig libpng libjpeg-turbo cairo pango gdk-pixbuf libepoxy at-spi2-core fribidi gperf;
  inherit (cli) cmake python3 perl bison flex gnupatch icu4c libwebp lcms2 libxslt sqlite libgcrypt libgpg-error libtasn1 woff2
    libhwy libidn2 libunistring nettle gmp6 libtiff libdeflate lerc;
  inherit (apps) gtk4 graphene enchant;
  # expat in deps (RUNPATH): the bundled Skia's SVG/XML parser links it, so libwebkitgtk NEEDs libexpat.so.1 (the GIR dump
  # failed to load it from linkDeps, measured)
  # gtk.harfbuzz in linkDeps for its HarfBuzz-0.0 GIR only (pango's and WebKit's GIRs include it): harfbuzzFull, the
  # library WebKit links, is built without introspection; the two are the same 13.2.1 source and API.
  oi = n: sha256: fetchFile "https://raw.githubusercontent.com/OpenIndiana/oi-userland/d87ae8ac684da737903fb5894675c2e55a950331/components/library/webkitgtk/patches/${n}" sha256;
  oiP = import ./webkitgtk-oi-patches.nix { inherit oi; };
  # Left out of OI's set: 02 and 15 move the libexec dir to webkit2gtk-4.1/ (OI's IPS layout; the GTK 4 build has its own
  # webkitgtk-6.0 dir); 29 empties the export map, which OI needs because it passes the map to illumos ld as-is (here the
  # version-script shim translates it, C++ names included, below); 34 (GTK 3 popup placement under X11); 39 (X11 Region);
  # 09 (claims "Linux x86_64" in the user agent, as OI's Firefox does: a policy choice WebKit's own quirks already handle).
  # 44 keeps: the GTK 4 cursor-scale path fails to compile with gcc (OI's message), and the GTK 4 build reaches it.
  skip = [ "02-ld-mapfile.patch" "09-user-agent-quirks.patch" "15-libexec-runtime-patch.patch" "29-mapfile.patch"
           "34-popup-placement.patch" "39-x11-use-Region.patch" ];
  patches = map (n: oiP.${n}) (builtins.filter (n: !(builtins.elem n skip)) (builtins.attrNames oiP));
  onoff = b: if b then "ON" else "OFF";
  jscKey = builtins.substring 0 16 (builtins.hashString "sha256" (toString patches));
  gst = media != null;
in
mkSrcPkg {
  pname = "webkitgtk"; version = "2.54.3";
  src = fetch "https://webkitgtk.org/releases/webkitgtk-2.54.3.tar.xz" "2779c1b46f88762e8400650271ba14452dc4e30b37059981552d8b562b7d0862";
  deps = [ world gtk4 glib cairo pango harfbuzzFull fontconfig freetype gdk-pixbuf libepoxy at-spi2-core wayland libxkbcommon mesa
           libsoup_3 libsecret libpsl nghttp2 gnutls icu4c libwebp libavif cli.dav1d libjxl libhwy lcms2 woff2 brotli libxml2 libxslt sqlite
           libgcrypt libgpg-error libtasn1 hyphen enchant libpng libjpeg-turbo zlib libffi dbus graphene expat ]
    ++ (if gst then media.deps else [ ]);
  linkDeps = [ wayland-protocols pcre2 bzip2 zstd pixman fribidi libdrm libtiff libdeflate lerc xz libidn2 libunistring p11-kit
               nettle gmp6 openssl gtk.harfbuzz ] ++ giNative;
  nativeTools = [ cmake gtk.ninja python3 perl ruby bison flex gperf gettext glib wayland gnupatch pkgconf gtk.gtkTools ]
    ++ hostTools ++ giNative;
  build = ''${giSh}
    export CHARSET=UTF-8 PYTHONDONTWRITEBYTECODE=1 GI_SCANNER_DISABLE_CACHE=1
    for p in ${builtins.concatStringsSep " " patches}; do patch -p1 < "$p" >&2; done
    # OI's 08-bytecode-version.patch sends illumos (no NT_GNU_BUILD_ID note) to JSC's fallback cache version, a hash of
    # __TIMESTAMP__: the patched file's mtime, so every build differed in those 4 bytes (nix-store --check, measured).
    # The version and a hash of the patch set instead (what can change the bytecode format here). Not $out: a non-sandboxed
    # --check build runs under a temporary path, and Nix rewrites that path's string afterwards but not a hash of it.
    f=Source/JavaScriptCore/runtime/JSCBytecodeCacheVersion.cpp
    [ "$(grep -c 'computeHash(__TIMESTAMP__)' $f)" = 1 ] || { echo "FATAL: JSC cache version anchor" >&2; exit 1; }
    sed -i "s|computeHash(__TIMESTAMP__)|computeHash(\"webkitgtk-2.54.3-${jscKey}\")|" $f
    # cmake takes CMAKE_SYSTEM_PROCESSOR from uname -p, which is i386 on illumos for a 64-bit build too (and a -D on the command
    # line is overwritten by its platform probe): WebKit then picked WTF_CPU_X86, whose defaults are the C loop interpreter (no
    # JIT, no WebAssembly; measured). A 64-bit SunOS build is x86_64, as cli's ggml recipe maps it.
    f=Source/cmake/WebKitCommon.cmake
    [ "$(grep -c 'LOWERCASE_CMAKE_SYSTEM_PROCESSOR MATCHES "(x64|x86_64|amd64)")' $f)" = 1 ] || { echo "FATAL: WebKitCommon CPU anchor" >&2; exit 1; }
    sed -i 's/LOWERCASE_CMAKE_SYSTEM_PROCESSOR MATCHES "(x64|x86_64|amd64)")/LOWERCASE_CMAKE_SYSTEM_PROCESSOR MATCHES "(x64|x86_64|amd64)" OR (CMAKE_SYSTEM_NAME STREQUAL "SunOS" AND CMAKE_SIZEOF_VOID_P EQUAL 8 AND LOWERCASE_CMAKE_SYSTEM_PROCESSOR STREQUAL "i386"))/' $f
    # webkitglib-symbols.map (jsc_*, webkit_*, wpe_* and five C++ entry points the auxiliary processes call): the shim turns it
    # into an illumos mapfile, so libwebkitgtk exports what it does on Linux; its extern "C++" block is rewritten to the
    # mangled names first (the shim takes C names only; c++filt of these five is the block's text)
    m=Source/WebKit/webkitglib-symbols.map
    [ "$(grep -c '"WebKit::' $m)" = 5 ] || { echo "FATAL: webkitglib-symbols.map anchors" >&2; exit 1; }
    sed -i -e '/extern "C++" {/d' -e '/^  };$/d' \
      -e 's|"WebKit::GPUProcessMain(int, char\*\*)";|_ZN6WebKit14GPUProcessMainEiPPc;|' \
      -e 's|"WebKit::NetworkProcessMain(int, char\*\*)";|_ZN6WebKit18NetworkProcessMainEiPPc;|' \
      -e 's|"WebKit::WebProcessMain(int, char\*\*)";|_ZN6WebKit14WebProcessMainEiPPc;|' \
      -e 's|"WebKit::WebProcessExtensionManager::initialize(WebKit::InjectedBundle\*, API::Object\*)";|_ZN6WebKit26WebProcessExtensionManager10initializeEPNS_14InjectedBundleEPN3API6ObjectE;|' \
      -e 's|"WebKit::WebProcessExtensionManager::singleton()";|_ZN6WebKit26WebProcessExtensionManager9singletonEv;|' $m
    ! grep -q 'WebKit::' $m || { echo "FATAL: webkitglib-symbols.map rewrite" >&2; cat $m >&2; exit 1; }
    # the mk-src-pkg wrappers put every dep's include dir first (-I): mesa's EGL/eglext.h shadowed ANGLE's bundled
    # Source/ThirdParty/ANGLE/include (PackedEnums.cpp: EGL_TEXTURE_RECTANGLE_ANGLE undeclared, measured), as in Firefox's
    # gfx/angle (desktop/gtk/firefox.nix). -isystem for the deps, NixOS's NIX_CFLAGS_COMPILE order: the tree's -I first.
    for w in "$(command -v $CC)" "$(command -v $CXX)"; do sed -i 's@ -I/nix/store/@ -isystem /nix/store/@g' "$w"; done
    # _GLIBCXX_ASSERTIONS (WebKit's default with libstdc++) puts the libstdc++ headers' __FILE__ in the assertion messages:
    # the libraries and jsc named the gcc store path (closure gate, measured). Mapped as mk-src-pkg's DBGMAP maps the debug
    # info (Firefox Nightly's fix, desktop/gtk/firefox.nix).
    for w in "$(command -v $CC)" "$(command -v $CXX)"; do sed -i "s@ -D_TS_ERRNO @ -D_TS_ERRNO -fmacro-prefix-map=$gcc=/build/gcc @" "$w"; done
    grep -q -- "-fmacro-prefix-map=$gcc=" "$(command -v $CXX)" || { echo "FATAL: c++ wrapper macro map" >&2; exit 1; }
    ! grep -q -- ' -I/nix/store/' "$(command -v $CXX)" && grep -q -- ' -isystem /nix/store/' "$(command -v $CXX)" || { echo "FATAL: c++ wrapper rewrite" >&2; exit 1; }
    "$BASH" ${../version-script-mapfile.sh} wrap
    # -Wl,--no-undefined is GNU ld's spelling (illumos ld: -z defs, which the mk-src-pkg wrapper's link already implies)
    grep -q -- '-Wl,--no-undefined ' Source/cmake/WebKitCompilerFlags.cmake || { echo "FATAL: --no-undefined anchor" >&2; exit 1; }
    sed -i 's/-Wl,--no-undefined /-Wl,-z,defs /' Source/cmake/WebKitCompilerFlags.cmake
    # No precompiled headers (CMake's switch; WebKit's DEVELOPER_MODE sets it too): a gcc .gch is a dump of the compiler's
    # heap and differs between runs, and every unit compiled against it inherits that in its debug info, so -debug did
    # not reproduce under --check (w12i, 4 distinct .gch from 30 rebuilds of ANGLE's).
    cmake -S . -B _b -G Ninja -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_INSTALL_LIBEXECDIR=libexec \
      -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_DISABLE_PRECOMPILE_HEADERS=ON \
      "-DCMAKE_SHARED_LINKER_FLAGS=-lsocket -lnsl" "-DCMAKE_EXE_LINKER_FLAGS=-lsocket -lnsl" \
      -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" \
      -DPORT=GTK -DUSE_GTK4=ON -DENABLE_INTROSPECTION=ON -DENABLE_DOCUMENTATION=OFF -DENABLE_MINIBROWSER=OFF -DENABLE_WEBDRIVER=OFF \
      -DENABLE_X11_TARGET=OFF -DENABLE_WAYLAND_TARGET=ON -DENABLE_BUBBLEWRAP_SANDBOX=OFF -DENABLE_GAMEPAD=OFF -DENABLE_GEOLOCATION=OFF \
      -DENABLE_JOURNALD_LOG=OFF -DENABLE_SPEECH_SYNTHESIS=OFF -DUSE_LIBBACKTRACE=OFF -DUSE_LIBDRM=OFF -DUSE_GBM=OFF \
      -DUSE_SYSPROF_CAPTURE=OFF -DUSE_SYSTEM_SYSPROF_CAPTURE=OFF -DUSE_SYSTEM_UNIFDEF=OFF -DUSE_SYSTEM_MALLOC=ON \
      -DUSE_LIBSECRET=ON -DUSE_LIBHYPHEN=ON -DUSE_JPEGXL=ON -DUSE_AVIF=ON -DUSE_WOFF2=ON -DUSE_LCMS=ON -DENABLE_SPELLCHECK=ON \
      -DENABLE_WEB_RTC=OFF -DUSE_GSTREAMER=${onoff gst} -DUSE_GSTREAMER_WEBRTC=OFF -DUSE_GSTREAMER_TRANSCODER=OFF \
      -DUSE_GSTREAMER_GL=${onoff gst} -DENABLE_MEDIA_STREAM=OFF -DENABLE_MEDIA_RECORDER=OFF \
      -DRuby_EXECUTABLE=${ruby}/bin/ruby -DPython_EXECUTABLE=${python3}/bin/python3 -DPERL_EXECUTABLE=${perl}/bin/perl >&2
    # (-lsocket -lnsl above, as OI's LDFLAGS: WebKit's IPC calls socketpair(), which on illumos lives in libsocket)
    # the JIT tiers on (x86_64's defaults), the C loop interpreter off
    grep -E '^ENABLE_(JIT|FTL_JIT|DFG_JIT|C_LOOP|WEBASSEMBLY):' _b/CMakeCache.txt >&2 || true
    grep -q '^ENABLE_C_LOOP:BOOL=OFF' _b/CMakeCache.txt || { echo "FATAL: JSC built as the C loop interpreter" >&2; exit 1; }
    ninja -C _b -j''${NIX_BUILD_CORES:-8} >&2
    ninja -C _b install >&2
    for l in libwebkitgtk-6.0.so.4 libjavascriptcoregtk-6.0.so.1; do [ -e "$out/lib/amd64/$l" ] || { echo "FATAL: no $l" >&2; ls "$out/lib/amd64" >&2; exit 1; }; done
    for x in WebKitWebProcess WebKitNetworkProcess; do [ -x "$out/libexec/webkitgtk-6.0/$x" ] || { echo "FATAL: no $x" >&2; exit 1; }; done
    # exports: the C API and the five entry points, nothing else of WebCore/JSC's C++ (the map's local: *)
    /usr/bin/elfdump -s -N .dynsym "$out/lib/amd64/libwebkitgtk-6.0.so.4" | awk '$5 == "GLOB" && $8 != "UNDEF" { print $NF }' > "$W/exp"
    grep -q '^webkit_web_view_new$' "$W/exp" && grep -q '^_ZN6WebKit14WebProcessMainEiPPc$' "$W/exp" \
      && ! grep -v -E '^(webkit_|jsc_|wpe_|_ZN6WebKit|_end$|_etext$|_edata$|_DYNAMIC$|_GLOBAL_OFFSET_TABLE_$|_PROCEDURE_LINKAGE_TABLE_$|_init$|_fini$|_lib_version$)' "$W/exp" | grep . \
      || { echo "FATAL: libwebkitgtk-6.0 exports" >&2; grep -v -E '^(webkit_|jsc_)' "$W/exp" | head >&2; exit 1; }
    # JavaScriptCore runs JIT code: a JS loop hot enough for the baseline and DFG tiers, through the GLib API (jsc_context)
    cat > "$W/t.c" <<'TPROG'
#include <jsc/jsc.h>
#include <stdio.h>
int main(void){ JSCContext *c = jsc_context_new();
JSCValue *v = jsc_context_evaluate(c, "function f(n) { let s = 0; for (let i = 0; i < n; i++) s = (s + i * 7) % 1000003; return s; } let s = 0; for (let k = 0; k < 400; k++) s = (s + f(20000)) % 1000003; [s, typeof WebAssembly].join(' ')", -1);
char *r = jsc_value_to_string(v); printf("ok %u.%u.%u %s\n", jsc_get_major_version(), jsc_get_minor_version(), jsc_get_micro_version(), r); return 0; }
TPROG
    "$CC" "$W/t.c" -o "$W/t" -Wl,-R,"$out/lib/amd64" $(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs javascriptcoregtk-6.0)
    ${chk ''"$W/t"'' "^ok 2\\.54\\.3 [0-9]+ object$"}
    # the JIT is really on: the DFG or FTL tier reports optimizing the hot loop (JSC's own dataLog, on stderr), the interpreter
    # agrees on the value, and both runs are timed into the log
    ${chk ''JSC_reportCompileTimes=1 "$W/t" 2>&1 | grep -E "^Optimized .* using (DFG|FTL)"'' "^Optimized "}
    a=$("$W/t"); b=$(JSC_useJIT=false "$W/t"); [ "$a" = "$b" ] || { echo "FATAL: JIT and LLInt disagree: $a / $b" >&2; exit 1; }
    t0=$(date +%s%N); "$W/t" > /dev/null; t1=$(date +%s%N); JSC_useJIT=false "$W/t" > /dev/null; t2=$(date +%s%N)
    echo "JIT-TIMING: jit $(( (t1 - t0) / 1000000 )) ms, llint $(( (t2 - t1) / 1000000 )) ms" >&2
  '';
}
