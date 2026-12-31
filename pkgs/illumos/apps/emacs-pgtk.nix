# apps/emacs-pgtk.nix -- GNU Emacs 30.2 (GPL-3.0-or-later) with a window: the pure GTK 3 backend (--with-pgtk), nixpkgs' emacs-pgtk.
# solnix's gtk3 is Wayland-only, so this is the one GUI toolkit Emacs can use here. The terminal build is cli/c-dd1-emacs.nix's
# emacs-nox, whose illumos fixes this repeats. Imported by ../default.nix, not ./default.nix: its GnuTLS is ../web's. x86 only.
#
# On, as nixpkgs: cairo, harfbuzz, PNG, JPEG, GIF, TIFF, WebP, GnuTLS, libxml2, SQLite, D-Bus, GSettings, modules. XPM is Emacs' own
# reader. Off, for what solnix lacks: librsvg (no SVG images), libtree-sitter (solnix's tree-sitter is the CLI only), libgccjit
# (native compilation). No sound: Emacs' configure has no sound driver for solaris.
{ base, world, graphics, cli, gtk, apps, gnutls, p11-kit }:
let
  inherit (base) zlib libxml2 ncurses pkgconf hostTools;
  inherit (base.nixChain) bzip2 brotli xz zstd;
  inherit (graphics) wayland wayland-protocols libxkbcommon mesa libdrm pixman libffi expat dbus;
  inherit (gtk) glib pcre2 libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy at-spi2-core gtk3;
  inherit (cli) libtiff libdeflate lerc libwebp giflib sqlite gmp6 nettle libtasn1 libidn2 libunistring python3;
  inherit (apps) gsettings-desktop-schemas desktop-file-utils;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
