# apps/gtk4.nix -- GTK 4 and libadwaita, the toolkit the GTK 4 apps in the maintainer's nix-config (celluloid, gthumb, epiphany)
# build on, with what they need that solnix lacked: wayland-protocols 1.49 (GTK 4.22's floor is 1.44; graphics/ has 1.38), graphene
# (GTK 4's geometry), sassc + libsass (libadwaita's stylesheet), and the appstream chain libadwaita links for its About dialog
# (libfyaml, libxmlb, appstream 1.1). A new file, so no served drv moves: graphics' wayland 1.23.1 and wayland-protocols 1.38 stay
# as they are (Mesa and all of COSMIC link them). Versions are the x86 queue's targets or nixpkgs 7f81d69's; sources pinned by
# sha256, equal to nixpkgs' flat (or, for a GitHub tag archive, NAR) hash. x86 only, store-only, introspection off (the GI tier is
# held for the graphics wave that turns introspection on in glib/gtk3/pango, as NixOS has it).
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, tprog, autoreconfTools, autoreconf, mesonTools
, mesonBuild, ... }:
let
  inherit (base) zlib libxml2 gettext;
  inherit (base.nixChain) curl xz zstd bzip2 brotli;
  inherit (graphics) wayland libxkbcommon mesa libdrm pixman libffi expat dbus;
  inherit (gtk) glib pcre2 libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy at-spi2-core;
  inherit (cli) libtiff libdeflate lerc libwebp;
  inherit (gtk) gperf;
  fetch = url: sha256: { inherit url sha256; };
  gnome = path: fetch "https://download.gnome.org/sources/${path}";
  gh = repo: tag: sha256: fetch "https://codeload.github.com/${repo}/tar.gz/refs/tags/${tag}" sha256;
  # a patch file, fetched once by Nix (a builtin:fetchurl FOD), by sha256
  fetchPatch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # The .pc Requires.private chains a pkg-config lookup through gtk4, pango, cairo and libtiff walks (headers and link-time only).
  pcPriv = [ pcre2 libffi zlib libpng libjpeg-turbo bzip2 brotli expat pixman libdrm ];
  tiffPriv = [ libdeflate lerc xz zstd libwebp ];
  gtkBase = [ glib cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy wayland libxkbcommon mesa dbus ];
  # The evdev button codes header solnix ships (apps/x11.nix's evdev): gdkseat-wayland.c includes <linux/input.h> for BTN_*.
  evdev = builtins.path { path = ../../../src/ports/touchpad/evdev; name = "solnix-evdev-headers"; };
  # libwayland 1.24.0's new client and server functions (the diff of the exported names in wayland-{client,server}{,-core}.h,
  # 1.23.1 -> 1.24.0, measured 2026-11-18/19 by dd2 and dd2b). GTK 4.22.4 calls none of them.
  wl124 = [ "wl_display_dispatch_queue_timeout" "wl_display_dispatch_timeout" "wl_proxy_get_interface" "wl_resource_get_interface"
            "wl_resource_post_error_vargs" "wl_shm_buffer_ref" "wl_shm_buffer_unref" ];
