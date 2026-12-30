# apps/meld.nix -- Meld 3.22.3, the GTK 3 file/directory diff and merge tool from the maintainer's nix-config, and the three
# things solnix lacked to run it: pycairo and PyGObject (the Python bindings for cairo and for GObject introspection) and
# GtkSourceView 4 (the source-code editing widget Meld's file comparison panes are built on).
#
# Meld is a PyGObject application: it is pure Python (no C of its own), and at run time it does `from gi.repository import
# Gtk, GtkSource, ...`, which the GObject-introspection machinery (desktop/gtk/base.nix) resolves by loading the compiled
# .typelib of each library from GI_TYPELIB_PATH. So Meld needs, beyond the GTK 3 shared libraries solnix already builds:
#   * the typelibs of glib/gtk3/pango/gdk-pixbuf/at-spi2-core (already emitted by the gi-enabled gtk stack) plus GtkSource's;
#   * pygobject + pycairo on PYTHONPATH (the `gi` and `cairo` Python modules themselves);
#   * its GSettings schema, gsettings-desktop-schemas and GtkSourceView's style schemes on XDG_DATA_DIRS.
# The launcher this recipe writes sets all three, the way nixpkgs' wrapGAppsHook3 does for a GNOME app. Evince (apps/gtk3.nix)
# is the C-app analog; Meld differs only in also needing GI_TYPELIB_PATH and PYTHONPATH, because it is driven from Python.
#
# pycairo and PyGObject build with meson (their pyproject backend is meson-python, but meson installs the module directly, so
# no wheel frontend and no meson-python package is needed -- the same path nixpkgs takes). GtkSourceView 4 builds like the
# other gtk3 libraries, emitting its GtkSource-4 typelib. x86 only, store-only, each with an in-build check.
# gsettings-desktop-schemas and desktop-file-utils come from gtk3.nix (apps/default.nix threads its result in as `gtk3Apps`),
# so solnix builds one copy of each, shared with Evince, rather than a second.
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, mesonTools, mesonBuild, giNative, giSh, gtk3Apps, ... }:
let
  inherit (base) zlib libxml2 gettext;
  inherit (base.nixChain) bzip2 brotli;
  inherit (gtk3Apps) gsettings-desktop-schemas desktop-file-utils;
  inherit (gtk) glib pcre2 libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy
    at-spi2-core gtk3 gobject-introspection;
  inherit (graphics) wayland wayland-protocols libxkbcommon mesa libdrm pixman libffi expat dbus;
  python3 = cli.python3;
  py = "${python3}/bin/python3";
  site = "lib/python3.13/site-packages";
  fetch = url: sha256: { inherit url sha256; };
  gnome = path: fetch "https://download.gnome.org/sources/${path}";
  # .pc Requires.private walk through gtk3/pango/gdk-pixbuf (headers and link time only, as apps/gtk3.nix).
  pcPriv = [ pcre2 libffi zlib libpng libjpeg-turbo bzip2 brotli expat pixman libdrm wayland-protocols ];
  # the GTK 3 run-time deps a gtk3 program links (as apps/gtk3.nix gtkDeps).
  gtkDeps = [ glib gtk3 cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy wayland libxkbcommon mesa dbus ];
  # NixOS's glib setup hook (apps/gtk3.nix): a package's schemas go to share/gsettings-schemas/<name>/glib-2.0/schemas so two
  # packages' gschemas.compiled never collide in a profile; the launcher puts that dir on XDG_DATA_DIRS.
  moveSchemas = name: ''
    s="$out/share/gsettings-schemas/${name}/glib-2.0"; mkdir -p "$s"; mv "$out/share/glib-2.0/schemas" "$s/"; rmdir "$out/share/glib-2.0"
    glib-compile-schemas "$s/schemas"
  '';
  # NixOS's gtk3 dropIconThemeCache / desktop-file-utils hooks: a per-package cache in a profile shadows every other package's.
  dropCaches = ''rm -f "$out/share/icons/hicolor/icon-theme.cache" "$out/share/applications/mimeinfo.cache"'';
  # girepository-1.0 directory of a dep, for GI_TYPELIB_PATH (the typelibs live in lib/amd64, as the gi stack installs them).
  typelibDir = d: "${d}/lib/amd64/girepository-1.0";
