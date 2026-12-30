# apps/gtk3.nix -- the GTK 3 document viewer from the maintainer's nix-config, Evince 48.4, with what it needs that solnix lacked:
# poppler (PDF), libhandy 1.8 (its adaptive widgets), gsettings-desktop-schemas (the GNOME settings it reads), shared-mime-info (the
# MIME database GIO guesses a file's type from: without it every file is application/octet-stream and Evince opens nothing), and
# desktop-file-utils (meson's gnome.post_install runs update-desktop-database). Plus two nix-config leaves on the same base: enchant
# (spell checking, hunspell provider) and alacritty-theme (data). Versions are the x86 queue's targets or nixpkgs 7f81d69's; every
# source is pinned by sha256, equal to nixpkgs' flat (or, for shared-mime-info's gitlab archive, NAR) hash. x86 only, store-only.
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, tprog, mesonTools, mesonBuild, giNative, giSh, ... }:
let
  inherit (base) zlib libxml2 gettext openssl;
  inherit (base.nixChain) libarchive boost curl xz zstd bzip2 brotli;
  inherit (graphics) wayland wayland-protocols libxkbcommon mesa libdrm pixman libffi expat dbus;
  inherit (gtk) glib pcre2 libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy at-spi2-core gtk3;
  inherit (cli) libtiff lcms2 openjpeg libwebp libdeflate lerc cmake;
  fetch = url: sha256: { inherit url sha256; };
  gnome = path: fetch "https://download.gnome.org/sources/${path}";
  # The .pc Requires.private chains a pkg-config lookup through gtk3, poppler and libtiff walks (headers and link-time only).
  pcPriv = [ pcre2 libffi zlib libpng libjpeg-turbo bzip2 brotli expat pixman libdrm wayland-protocols ];
  tiffPriv = [ libdeflate lerc xz zstd libwebp ];
  gtkDeps = [ glib gtk3 cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy wayland libxkbcommon mesa dbus ];
  # The test PDF (one page, a red square and the word "solnix") and a PNG pixel reader, for the poppler and Evince checks.
  mkpdf = ''python3 ${./mkpdf.py} "$W/t.pdf"'';
  pngpix = png: pts: ''python3 ${./pngpix.py} ${png} ${pts}'';
  cmakeBuild = flags: ''
    cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
      -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" ${flags} >&2
    cmake --build _b -j''${NIX_BUILD_CORES:-8} >&2; cmake --install _b >&2
  '';
  # NixOS's glib setup hook: a package's schemas go to share/gsettings-schemas/<name>/glib-2.0/schemas, compiled there, so two
  # packages' gschemas.compiled never collide in a profile; the app's wrapper puts that dir on XDG_DATA_DIRS (wrapGAppsHook3).
  moveSchemas = name: ''
    s="$out/share/gsettings-schemas/${name}/glib-2.0"; mkdir -p "$s"; mv "$out/share/glib-2.0/schemas" "$s/"; rmdir "$out/share/glib-2.0"
    glib-compile-schemas "$s/schemas"
  '';
  # NixOS's gtk3 dropIconThemeCache and desktop-file-utils hooks: a per-package hicolor icon-theme.cache or mimeinfo.cache in a
  # profile shadows every other package's (buildEnv keeps one), so GTK trusts a cache that lists only that package's icons.
  dropCaches = ''rm -f "$out/share/icons/hicolor/icon-theme.cache" "$out/share/applications/mimeinfo.cache"'';