in
rec {
  # wayland-protocols 1.49 (MIT): the protocol XML GTK 4.22 builds its Wayland backend from (>= 1.44). Build-time data only (XML +
  # a .pc), so a second version next to graphics' 1.38 (which COSMIC links) is safe: nothing loads it at run time. The check finds
  # an XML that 1.38 lacks.
  wayland-protocols_1_49 = mkSrcPkg {
    pname = "wayland-protocols"; version = "1.49";
    src = fetch "https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/1.49/downloads/wayland-protocols-1.49.tar.xz" "ec4c8f74942d6dff7ace8b4ce4764f0ef9ff618a935d974ea77edee2ad240b14";
    deps = [ wayland ]; nativeTools = [ wayland ] ++ mesonTools;
    build = ''
      ${mesonBuild "-Dtests=false"}
      ${chk ''pkg-config --modversion "$out/share/pkgconfig/wayland-protocols.pc"'' "^1\\.49$"}
      ${chk ''ls "$out/share/wayland-protocols/staging/color-management/"'' "color-management-v1\\.xml"}
    '';
  };

  # graphene (MIT): the vector and matrix types GTK 4 renders with (gobject types on, SSE2 on, as nixpkgs). No introspection, no
  # tests. __EXTENSIONS__: graphene builds as strict c99, which on illumos hides posix_memalign() (and every other aligned
  # allocator), so meson found none and stopped (measured; gnu99 or -D__EXTENSIONS__ finds it). The check multiplies a matrix by a
  # point.
  graphene = mkSrcPkg {
    pname = "graphene"; version = "1.10.8";
    src = gnome "graphene/1.10/graphene-1.10.8.tar.xz" "a37bb0e78a419dcbeaa9c7027bcff52f5ec2367c25ec859da31dfde2928f279a";
    deps = [ glib ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ glib ] ++ mesonTools;
    build = ''
      ${mesonBuild "-Dgtk_doc=false -Dgobject_types=true -Dintrospection=disabled -Dtests=false -Dinstalled_tests=false -Dc_args=-D__EXTENSIONS__"}
      ${tprog ''#include <graphene.h>
#include <stdio.h>
int main(void){ graphene_matrix_t m; graphene_point_t p = GRAPHENE_POINT_INIT(1, 2), r;
graphene_matrix_init_scale(&m, 3, 4, 1); graphene_matrix_transform_point(&m, &p, &r); printf("ok %g %g %d\n", r.x, r.y, GRAPHENE_HAS_SSE); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs graphene-1.0)"}
      ${chk ''"$W/t"'' "^ok 3 8 1$"}
    '';
  };

  # libsass (MIT): the Sass compiler library, and sassc, its command-line driver (MIT): libadwaita compiles its stylesheet with it
  # (its release tarball ships the .scss only). autotools after autoreconf, as nixpkgs; the version comes from the tag, as nixpkgs'
  # LIBSASS_VERSION (no .git to ask). The NAR differs from nixpkgs' only by its postFetch removal of test/e2e/unicode-pwd (a
  # unicode file name), which this build does not read. sass.hpp #undefs __EXTENSIONS__ because <sys/time.h> then defines SEC,
  # which clashes with libsass's UnitType::SEC; but with no feature macro at all, gcc 15's libstdc++ finds no uselocale(). -D_XPG7
  # makes the POSIX 2008 locale API visible without the extensions (measured: <locale> + <sys/time.h> + an enum SEC compile with
  # _XPG7, fail with neither and with __EXTENSIONS__).
  libsass = mkSrcPkg {
    pname = "libsass"; version = "3.6.6";
    src = gh "sass/libsass" "3.6.6" "11f0bb3709a4f20285507419d7618f3877a425c0131ea8df40fe6196129df15d";
    deps = [ world ]; nativeTools = autoreconfTools ++ [ pkgconf ] ++ hostTools;
    build = ''
      export LIBSASS_VERSION=3.6.6
      ${autoreconf}
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static CPPFLAGS=-D_XPG7 LDFLAGS="-L$gccLib/amd64"
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install
      ${chk ''grep "^Version:" "$out/lib/amd64/pkgconfig/libsass.pc"'' "^Version: 3\\.6\\.6$"}
    '';
  };
  sassc = mkSrcPkg {
    pname = "sassc"; version = "3.6.2";
    src = gh "sass/sassc" "3.6.2" "608dc9002b45a91d11ed59e352469ecc05e4f58fc1259fc9a9f5b8f0f8348a03";
    deps = [ world libsass ]; nativeTools = autoreconfTools ++ [ pkgconf ] ++ hostTools;
    build = ''
      export SASSC_VERSION=3.6.2
      ${autoreconf}
      ./configure --prefix="$out" --with-libsass=${libsass} LDFLAGS="-L$gccLib/amd64"
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install
      ${chk ''printf '$c: #336699;\na { b { color: darken($c, 10%%); } }\n' > "$W/t.scss"; "$out/bin/sassc" -t compact "$W/t.scss"'' "^a b \\{ color: #264d73; \\}$"}
    '';
  };

  # libfyaml (MIT): the YAML 1.2 parser appstream reads DEP-11 catalogs with. autotools from the release tarball after autoreconf
  # (nixpkgs' five backported fixes touch configure.ac), network tests off, as nixpkgs. libfyaml-endian.h knows no illumos and
  # stops; illumos <endian.h> defines __BYTE_ORDER/__LITTLE_ENDIAN/__BIG_ENDIAN as glibc's does, so __sun joins the <endian.h>
  # branch. illumos libc has no cfmakeraw() (fy-utils.c's raw terminal mode for fy-tool): ./patches gives it glibc's definition.
  # The check parses a document in testsuite mode.
  libfyaml = mkSrcPkg {
    pname = "libfyaml"; version = "0.9.6";
    src = fetch "https://github.com/pantoniou/libfyaml/releases/download/v0.9.6/libfyaml-0.9.6.tar.gz" "a59cc3331e2eb903ec36933ad52a45888041cac31e44f553a00511131242c483";
    deps = [ world ]; nativeTools = autoreconfTools ++ [ pkgconf cli.gnupatch ] ++ hostTools;
    build = ''
      for p in ${fetchPatch "https://github.com/pantoniou/libfyaml/commit/0982fcefc6a16d4c8cb5b06747d3fc8e630de3ae.diff" "fabf52024239e0de618193ee64e180453d3b95de104cec8234b0a33709f93437"} \
               ${fetchPatch "https://github.com/pantoniou/libfyaml/commit/1026d76850909dc9b1c5f95b8cd94e865a313fd5.diff" "f00e993c1975adc148559369b0d3d257d51cc293a11ce55658ab232556d9dc6d"} \
               ${fetchPatch "https://github.com/pantoniou/libfyaml/commit/9192deaac095f9881cc1e5756dede683f36b09d6.diff" "c82581f6181969af84d91cca230768a5495c3c111970fbe376866715662cd8a0"} \
               ${fetchPatch "https://github.com/pantoniou/libfyaml/commit/24b18e7363b336962fe160c1dc05ca57ba95783c.diff" "02cd97844301286bddd96f937324edf9a8a5246e8ff02e63a782f9526c88ab7b"} \
               ${fetchPatch "https://github.com/pantoniou/libfyaml/commit/9f2492ca27bb1fda64f2b12edc2da17406208b93.diff" "40062cc063bcdb055a47de1432f2124ee4abbf15377bd4e0c66b892fc942744f"}; do
        patch -p1 < "$p"
      done
      ${anchor "include/libfyaml/libfyaml-endian.h" 1 "#if defined(__linux__) || defined(__CYGWIN__) || defined(__OpenBSD__)"}
      sed -i 's/^#if defined(__linux__) || defined(__CYGWIN__) || defined(__OpenBSD__)/#if defined(__sun) || defined(__linux__) || defined(__CYGWIN__) || defined(__OpenBSD__)/' include/libfyaml/libfyaml-endian.h
      patch -p1 < ${./patches/libfyaml-0.9.6-illumos-cfmakeraw.patch}
      ${autoreconf}
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-network
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install
      printf 'a:\n  b: [1, solnix]\n' > "$W/t.yaml"
      ${chk ''"$out/bin/fy-tool" --testsuite "$W/t.yaml" | grep "^=VAL" | tr '\n' ' ' '' "^=VAL :a =VAL :b =VAL :1 =VAL :solnix $"}
      ${chk ''"$out/bin/fy-tool" --version'' "0\\.9\\.6"}
    '';
  };

  # libxmlb (LGPL-2.1-or-later): the binary XML store appstream caches catalogs in, meson, lzma + zstd, as nixpkgs; no
  # introspection, docs or tests. Its libxmlb.map version script goes through ../version-script-mapfile.sh. The check compiles an
  # XML document to a silo with xb-tool and queries it back.
  libxmlb = mkSrcPkg {
    pname = "libxmlb"; version = "0.3.27";
    src = gh "hughsie/libxmlb" "0.3.27" "e7a6d493e25b38a85fb3c46ec25be0b4eeae851a5ed1b850c8dd04e7c0a7cef8";
    deps = [ world glib xz zstd ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ glib ] ++ mesonTools;
    build = ''
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "--libexecdir=$out/libexec -Dgtkdoc=false -Dintrospection=false -Dtests=false -Dlzma=enabled -Dzstd=enabled"}
      printf '<components><component><id>org.solnix.T</id><name>solnix</name></component></components>\n' > "$W/t.xml"
      "$out/bin/xb-tool" compile "$W/t.xmlb" "$W/t.xml" >&2
      ${chk ''"$out/bin/xb-tool" query "$W/t.xmlb" "components/component/name"'' "<name>solnix</name>"}
    '';
  };

  # appstream (LGPL-2.1-or-later; appstreamcli GPL-2.0-or-later): the AppStream metadata library libadwaita's About dialog reads
  # release notes with, and appstreamcli. nixpkgs' flags minus what solnix lacks: no compose (librsvg), no systemd, no stemming,
  # no SVG, no introspection or vapi, no docs or man pages (DocBook XSL-NS); curl from the nix chain, zstd on, blake3 off (compose
  # only). itstool (the translated appstreamcli metainfo) needs libxml2's Python module, which main's libxml2 does not build, so
  # ./appstream-no-itstool.py installs that one file untranslated. appstream defines _POSIX_C_SOURCE=201710L everywhere but
  # NetBSD, which on illumos (as on NetBSD) narrows the namespace: libfyaml's inline posix_memalign() went undeclared, and
  # __EXTENSIONS__ widens it again, as at-spi2-core. The check validates the metainfo file.
  appstream = mkSrcPkg {
    pname = "appstream"; version = "1.1.3";
    src = gh "ximion/appstream" "v1.1.3" "437c0564facc63f36b7b7907293182446a9c535619a09ec93840147f685c2f64";
    deps = [ world glib libxml2 curl libfyaml libxmlb zstd xz ]; linkDeps = [ pcre2 libffi zlib base.openssl ];
    nativeTools = [ glib gettext libxml2 gperf gtk.ninja ] ++ mesonTools;   # ninja: po/'s maintainer run_target names it at setup
    build = ''
      export CHARSET=UTF-8
      python3 ${./appstream-no-itstool.py} data/meson.build
      ${mesonBuild "-Dcompose=false -Dsystemd=false -Dstemming=false -Dsvg-support=false -Dgir=false -Dvapi=false -Dqt=false -Dapt-support=false -Ddocs=false -Dapidocs=false -Dinstall-docs=false -Dman=false -Dbash-completion=false -Dzstd-support=true -Dblake3-support=false '-Dc_args=-Wno-error=missing-include-dirs -D__EXTENSIONS__'"}
      ${chk ''"$out/bin/appstreamcli" --version'' "1\\.1\\.3"}
      ${chk ''"$out/bin/appstreamcli" validate --no-net "$out/share/metainfo/org.freedesktop.appstream.cli.metainfo.xml"'' "(Validation was successful|^✔)"}
    '';
  };

  # GTK 4.22.4 (LGPL-2.1-or-later), Wayland backend only, as solnix's GTK 3: the X11 backend needs cairo-xlib, which main's cairo
  # does not build (X apps get GTK's Wayland backend through COSMIC, and Xwayland for X11-only toolkits). Off: Vulkan (GSK's GL
  # renderer on Mesa EGL instead; turning it on is a later step), GStreamer media, CUPS/CPDB print, cloudproviders, sysprof,
  # tracker, colord, accesskit, introspection, docs, tests. Demos and tools stay (gtk4-demo, gtk4-widget-factory, gtk4-update-icon-cache).
  #
  # libwayland: GTK 4.22's meson.build asks for wayland >= 1.24.0, and graphics/ has 1.23.1. An anchored sed lowers the floor to
  # 1.23.1. That is safe because GTK 4.22.4's sources call none of the seven functions 1.24.0 added (wl124 above: the diff of
  # the exported names of wayland-{client,server}{,-core}.h, 1.23.1 vs 1.24.0, measured). The check before meson setup fails the
  # build if any of them appears in gdk/, gsk/ or gtk/, so a later GTK bump that starts using one cannot pass silently.
  # The protocol side differs too: 1.24.0's wayland.xml bumps wl_seat/wl_pointer/wl_keyboard/wl_touch to v10, adds wl_keyboard's
  # "repeated" key state (since 10) and the wl_fixes interface. GTK 4.22.4 uses exactly two of those names
  # (WL_KEYBOARD_KEY_STATE_REPEATED and its _SINCE_VERSION, gdkseat-wayland.c) and binds wl_seat at version 10. ./patches defines
  # the two and binds wl_seat at 9, libwayland 1.23.1's wl_seat_interface version (binding above it is a client error). GTK binds
  # MIN(its version, the compositor's), so a v9 seat is a path upstream supports; GTK repeats keys itself, as with any v9
  # compositor. ./wl-compat-check.py lists every WL_* name the sources use that the installed libwayland headers lack: anything
  # it prints fails the build, and it runs against a planted v10-only name first (the negative control).
  # shortcut: gtk4 on libwayland 1.23.1 binds wl_seat v9 and defines KEY_STATE_REPEATED itself (patches/gtk-4.22.4-libwayland-1.23.patch
  # plus the wayland_req sed); remove both when the graphics wave bumps wayland to 1.24.
  #
  # illumos: gdkseat-wayland.c takes the evdev BTN_* codes from <linux/input.h> (the touchpad stack's BSD-2 copy, on the include
  # path as linux/input.h); no dma-buf or udmabuf headers, so GDK's dmabuf paths compile out (it uses EGL/shm, as GTK 3 here);
  # memfd_create is absent and gdkshm.c falls back to shm_open. The checks: no X11 backend, the evdev header found, a program
  # linked through gtk4.pc runs and gtk_init_check without a display fails, and gtk4-update-icon-cache builds a cache (the GUI
  # tools need a display; the positive test is gtk4-demo in the COSMIC session). PYTHONHASHSEED=0, as nixpkgs' python setup hook:
  # demos/gtk-demo/geninclude.py writes each demo's keywords from a Python set, so gtk4-demo's .data changed from one build to the
  # next (--check DIFFERS, 268 bytes in .data, measured).
  gtk4 = mkSrcPkg {
    pname = "gtk4"; version = "4.22.4";
    src = gnome "gtk/4.22/gtk-4.22.4.tar.xz" "51bd9f60c7d23a665a556c7364c21fb2e4e282566b3e7e092455e8f910330893";
    deps = gtkBase ++ [ graphene libtiff ];
    linkDeps = pcPriv ++ tiffPriv ++ [ wayland-protocols_1_49 ];
    nativeTools = [ glib gettext libxml2 wayland cli.gnupatch ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8 PYTHONHASHSEED=0
      bad=""; for s in ${builtins.concatStringsSep " " wl124}; do
        if grep -rlw "$s" gdk gsk gtk >/dev/null 2>&1; then bad="$bad $s"; fi
      done
      [ -z "$bad" ] || { echo "FATAL: gtk4 calls libwayland 1.24 functions:$bad (main has 1.23.1: bump graphics' wayland first)" >&2; exit 1; }
      [ "$(grep -c "^wayland_req        = '>= 1.24.0'$" meson.build)" = 1 ] || { echo "FATAL: anchor meson.build: wayland_req 1.24.0" >&2; exit 1; }
      sed -i "s/^wayland_req        = '>= 1.24.0'$/wayland_req        = '>= 1.23.1'/" meson.build
      [ "$(grep -c "^wayland_req        = '>= 1.23.1'$" meson.build)" = 1 ] || { echo "FATAL: wayland_req sed" >&2; exit 1; }
      patch -p1 < ${./patches/gtk-4.22.4-libwayland-1.23.patch}
      mkdir -p "$W/neg"; printf 'int f(void){ return WL_FIXES_DESTROY; }\n' > "$W/neg/n.c"
      python3 ${./wl-compat-check.py} ${wayland}/include gdk gsk gtk "$W/neg" > "$W/wlneg"
      grep -qx WL_FIXES_DESTROY "$W/wlneg" || { echo "FATAL: wl-compat-check missed a planted libwayland 1.24 name" >&2; exit 1; }
      python3 ${./wl-compat-check.py} ${wayland}/include gdk gsk gtk > "$W/wlnew"
      [ ! -s "$W/wlnew" ] || { echo "FATAL: gtk4 uses libwayland protocol names 1.23.1 lacks: $(tr '\n' ' ' < "$W/wlnew")" >&2; exit 1; }
      mkdir -p "$W/inc/linux"; cp ${evdev}/input.h ${evdev}/input-event-codes.h "$W/inc/linux/"
      ${mesonBuild "-Dx11-backend=false -Dwayland-backend=true -Dbroadway-backend=false -Dmedia-gstreamer=disabled -Dprint-cups=disabled -Dprint-cpdb=disabled -Dvulkan=disabled -Dcloudproviders=disabled -Dsysprof=disabled -Dtracker=disabled -Dcolord=disabled -Daccesskit=disabled -Dintrospection=disabled -Ddocumentation=false -Dscreenshots=false -Dman-pages=false -Dbuild-demos=true -Dbuild-testsuite=false -Dbuild-examples=false -Dbuild-tests=false \"-Dc_args=-I$W/inc -D__EXTENSIONS__\" '-Dc_link_args=-lsocket -lnsl'"}
      grep -q '^#define GDK_WINDOWING_WAYLAND' "$out/include/gtk-4.0/gdk/gdkconfig.h" || { echo "FATAL: no Wayland backend" >&2; exit 1; }
      ! grep -q '^#define GDK_WINDOWING_X11' "$out/include/gtk-4.0/gdk/gdkconfig.h" || { echo "FATAL: X11 backend built" >&2; exit 1; }
      grep -q 'HAVE_LINUX_INPUT_H' _b/config.h || { echo "FATAL: gtk4 did not find the evdev header" >&2; exit 1; }
      ${tprog ''#include <gtk/gtk.h>
#include <stdio.h>
int main(void){ printf("ok %u.%u.%u %d\n", gtk_get_major_version(), gtk_get_minor_version(), gtk_get_micro_version(), gtk_init_check()); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs gtk4)"}
      ${chk ''env -i PATH="$PATH" CHARSET=UTF-8 XDG_RUNTIME_DIR="$W" WAYLAND_DISPLAY=none FONTCONFIG_FILE="$FONTCONFIG_FILE" "$W/t"'' "^ok 4\\.22\\.4 0$"}
      mkdir -p "$W/ic/hicolor/16x16/apps"; cp "$out/share/icons/hicolor/scalable/apps/org.gtk.Demo4.svg" "$W/ic/hicolor/16x16/apps/" 2>/dev/null \
        || printf '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"/>\n' > "$W/ic/hicolor/16x16/apps/t.svg"
      printf '[Icon Theme]\nName=t\nDirectories=16x16/apps\n[16x16/apps]\nSize=16\n' > "$W/ic/hicolor/index.theme"
      ${chk ''"$out/bin/gtk4-update-icon-cache" -f -t "$W/ic/hicolor" && od -An -tx1 -N4 "$W/ic/hicolor/icon-theme.cache" | tr -d " \n"'' "^0001000"}
      rm -f "$out/share/icons/hicolor/icon-theme.cache"   # NixOS dropIconThemeCache (apps/gtk3.nix's dropCaches says why)
    '';
  };

  # libadwaita 1.9.3 (LGPL-2.1-or-later): GNOME's GTK 4 widget library (celluloid, gthumb, epiphany), meson, as nixpkgs without
  # introspection, vapi, docs, tests or examples. Its stylesheet is compiled from .scss with the store sassc (the release tarball
  # has no prebuilt base.css). libadwaita.syms (adw_* only) goes through ../version-script-mapfile.sh. The check runs a pure
  # function and confirms the export list.
  libadwaita = mkSrcPkg {
    pname = "libadwaita"; version = "1.9.3";
    src = gnome "libadwaita/1.9/libadwaita-1.9.3.tar.xz" "fc59b37028fe0126308e7b805d2f6e4e80227080a1797715e5e6286b8111e723";
    deps = gtkBase ++ [ gtk4 graphene appstream libfyaml libxmlb ];
    linkDeps = pcPriv ++ tiffPriv ++ [ libtiff libxml2 curl zstd xz ];
    nativeTools = [ glib gettext sassc ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Dintrospection=disabled -Dvapi=false -Ddocumentation=false -Dtests=false -Dexamples=false --wrap-mode=nofallback"}
      ${tprog ''#include <adwaita.h>
#include <stdio.h>
int main(void){ printf("ok %u.%u.%u %.3f\n", adw_get_major_version(), adw_get_minor_version(), adw_get_micro_version(), adw_lerp(1, 3, 0.25)); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs libadwaita-1)"}
      ${chk ''"$W/t"'' "^ok 1\\.9\\.3 1\\.500$"}
      /usr/bin/elfdump -s -N .dynsym "$out/lib/amd64/libadwaita-1.so.0" | awk '$4 == "FUNC" && $5 == "GLOB" && $8 != "UNDEF" { print $NF }' > "$W/exp"
      [ "$(grep -c '^adw_' "$W/exp")" -gt 1000 ] && ! grep -v '^adw_' "$W/exp" | grep . || { echo "FATAL: libadwaita exports" >&2; head "$W/exp" >&2; exit 1; }
    '';
  };
}
