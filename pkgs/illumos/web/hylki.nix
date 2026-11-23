# web/hylki.nix -- Hylki 1.49.1 (AGPL-3.0-or-later), hyprlab's GTK 4 / libadwaita email client (relm4, webkit6 for the message
# view and composer), on ../cargo.nix cargoPkg (nixpkgs' rustPlatform.buildRustPackage, reduced). The reference package is
# clementpoiret/hylki-flake's package.nix (what NixOS users install); its install steps and wrapper are followed here.
#
# Hylki finds several things by bare name at run time, which a Nix store does not answer. Each is pinned to a store path in
# the source before the build (./hylki-src-fixup.py, every edit anchored):
#   dlopen libgstreamer-1.0.so.0 (new-mail sounds), libenchant-2.so.2 (spell checking), libxcb.so.1 + libxcb-shm.so.0 (the
#   X11 tray-icon path); exec gpg, gpgconf (PGP), xdg-open (OAuth sign-in in the browser), sh (the restart helper).
# GStreamer is optional (`gstreamer` = null: no sounds; Hylki's loader then reports "no GStreamer" and carries on).
# The wrapper is NixOS's wrapGAppsHook4: GIO_EXTRA_MODULES for glib-networking (TLS inside WebKit), XDG_DATA_DIRS for the
# GSettings schemas and shared-mime-info, the locale dir, and GST_PLUGIN_SYSTEM_PATH_1_0 for the plugins WebKit's <video> and
# <audio> and the new-mail sounds play through.
{ base, world, graphics, cli, gtk, apps, desktop, mkSrcPkg, hostTools, chk, fetch, cargoPkg
, webkitgtk, libsoup_3, glib-networking, gnome-keyring, libpsl, nghttp2, gstreamer ? null, gstPlugins ? [ ], ... }:
let
  inherit (graphics) wayland libxkbcommon dbus;
  inherit (gtk) glib cairo pango gdk-pixbuf harfbuzz;
  inherit (apps) graphene;
  inherit (apps) gtk4 libadwaita poppler enchant shared-mime-info gsettings-desktop-schemas;
  inherit (cli) gnupg libxcb;
  inherit (desktop) xdg-utils;
  inherit (base) openssl bash gettext;
  # the -sys crates run pkg-config --libs on these: their .pc Requires.private chains (glib's pcre2 and libffi, cairo's, soup's)
  # must resolve too (pkg-config fails otherwise, measured: wayland-sys "libffi not found")
  pcPriv = [ graphics.libffi gtk.pcre2 base.zlib gtk.fontconfig gtk.freetype gtk.libpng gtk.libjpeg-turbo graphics.pixman
             base.nixChain.brotli base.nixChain.zstd cli.sqlite libpsl nghttp2 graphics.expat gtk.fribidi
             apps.appstream apps.libxmlb apps.libfyaml cli.lcms2 base.nixChain.curl cli.openjpeg cli.libtiff base.nixChain.xz
             cli.lerc cli.libdeflate cli.libwebp ];
  pin = {
    gst = if gstreamer == null then "libgstreamer-1.0.so.0" else "${gstreamer}/lib/amd64/libgstreamer-1.0.so.0";
    enchant = "${enchant}/lib/amd64/libenchant-2.so.2";
    xcb = "${libxcb}/lib/amd64/libxcb.so.1"; xcbShm = "${libxcb}/lib/amd64/libxcb-shm.so.0";
    gpg = "${gnupg}/bin/gpg"; gpgconf = "${gnupg}/bin/gpgconf"; xdgOpen = "${xdg-utils}/bin/xdg-open"; sh = "${bash}/bin/sh";
  };
