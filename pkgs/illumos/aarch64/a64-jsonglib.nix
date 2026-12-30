# aarch64/a64-jsonglib.nix -- json-glib 1.10.8 for aarch64 without GObject introspection (arch4, 2026-11-25). aarch64's glib has
# no gobject-introspection yet (../desktop/gtk/base.nix giTools = null there), so this is nixpkgs' cross build of json-glib
# (-Dintrospection=disabled): the library and its tools, no GIR or typelib. x86's json-glib (../media/default.nix) has GI and
# stays as it is. The pname and version are the aarch64 queue job's. A new file, so no served drv moves. Called from
# ./a64r-pkgs.nix with audioA's sets: gtk's meson, graphics' samurai, the store python3, gtk/base.nix's glib.
{ mkSrcPkg, world, hostTools, pkgconf, samurai, meson, python3, gtkTools, glib, pcPriv, gettext }:
let
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
{
  # json-glib (LGPL-2.1-or-later): GLib's JSON parser and generator, meson as nixpkgs, introspection off (above); no docs, man
  # pages or installed tests. The check pretty-prints a document with the installed json-glib-format.
  json-glib = mkSrcPkg {
    pname = "json-glib"; version = "1.10.8";
    src = { url = "https://download.gnome.org/sources/json-glib/1.10/json-glib-1.10.8.tar.xz";
            sha256 = "55c5c141a564245b8f8fbe7698663c87a45a7333c2a2c56f06f811ab73b212dd"; };
    deps = [ world glib ]; linkDeps = pcPriv;
    nativeTools = [ glib gettext meson samurai python3 pkgconf gtkTools ] ++ hostTools;
    build = ''
      export CHARSET=UTF-8 PYTHONDONTWRITEBYTECODE=1
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        -Dintrospection=disabled -Ddocumentation=disabled -Dgtk_doc=disabled -Dman=false -Dtests=false -Dinstalled_tests=false \
        -Dconformance=false
      samu -C _b -j''${NIX_BUILD_CORES:-8}; samu -C _b install
      printf '{"a":[1,2],"b":"solnix"}' > "$W/t.json"
      ${chk ''"$out/bin/json-glib-format" --prettify "$W/t.json" | tr -d ' \n' '' "^\\{\"a\":\\[1,2\\],\"b\":\"solnix\"\\}$"}
    '';
  };
}