in
rec {
  # gsettings-desktop-schemas (LGPL-2.1-or-later): the org.gnome.desktop.* schemas GTK apps read (Evince: lockdown). meson, as
  # nixpkgs, no introspection. The check reads a key back through gsettings with the compiled schemas.
  gsettings-desktop-schemas = mkSrcPkg {
    pname = "gsettings-desktop-schemas"; version = "50.1";
    src = gnome "gsettings-desktop-schemas/50/gsettings-desktop-schemas-50.1.tar.xz" "0a2aa25082672585d16fcdab61c7b0e33f035fb87476505c794f29565afa485b";
    deps = [ glib ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ glib gettext ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      ${mesonBuild "-Dintrospection=false"}
      ${moveSchemas "gsettings-desktop-schemas-50.1"}
      ${chk ''GSETTINGS_BACKEND=memory gsettings --schemadir "$s/schemas" get org.gnome.desktop.interface color-scheme'' "^.default.$"}
    '';
  };

  # shared-mime-info (GPL-2.0-or-later): the freedesktop.org MIME database and update-mime-database, meson with update-mimedb on
  # (as nixpkgs), so share/mime holds the compiled database. The check has GIO (through XDG_DATA_DIRS) name a PDF's type.
  shared-mime-info = mkSrcPkg {
    pname = "shared-mime-info"; version = "2.4";
    src = fetch "https://gitlab.freedesktop.org/xdg/shared-mime-info/-/archive/2.4/shared-mime-info-2.4.tar.gz" "531291d0387eb94e16e775d7e73788d06d2b2fdd8cd2ac6b6b15287593b6a2de";
    deps = [ world glib libxml2 ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ glib gettext libxml2 ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8 PKGSYSTEM_ENABLE_FSYNC=0
      ${mesonBuild "-Dupdate-mimedb=true -Dbuild-tests=false"}
      [ -s "$out/share/mime/mime.cache" ] && [ -s "$out/share/mime/application/pdf.xml" ] || { echo "FATAL: no compiled MIME database" >&2; exit 1; }
      ${mkpdf}
      ${tprog ''#include <gio/gio.h>
#include <stdio.h>
int main(int c, char **v){ gchar *d = NULL; gsize n = 0; g_file_get_contents(v[1], &d, &n, NULL);
gchar *t = g_content_type_guess(NULL, (const guchar *)d, n, NULL); printf("ok %s\n", t); return 0; }'' "$(pkg-config --cflags --libs gio-2.0)"}
      ${chk ''XDG_DATA_DIRS="$out/share" "$W/t" "$W/t.pdf"'' "^ok application/pdf$"}
    '';
  };

  # desktop-file-utils (GPL-2.0-or-later): desktop-file-validate, desktop-file-install, update-desktop-database. meson, as nixpkgs.
  # The check validates a good entry and rejects a bad one.
  desktop-file-utils = mkSrcPkg {
    pname = "desktop-file-utils"; version = "0.28";
    src = fetch "https://www.freedesktop.org/software/desktop-file-utils/releases/desktop-file-utils-0.28.tar.xz" "4401d4e231d842c2de8242395a74a395ca468cd96f5f610d822df33594898a70";
    deps = [ world glib ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ glib ] ++ mesonTools;
    build = ''
      ${mesonBuild ""}
      printf '[Desktop Entry]\nType=Application\nName=t\nExec=t\n' > "$W/good.desktop"
      printf '[Desktop Entry]\nType=Bogus\nName=t\n' > "$W/bad.desktop"
      ${chk ''"$out/bin/desktop-file-validate" "$W/good.desktop" && echo valid'' "^valid$"}
      ${chk ''"$out/bin/desktop-file-validate" "$W/bad.desktop"'' "is not a registered type value"}
    '';
  };

  # enchant (LGPL-2.1-or-later): the spell checking library and enchant-2, with the hunspell provider (nixpkgs also builds aspell,
  # hspell, nuspell and voikko: none is on solnix). configure stops without doxygen, which only `make dist` runs: the store
  # doxygen's path satisfies it. groff makes the HTML manuals. LDFLAGS -L gcc.lib, as hunspell and gmp6: libtool otherwise finds
  # libstdc++.la in the compiler out and bakes that libdir into the C++ provider's RUNPATH (closure gate, measured). Dictionaries come from <XDG data dir>/hunspell. The check finds a
  # misspelling with the store en_US dictionary.
  enchant = mkSrcPkg {
    pname = "enchant"; version = "2.6.9";
    src = fetch "https://github.com/rrthomas/enchant/releases/download/v2.6.9/enchant-2.6.9.tar.gz" "d9a5a10dc9b38a43b3a0fa22c76ed6ebb7e09eb535aff62954afcdbd40efff6b";
    deps = [ world glib cli.hunspell ]; linkDeps = [ pcre2 libffi zlib ]; nativeTools = [ pkgconf cli.groff ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-hunspell --without-aspell --without-hspell \
        --without-nuspell --without-voikko --without-applespell --without-zemberek DOXYGEN=${cli.doxygen}/bin/doxygen \
        LDFLAGS="-L$gccLib/amd64"
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install
      [ -f "$out/lib/amd64/enchant-2/enchant_hunspell.so" ] || { echo "FATAL: no hunspell provider" >&2; exit 1; }
      ${chk ''"$out/bin/enchant-lsmod-2" -version'' "2\\.6\\.9"}
      ${chk ''printf 'the quik fox\n' | env -i HOME="$W" XDG_CONFIG_HOME="$W" XDG_DATA_DIRS=${cli.hunspell-dict-en-us}/share "$out/bin/enchant-2" -l -d en_US'' "^quik$"}
    '';
  };

  # poppler (GPL-2.0-or-later): the PDF rendering library, cmake, with the glib and cpp wrappers and nixpkgs' default `poppler`
  # flags (unstable xpdf headers, curl, lcms2, libtiff, openjpeg; no utils, no Qt, no gpgme). NSS (signature verification) off:
  # the store nss ships no nss.pc, which poppler's FindNSS3 needs. No poppler-data (CJK cmaps), as solnix has none yet. gperf is
  # not re-run (its pregenerated tables are used, so no sed rewrites the tree). The cpp wrapper needs iconv: illumos iconv(3C)
  # takes const char ** unless _XPG6, so cmake FindIconv's libc probe (char **) hits gcc 15's incompatible-pointer-types error: a
  # warning, as doxygen (cli/c-qnew.nix); the two pointer types are one ABI, and poppler's own ICONV_CONST probe picks the right one. The check opens the test PDF through poppler-glib,
  # reads its text and size, and renders it: the square's pixel must be red and the page around it white.
  poppler = mkSrcPkg {
    pname = "poppler"; version = "26.06.0";
    src = fetch "https://poppler.freedesktop.org/poppler-26.06.0.tar.xz" "4cb4e5a3dc8cb5eec751c8a23c8ba19f61f96dedc0cd07d2aee6b0c8e2cf6ba4";
    # openssl in deps: with it link-time only, the check's test program failed to load libssl.so.3 (ld.so.1 "open failed",
    # measured). libpoppler NEEDs only libcurl, and outside the build libcurl's own RUNPATH finds openssl, so which lookup failed
    # inside the build is not pinned down.
    deps = [ world freetype fontconfig cairo glib libjpeg-turbo libpng openjpeg libtiff lcms2 curl openssl zlib ];
    linkDeps = [ boost ] ++ pcPriv ++ tiffPriv ++ giNative;
    nativeTools = [ cmake pkgconf glib gtk.gtkTools cli.python3 ] ++ hostTools ++ giNative;
    build = ''${giSh}
      ${cmakeBuild "-DENABLE_UNSTABLE_API_ABI_HEADERS=on -DENABLE_GLIB=on -DENABLE_CPP=on -DENABLE_LIBCURL=on -DENABLE_LCMS=on -DENABLE_LIBTIFF=on -DENABLE_NSS3=off -DENABLE_GPGME=off -DENABLE_QT5=off -DENABLE_QT6=off -DENABLE_UTILS=off -DENABLE_GOBJECT_INTROSPECTION=on -DENABLE_GTK_DOC=off -DBUILD_GTK_TESTS=off -DBUILD_QT5_TESTS=off -DBUILD_QT6_TESTS=off -DBUILD_CPP_TESTS=off -DBUILD_MANUAL_TESTS=off -DRUN_GPERF_IF_PRESENT=off -DENABLE_BOOST=on -DCMAKE_C_FLAGS=-Wno-error=incompatible-pointer-types"}
      grep -q "^Iconv_IS_BUILT_IN:INTERNAL=1$" _b/CMakeCache.txt || { echo "FATAL: poppler: iconv is not libc's" >&2; grep Iconv _b/CMakeCache.txt >&2; exit 1; }
      grep -q "^Boost_DIR:PATH=${boost}/" _b/CMakeCache.txt || { echo "FATAL: poppler: not the store boost" >&2; exit 1; }
      ${mkpdf}
      ${tprog ''#include <poppler.h>
#include <stdio.h>
#include <string.h>
int main(int c, char **v){ GError *e = NULL; gchar *u = g_filename_to_uri(v[1], NULL, NULL); PopplerDocument *d = poppler_document_new_from_file(u, NULL, &e);
if (!d) { printf("open: %s\n", e->message); return 1; } PopplerPage *p = poppler_document_get_page(d, 0); double w, h; poppler_page_get_size(p, &w, &h);
cairo_surface_t *s = cairo_image_surface_create(CAIRO_FORMAT_RGB24, 200, 100); cairo_t *cr = cairo_create(s); cairo_set_source_rgb(cr, 1, 1, 1); cairo_paint(cr);
poppler_page_render(p, cr); cairo_surface_flush(s); unsigned char *px = cairo_image_surface_get_data(s); int st = cairo_image_surface_get_stride(s);
unsigned int sq = *(unsigned int *)(px + 70 * st + 20 * 4) & 0xffffff, bg = *(unsigned int *)(px + 10 * st + 150 * 4) & 0xffffff;
printf("ok %s %d %.0fx%.0f %06x %06x\n", poppler_get_version(), poppler_document_get_n_pages(d), w, h, sq, bg); printf("text %s\n", poppler_page_get_text(p)); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs poppler-glib cairo)"}
      ${chk ''"$W/t" "$W/t.pdf"'' "^ok 26\\.06\\.0 1 200x100 ff0000 ffffff$"}
      ${chk ''"$W/t" "$W/t.pdf"'' "^text solnix"}
    '';
  };

  # libhandy (LGPL-2.1-or-later): adaptive GTK 3 widgets (Evince's window). meson, as nixpkgs without docs, glade, vala or
  # introspection. Its libhandy.syms version script exports hdy_* only: illumos ld takes mapfiles, so ../version-script-mapfile.sh
  # translates it (upstream's link probe would otherwise drop the script and export everything). The check runs a pure function
  # and confirms the export list.
  libhandy = mkSrcPkg {
    pname = "libhandy"; version = "1.8.3";
    src = gnome "libhandy/1.8/libhandy-1.8.3.tar.xz" "05b497229073ff557f10b326e074c5066f8743a302d4820ab97bcb5cd2dab087";
    deps = gtkDeps; linkDeps = pcPriv ++ giNative; nativeTools = [ glib gettext ] ++ mesonTools ++ giNative;
    build = ''${giSh}
      export CHARSET=UTF-8
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Dintrospection=enabled -Dvapi=false -Dgtk_doc=false -Dtests=false -Dexamples=false -Dglade_catalog=disabled"}
      ${tprog ''#include <handy.h>
#include <stdio.h>
int main(void){ printf("ok %d.%d.%d %.3f\n", HDY_MAJOR_VERSION, HDY_MINOR_VERSION, HDY_MICRO_VERSION, hdy_ease_out_cubic(0.5)); return 0; }''
        "$(PKG_CONFIG_PATH=$out/lib/amd64/pkgconfig pkg-config --cflags --libs libhandy-1)"}
      ${chk ''"$W/t"'' "^ok 1\\.8\\.3 0\\.875$"}
      /usr/bin/elfdump -s -N .dynsym "$out/lib/amd64/libhandy-1.so.0" | awk '$4 == "FUNC" && $5 == "GLOB" && $8 != "UNDEF" { print $NF }' > "$W/exp"
      [ "$(grep -c '^hdy_' "$W/exp")" -gt 300 ] && ! grep -v '^hdy_' "$W/exp" | grep . || { echo "FATAL: libhandy exports" >&2; head "$W/exp" >&2; exit 1; }
    '';
  };

  # Evince (GPL-2.0-or-later): the GNOME document viewer, nixpkgs' meson build with PDF, TIFF and comics (libarchive). Off, for
  # inputs solnix lacks: PostScript/DVI (libspectre, kpathsea), DjVu, XPS, spell checking (gspell), the keyring, GNOME's
  # thumbnail cache (gnome-desktop needs bubblewrap: Linux), GStreamer, introspection, docs; synctex is the bundled copy.
  # nixpkgs' gcc 15 -DHAVE_STRING_H -DHAVE_STDLIB_H. The wrapper is NixOS's wrapGAppsHook3: the schemas of Evince, GTK and
  # gsettings-desktop-schemas and the MIME database on XDG_DATA_DIRS. GSETTINGS_BACKEND=keyfile (unless set): NixOS persists
  # settings in dconf, which solnix does not have, and GIO's fallback is the memory backend, which forgets them at exit. The
  # thumbnailer entry names its program by store path (nixpkgs' postInstall). The checks: --version, a thumbnail of the test PDF
  # (the red square must be red), and the launcher entry.
  evince = mkSrcPkg {
    pname = "evince"; version = "48.4";
    src = gnome "evince/48/evince-48.4.tar.xz" "f296c5c662886635d4cd597e8ac0afcde7982be4486533c2b7f095b268be8668";
    deps = [ world libxml2 zlib libhandy poppler libarchive libtiff gsettings-desktop-schemas ] ++ gtkDeps;
    linkDeps = pcPriv ++ tiffPriv ++ [ openjpeg lcms2 curl openssl ];
    nativeTools = [ glib gettext libxml2 gtk3 desktop-file-utils ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      ${mesonBuild "-Dnautilus=false -Dps=disabled -Ddvi=disabled -Ddjvu=disabled -Dxps=disabled -Dcomics=enabled -Dtiff=enabled -Dpdf=enabled -Dgtk_doc=false -Duser_doc=false -Dintrospection=false -Dkeyring=disabled -Dgtk_unix_print=enabled -Dthumbnail_cache=disabled -Dmultimedia=disabled -Dgspell=disabled -Dinternal_synctex=true -Dsystemduserunitdir=no '-Dc_args=-DHAVE_STRING_H -DHAVE_STDLIB_H'"}
      ${dropCaches}
      ${moveSchemas "evince-48.4"}
      t="$out/share/thumbnailers/evince.thumbnailer"
      ${anchor ''"$t"'' 1 "TryExec=evince-thumbnailer"} ; ${anchor ''"$t"'' 1 "Exec=evince-thumbnailer "}
      sed -i -e "s|^TryExec=evince-thumbnailer$|TryExec=$out/bin/evince-thumbnailer|" -e "s|^Exec=evince-thumbnailer |Exec=$out/bin/evince-thumbnailer |" "$t"
      for p in bin/evince bin/evince-previewer bin/evince-thumbnailer libexec/evinced; do
        [ -x "$out/$p" ] || { echo "FATAL: evince: no $p" >&2; exit 1; }
        d=$(dirname "$out/$p"); b=$(basename "$p"); mv "$out/$p" "$d/.$b-wrapped"
        printf '%s\n' '#!/usr/bin/bash' \
          "export XDG_DATA_DIRS=\"$out/share/gsettings-schemas/evince-48.4:${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1:${gtk3}/share:${shared-mime-info}/share:$out/share\''${XDG_DATA_DIRS:+:\$XDG_DATA_DIRS}\"" \
          'export GSETTINGS_BACKEND="''${GSETTINGS_BACKEND:-keyfile}"' \
          "exec -a \"\$0\" \"$d/.$b-wrapped\" \"\$@\"" > "$out/$p"
        chmod +x "$out/$p"
      done
      ${chk ''"$out/bin/evince" --version'' "^GNOME Document Viewer 48\\.4$"}
      ${mkpdf}
      env -i HOME="$W" CHARSET=UTF-8 FONTCONFIG_FILE="$FONTCONFIG_FILE" "$out/bin/evince-thumbnailer" -s 128 "$W/t.pdf" "$W/th.png" || { echo "FATAL: evince-thumbnailer" >&2; exit 1; }
      ${chk (pngpix ''"$W/th.png"'' "20 40 100 10") "^128x64 255,0,0 255,255,255$"}
      ${chk ''grep "^TryExec=" "$t"'' "^TryExec=/nix/store/[a-z0-9]{32}-evince-48\\.4/bin/evince-thumbnailer$"}
      python3 ${../desktop/gtk/desktop-entry-check.py} "$out/share/applications/org.gnome.Evince.desktop" "$out/bin" "$out/share/icons/hicolor"
    '';
  };

  # alacritty-theme (Apache-2.0): the alacritty colour schemes, the x86 queue's 0-unstable-2026-09-11 (alacritty/alacritty-theme
  # ab88d5a8, the last commit on that day), installed as nixpkgs' installPhase does (themes/*.toml into share/alacritty-theme).
  alacritty-theme = mkSrcPkg {
    pname = "alacritty-theme"; version = "0-unstable-2026-09-11";
    src = fetch "https://codeload.github.com/alacritty/alacritty-theme/tar.gz/ab88d5a80d676b5dc6157e91aba8067f2078dc94" "9dcdb56a2289edd81bee9e7e85491405c5ed5be629a6e4e846d9663830d1426d";
    deps = [ ]; nativeTools = hostTools;
    build = ''
      mkdir -p "$out/share/alacritty-theme"; cp themes/*.toml "$out/share/alacritty-theme/"
      ${chk ''ls "$out/share/alacritty-theme" | wc -l'' "^ *177$"}
      ${chk ''grep -c "^\\[colors" "$out/share/alacritty-theme/dracula.toml"'' "^[1-9]"}
    '';
  };
}