in
cargoPkg {
  pname = "hylki"; version = "1.49.1";
  src = { url = "https://codeload.github.com/hyprlab/hylki/tar.gz/refs/tags/v1.49.1"; sha256 = "daee334efc01f357fb06b7d86b76aa3421152a3d3fd5a26bb75f790ee5647469"; };
  vendorHash = "sha256-VtZYBUCnhvLjEj+r3KrCeZvPgvysXE08uYph5qLEYV0=";
  bins = "hylki";
  libs = [ gtk4 libadwaita webkitgtk libsoup_3 glib cairo pango gdk-pixbuf harfbuzz graphene poppler openssl wayland libxkbcommon ]
    ++ pcPriv;
  # gettext-sys: the illumos libintl, as desktop/default.nix's pop-launcher. The bundled SQLCipher (rusqlite bundled-sqlcipher,
  # upstream's choice) builds its C against the store openssl's libcrypto.
  # glib-compile-resources on PATH: build.rs (glib-build-tools) runs it by bare name for the gresource bundle
  # lto=false: Hylki's release profile is thin LTO (codegen-units 1), and the .llvm.<hash> suffixes thin LTO gives promoted
  # locals came out different build to build (nix-store --check DIFFERS on wk1-b1 in .symtab/.strtab only, measured), as
  # helix's in cli/rust-dd1.nix
  env = ''export CARGO_PROFILE_RELEASE_LTO=false PATH="${glib}/bin:$PATH" GETTEXT_DIR="$gate" GETTEXT_LIB_DIR="$gate/usr/lib/amd64" GETTEXT_INCLUDE_DIR="$gate/usr/include" SOURCE_DATE_EPOCH=315532800 OPENSSL_DIR=${openssl} OPENSSL_LIB_DIR=${openssl}/lib/amd64 OPENSSL_INCLUDE_DIR=${openssl}/include'';
  # the vendor fixups every GTK/Wayland Rust client on solnix takes (rustix ioctls, wayland-backend's illumos socket arms,
  # polling's epoll backend: graphics/cosmic-comp-vendor-fixup.sh says why), then the source and vendor edits
  # (./hylki-src-fixup.py: the bare-name pins, the glibc stand-ins, keyring's Secret Service store on illumos)
  prep = ''
    PATH="''${python3:+$python3/bin:}$PATH"
    REQUIRED="rustix wayland-backend polling" /usr/bin/bash ${../graphics/cosmic-comp-vendor-fixup.sh} "$PWD/$V"
    # gtk4-rs gates the unix-print API (enumerate_printers, PrintUnixDialog, Printer) on target_os = "linux" as a proxy for
    # gtk4-unix-print, which solnix's gtk4 ships: Hylki's print preview finds the file printer through it
    python3 ${../graphics/cosmic-widen-linux.py} "$PWD/$V" gtk4
    python3 ${./hylki-src-fixup.py} "$PWD" '${builtins.toJSON pin}' "$PWD/$V"
  '';
  # hylki-flake's postInstall: icons, the desktop entry and metainfo (translated with msgfmt), the catalogues; then the
  # wrapper (wrapGAppsHook4's environment)
  man = ''
    app=co.hyprlab.Hylki
    for s in 256x256 512x512; do install -Dm644 data/icons/hicolor/$s/apps/$app.png "$out/share/icons/hicolor/$s/apps/$app.png"; done
    install -Dm644 data/icons/hicolor/scalable/apps/$app.svg "$out/share/icons/hicolor/scalable/apps/$app.svg"
    install -Dm644 data/icons/hicolor/symbolic/apps/$app-symbolic.svg "$out/share/icons/hicolor/symbolic/apps/$app-symbolic.svg"
    install -d "$out/share/applications" "$out/share/metainfo"
    ${gettext}/bin/msgfmt --desktop --template=data/$app.desktop -d po -o "$out/share/applications/$app.desktop"
    ${gettext}/bin/msgfmt --xml --template=data/$app.metainfo.xml -d po -o "$out/share/metainfo/$app.metainfo.xml"
    for po in po/*.po; do l=$(basename "$po" .po); install -d "$out/share/locale/$l/LC_MESSAGES"; ${gettext}/bin/msgfmt -o "$out/share/locale/$l/LC_MESSAGES/hylki.mo" "$po"; done
    mkdir -p "$out/libexec"; mv "$out/bin/hylki" "$out/libexec/hylki"
    cat > "$out/bin/hylki" <<EOF
#!${bash}/bin/bash
export GIO_EXTRA_MODULES="${glib-networking}/lib/amd64/gio/modules\''${GIO_EXTRA_MODULES:+:\$GIO_EXTRA_MODULES}"
export XDG_DATA_DIRS="$out/share:${gtk4}/share:${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1:${shared-mime-info}/share\''${XDG_DATA_DIRS:+:\$XDG_DATA_DIRS}"
export HYLKI_LOCALEDIR="$out/share/locale"
export GST_PLUGIN_SYSTEM_PATH_1_0="${builtins.concatStringsSep ":" (map (p: "${p}/lib/amd64/gstreamer-1.0") gstPlugins)}\''${GST_PLUGIN_SYSTEM_PATH_1_0:+:\$GST_PLUGIN_SYSTEM_PATH_1_0}"
exec -a "\$0" "$out/libexec/hylki" "\$@"
EOF
    chmod +x "$out/bin/hylki"
  '';
  # Hylki has no --version or --help: the run check starts the MCP relay (hylki --mcp; with no app listening and stdin at
  # EOF it exits) and the app itself with no display (GTK exits on it), both with every symbol bound; then the program must
  # name the pinned store paths, not the bare names
  check = ''
    for a in --mcp ""; do
      rc=0; (cd "$W"; unset WAYLAND_DISPLAY DISPLAY DBUS_SESSION_BUS_ADDRESS; export HOME="$W/hh" XDG_RUNTIME_DIR="$W/hh" LD_BIND_NOW=1
        mkdir -p "$W/hh"; chmod 700 "$W/hh"; timeout 30 "$out/bin/hylki" $a < /dev/null) > "$W/run.txt" 2>&1 || rc=$?
      if grep -Eq 'ld\.so\.1: .*fatal|relocation error|symbol not found' "$W/run.txt" || [ $rc -ge 124 ]; then
        echo "FATAL: run check hylki $a (rc=$rc):" >&2; head -20 "$W/run.txt" >&2; exit 1; fi
      echo "run check hylki $a: rc=$rc: $(head -c 200 "$W/run.txt" | tr '\n' ' ')" >&2
    done
    for p in ${pin.gst} ${pin.enchant} ${pin.gpg} ${pin.xdgOpen}; do
      grep -qF "$p" "$out/libexec/hylki" || { echo "FATAL: hylki does not name $p" >&2; exit 1; }
    done
    grep -q 'GST_PLUGIN_SYSTEM_PATH_1_0=' "$out/bin/hylki" || { echo "FATAL: wrapper has no GStreamer plugin path" >&2; exit 1; }
    # every XDG_DATA_DIRS entry with schemas has its compiled cache (GTK aborts on a missing schema: EmojiChooser, measured)
    for d in ${gtk4}/share ${gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1; do
      [ -f "$d/glib-2.0/schemas/gschemas.compiled" ] || { echo "FATAL: no compiled schemas in $d" >&2; exit 1; }
    done
  '';
}