base.mkSrcPkg {
  pname = "emacs-pgtk"; version = "30.2";
  src = { url = "https://ftpmirror.gnu.org/gnu/emacs/emacs-30.2.tar.xz";
          sha256 = "b3f36f18a6dd2715713370166257de2fae01f9d38cfe878ced9b1e6ded5befd9"; };
  deps = [ world ncurses zlib libxml2 gnutls gmp6 sqlite giflib libtiff libwebp libpng libjpeg-turbo gsettings-desktop-schemas
    glib gtk3 cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy wayland libxkbcommon mesa dbus ];
  # the .pc Requires.private chains pkg-config walks through gtk3, libtiff and gnutls (headers and link-time only)
  linkDeps = [ pcre2 libffi bzip2 brotli expat pixman libdrm wayland-protocols libdeflate lerc xz zstd
    nettle libtasn1 libidn2 libunistring p11-kit ];
  nativeTools = [ pkgconf glib desktop-file-utils python3 ] ++ hostTools;
  build = ''
    # as emacs-nox: illumos declares FIONREAD in <sys/filio.h>, which src/inotify.c does not include
    grep -q '#include <sys/ioctl.h>' src/inotify.c || { echo "FATAL: anchor src/inotify.c" >&2; exit 1; }
    sed -i 's|#include <sys/ioctl.h>|#include <sys/ioctl.h>\n#include <sys/filio.h> /* FIONREAD on illumos */|' src/inotify.c
    # src/pgtkterm.c raises SIGIO for each GTK event it queues. configure calls SIGIO unusable on solaris, so Emacs installs no handler
    # and the first event killed it (default action, measured under weston). Do what the handler does; src/gtkutil.c has the same guard.
    [ "$(grep -c '^  raise (SIGIO);$' src/pgtkterm.c)" = 1 ] || { echo "FATAL: anchor src/pgtkterm.c" >&2; exit 1; }
    sed -i 's|^  raise (SIGIO);$|#ifdef USABLE_SIGIO\n  raise (SIGIO);\n#else\n  pending_signals = true;\n#endif|' src/pgtkterm.c
    # as nixpkgs: the dumper runs with an empty environment, so the dump keeps no build-time PATH (it is Emacs' exec-path until startup)
    grep -q '^RUN_TEMACS = ./temacs$' src/Makefile.in || { echo "FATAL: anchor src/Makefile.in" >&2; exit 1; }
    sed -i 's|^RUN_TEMACS = ./temacs$|RUN_TEMACS = env -i ./temacs|' src/Makefile.in
    CFLAGS="-O2 -D__EXTENSIONS__" ./configure --prefix="$out" --with-pgtk --with-modules --with-webp --with-sqlite3 \
      --without-rsvg --without-tree-sitter --without-native-compilation --without-imagemagick --without-lcms2 --without-xwidgets \
      --without-sound --without-gpm --without-selinux --without-mailutils --disable-build-details MAKEINFO=no
    gmake -j''${NIX_BUILD_CORES:-4}; gmake install
    rm -f "$out/share/info/dir"

    # Emacs records its source directory where no compiler flag reaches: a C string in the binary (temacs loads lisp/ from it, so it
    # must be real until the dump) and dump-time state in the pdmp. Map it to /build, as the prefix map does for compiler output
    # (gate B8). The replacement has the same length because both files hold strings by offset. The checks below run the result.
    LC_ALL=C sed -i 's|/var/tmp/srcpkg-|/build/./srcpkg-|g' "$out/bin/emacs-30.2" "$out"/libexec/emacs/30.2/*/emacs-*.pdmp
    if grep -rlaF "$W" "$out"; then echo "FATAL: the files above still name $W" >&2; exit 1; fi

    # NixOS's glib setup hook and wrapGAppsHook3, as evince (./gtk3.nix, which says why keyfile): the schemas move to a directory of
    # their own, and bin/emacs-30.2 (bin/emacs links to it) puts them, gsettings-desktop-schemas' and GTK's on XDG_DATA_DIRS.
    # exec -a "$0": Emacs and GTK take the program name, which is the Wayland app_id, from argv[0].
    s="$out/share/gsettings-schemas/emacs-pgtk-30.2/glib-2.0"; mkdir -p "$s"
    mv "$out/share/glib-2.0/schemas" "$s/"; rmdir "$out/share/glib-2.0"; glib-compile-schemas --strict "$s/schemas"
    mv "$out/bin/emacs-30.2" "$out/bin/.emacs-30.2-wrapped"
    printf '%s\n' '#!/usr/bin/bash' \
      "export XDG_DATA_DIRS=\"$out/share/gsettings-schemas/emacs-pgtk-30.2:${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1:${gtk3}/share:$out/share\''${XDG_DATA_DIRS:+:\$XDG_DATA_DIRS}\"" \
      'export GSETTINGS_BACKEND="''${GSETTINGS_BACKEND:-keyfile}"' \
      "exec -a \"\$0\" \"$out/bin/.emacs-30.2-wrapped\" \"\$@\"" > "$out/bin/emacs-30.2"
    chmod +x "$out/bin/emacs-30.2"

    ls "$out/libexec/emacs/30.2/"*"/emacs-"*".pdmp" > /dev/null || { echo "FATAL: no emacs pdmp (dump failed)" >&2; exit 1; }
    ${chk ''"$out/bin/emacs" --version'' "^GNU Emacs 30\\.2"}
    ${chk ''"$out/bin/emacs" -Q --batch --eval '(princ (+ 40 2))' '' "^42$"}
    # the window system and the libraries configure takes only if it finds them; batch Emacs knows both without a display
    cat > "$W/feat.el" <<'FEAT'
(princ (list (featurep 'pgtk) (featurep 'x) (featurep 'cairo) (featurep 'dbusbind) (gnutls-available-p) (libxml-available-p) (sqlite-available-p)
  (mapcar #'image-type-available-p '(png jpeg gif tiff webp xpm)) (and (string-match-p "HARFBUZZ" system-configuration-features) t)))
FEAT
    ${chk ''"$out/bin/emacs" -Q --batch -l "$W/feat.el"'' "^\\(t nil t t \\([^()]*gnutls[^()]*\\) t t \\(t t t t t t\\) t\\)$"}
    ${chk ''"$out/bin/emacsclient" --version'' "^emacsclient 30\\.2$"}

    # the launchers: valid entries, and programs and icons that exist (emacsclient.desktop starts sh, so only the first is looked up)
    desktop-file-validate "$out/share/applications/"*.desktop
    python3 ${../desktop/gtk/desktop-entry-check.py} "$out/share/applications/emacs.desktop" "$out/bin" "$out/share/icons/hicolor"
    grep -q "^Exec=sh -c .*exec $out/bin/emacsclient --alternate-editor= --reuse-frame " "$out/share/applications/emacsclient.desktop" \
      || { echo "FATAL: emacsclient.desktop:" >&2; grep "^Exec" "$out/share/applications/emacsclient.desktop" >&2; exit 1; }
  '';
}