in
rec {
  # pycairo 1.29.2 (LGPL-2.1-only OR MPL-1.1): the `cairo` Python module (Meld's py3cairo dependency). meson installs the
  # extension and py3cairo.pc directly (no wheel), so PyGObject's pkg-config find of py3cairo and Meld's py3cairo dependency
  # both resolve. The check imports the module and draws on a surface.
  pycairo = mkSrcPkg {
    pname = "pycairo"; version = "1.29.2";
    src = fetch "https://github.com/pygobject/pycairo/releases/download/v1.29.2/pycairo-1.29.2.tar.gz"
      "3e69fff74fe64f5ba2dfa31f67c6bdf26413342574047437d2ac520d35e9a489";
    deps = [ cairo freetype fontconfig ]; linkDeps = pcPriv;
    nativeTools = [ python3 pkgconf ] ++ mesonTools;
    build = ''
      export PYTHONDONTWRITEBYTECODE=1
      ${mesonBuild "-Dpython=${py} -Dtests=false"}
      [ -f "$out/${site}/cairo/_cairo.cpython-313.so" ] || { echo "FATAL: pycairo: no _cairo.so" >&2; exit 1; }
      [ -f "$out/lib/amd64/pkgconfig/py3cairo.pc" ] || { echo "FATAL: pycairo: no py3cairo.pc" >&2; exit 1; }
      ${chk ''PYTHONPATH="$out/${site}" ${py} -P -c "import cairo; s=cairo.ImageSurface(cairo.FORMAT_ARGB32,8,8); cairo.Context(s); print('pycairo', cairo.version)"'' "^pycairo 1\\.29\\.2$"}
    '';
  };

  # PyGObject 3.56.3 (LGPL-2.1-or-later; nixpkgs' version): the `gi` Python module -- the bridge from Python to GObject-introspection typelibs,
  # which is what makes `from gi.repository import Gtk` work. Needs gobject-introspection (libgirepository) and pycairo (the
  # gi.repository.cairo integration) at build. meson installs the module directly. The check loads a typelib through gi.
  pygobject3 = mkSrcPkg {
    pname = "pygobject"; version = "3.56.3";
    src = gnome "pygobject/3.56/pygobject-3.56.3.tar.gz"
      "12760e4a0e3d04b6eb95e06f7a27e362c826d567ea613373a92c003b6c70d2d6";
    deps = [ glib gobject-introspection libffi cairo freetype fontconfig pycairo ]; linkDeps = pcPriv;
    nativeTools = [ python3 pkgconf glib ] ++ mesonTools ++ giNative;
    build = ''
      export PYTHONDONTWRITEBYTECODE=1 CHARSET=UTF-8
      export PYTHONPATH="${pycairo}/${site}''${PYTHONPATH:+:$PYTHONPATH}"
      ${mesonBuild "-Dpython=${py} -Dpycairo=enabled -Dtests=false"}
      [ -f "$out/${site}/gi/_gi.cpython-313.so" ] || { echo "FATAL: pygobject: no _gi.so" >&2; exit 1; }
      # load GLib through gi to prove the typelib path works at import time (GLib-2.0.typelib comes from glib's gi build).
      ${chk ''GI_TYPELIB_PATH=${typelibDir glib} PYTHONPATH="$out/${site}:${pycairo}/${site}" ${py} -P -c "import gi; gi.require_version('GLib','2.0'); from gi.repository import GLib; print('pygobject', gi.__version__)"'' "^pygobject 3\\.56\\.3$"}
    '';
  };

  # GtkSourceView 4.8.4 (LGPL-2.1-or-later): the source-code editing widget (syntax highlighting, the diff gutter) Meld's panes
  # use. A gtk3 library like the others: meson, introspection on (so it emits GtkSource-4.typelib), no vala, no glade, no docs.
  gtksourceview4 = mkSrcPkg {
    pname = "gtksourceview4"; version = "4.8.4";
    src = gnome "gtksourceview/4.8/gtksourceview-4.8.4.tar.xz"
      "7ec9d18fb283d1f84a3a3eff3b7a72b09a10c9c006597b3fbabbb5958420a87d";
    deps = [ glib gtk3 cairo pango gdk-pixbuf fribidi libxml2 ] ++ gtkDeps;
    linkDeps = pcPriv ++ giNative;
    nativeTools = [ glib gettext libxml2 ] ++ mesonTools ++ giNative;
    build = ''
      export CHARSET=UTF-8${giSh}
      ${mesonBuild "-Dgir=true -Dvapi=false -Dglade_catalog=false -Dgtk_doc=false"}
      [ -f "$out/lib/amd64/girepository-1.0/GtkSource-4.typelib" ] || { echo "FATAL: gtksourceview4: no GtkSource-4.typelib" >&2; exit 1; }
      [ -f "$out/lib/amd64/pkgconfig/gtksourceview-4.pc" ] || { echo "FATAL: gtksourceview4: no gtksourceview-4.pc" >&2; exit 1; }
    '';
  };

  # Meld 3.22.3 (GPL-2.0-or-later): the diff/merge tool. Pure Python + PyGObject; meson installs the Python package, the
  # GSettings schema, the desktop/appdata entries and the icons (the help is not built: no itstool). The deps carry the typelibs the launcher names on
  # GI_TYPELIB_PATH; pygobject3 + pycairo carry the Python modules it names on PYTHONPATH. The launcher is nixpkgs'
  # wrapGAppsHook3 for a PyGObject app: GI_TYPELIB_PATH (every dep's girepository-1.0), PYTHONPATH (gi, cairo and meld's own
  # package), XDG_DATA_DIRS (Meld's own schema, gsettings-desktop-schemas, GtkSourceView's style schemes and gtk3's share),
  # and GSETTINGS_BACKEND=keyfile (solnix has no dconf; GIO's memory fallback forgets settings at exit, as evince notes).
  meld = mkSrcPkg {
    pname = "meld"; version = "3.22.3";
    src = gnome "meld/3.22/meld-3.22.3.tar.xz"
      "37f7f29eb1ff0fec4d8b088d5483c556de1089f6d018fe6d481993caf2499d84";
    deps = [ glib gtk3 gtksourceview4 pango gdk-pixbuf cairo pygobject3 pycairo gsettings-desktop-schemas ] ++ gtkDeps;
    # meson.build asks pkg-config for python3 and gtksourceview-4 (which Requires libxml-2.0); nothing links them.
    linkDeps = pcPriv ++ giNative ++ [ python3 libxml2 ];
    # meson_post_install.py runs glib-compile-schemas, gtk-update-icon-cache and update-desktop-database against $out/share
    # (no DESTDIR), so those tools must be on PATH; python3 compiles the installed sources.
    nativeTools = [ python3 glib gettext gtk3 desktop-file-utils ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8 PYTHONDONTWRITEBYTECODE=1
      # the help pages are built with itstool, which solnix lacks (as appstream, apps/gtk4.nix), and there is no yelp to show them.
      sed -i "/^subdir(.help.)$/d" meson.build
      ${mesonBuild "-Dbyte-compile=false"}
      ${dropCaches}
      ${moveSchemas "meld-3.22.3"}
      # The installed launcher is `#!/usr/bin/env python3`; point it at the store python3 and wrap the GI/Python/schema env.
      [ -x "$out/bin/meld" ] || { echo "FATAL: meld: no bin/meld" >&2; exit 1; }
      [ -f "$out/${site}/meld/meldapp.py" ] || { echo "FATAL: meld: python package not installed" >&2; exit 1; }
      mv "$out/bin/meld" "$out/bin/.meld-wrapped"
      sed -i "1s@.*@#!${py}@" "$out/bin/.meld-wrapped"
      tl="${typelibDir glib}:${typelibDir gtk3}:${typelibDir pango}:${typelibDir gdk-pixbuf}:${typelibDir at-spi2-core}:${typelibDir harfbuzz}:${typelibDir gtksourceview4}:${typelibDir gobject-introspection}"
      pp="$out/${site}:${pygobject3}/${site}:${pycairo}/${site}"
      xd="$out/share/gsettings-schemas/meld-3.22.3:${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1:${gtksourceview4}/share:${gtk3}/share:$out/share"
      printf '%s\n' '#!/usr/bin/bash' \
        "export GI_TYPELIB_PATH=\"$tl\''${GI_TYPELIB_PATH:+:\$GI_TYPELIB_PATH}\"" \
        "export PYTHONPATH=\"$pp\''${PYTHONPATH:+:\$PYTHONPATH}\"" \
        "export XDG_DATA_DIRS=\"$xd\''${XDG_DATA_DIRS:+:\$XDG_DATA_DIRS}\"" \
        'export GSETTINGS_BACKEND="''${GSETTINGS_BACKEND:-keyfile}"' \
        "exec -a \"\$0\" \"$out/bin/.meld-wrapped\" \"\$@\"" > "$out/bin/meld"
      chmod +x "$out/bin/meld"
      # the wrapper must carry GtkSource's typelib dir (the one solnix added for Meld) and pygobject on PYTHONPATH.
      grep -q "girepository-1.0:${gtksourceview4}" "$out/bin/meld" || { echo "FATAL: meld wrapper lacks GtkSource typelib" >&2; exit 1; }
      grep -q "${pygobject3}/${site}" "$out/bin/meld" || { echo "FATAL: meld wrapper lacks pygobject" >&2; exit 1; }
      ${anchor ''"$out/share/applications/org.gnome.Meld.desktop"'' 1 "Exec=meld"}
      # import Meld's entry module through the full GI/Python env, headless: proves every typelib and Python module resolves
      # (the usual "GTK app won't start" failure is a missing typelib at this import, not at first window).
      # GLib.unix_signal_add is what bin/meld calls at start; glib 2.88 moved it to GLibUnix and PyGObject maps the old name.
      env -i HOME="$W" CHARSET=UTF-8 \
        GI_TYPELIB_PATH="$tl" PYTHONPATH="$pp" GSETTINGS_BACKEND=memory \
        ${py} -P -c "import gi; gi.require_version('Gtk','3.0'); gi.require_version('GtkSource','4'); from gi.repository import GLib, Gtk, GtkSource, Gio, GdkPixbuf, Pango; GLib.unix_signal_add; import meld.conf; print('meld', meld.conf.__version__)" \
        > "$W/meld.chk" 2>&1 || { echo "FATAL: meld import check failed:" >&2; head -20 "$W/meld.chk" >&2; exit 1; }
      grep -qx "meld 3.22.3" "$W/meld.chk" || { echo "FATAL: meld import check: unexpected output:" >&2; head -20 "$W/meld.chk" >&2; exit 1; }
      echo "CHECK-OK: meld 3.22.3 GI import" >&2
    '';
  };
}
