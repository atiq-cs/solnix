# media/camera.nix -- GNOME Snapshot 50.0 (the camera app; COSMIC has none that runs without libcamera) and what it needs that
# solnix lacked: glycin (the image loader Snapshot's gallery decodes with) and GStreamer's gtk4paintablesink (gst-plugins-rs,
# the viewfinder's sink). Snapshot finds the cameras through pipewire's GStreamer device provider (audio/default.nix's gst
# arg) and the Camera portal. A new file, so no served drv moves but pipewire's set. x86 only.
#
# glycin decodes each image in a loader PROCESS (glycin-loaders, one per decode), as on Linux. Upstream runs that process in
# bwrap with a seccomp filter and builds the external-loader path for Linux only (2.2 decodes in-process elsewhere). The patch
# (./patches/glycin-2.2.6-illumos.patch, drafted for upstream) takes the external path on illumos with sandbox mechanism
# NotSandboxed: process isolation without bwrap or seccomp, which illumos lacks. A solnix sandbox for the loaders
# (privileges(7) through solnix-sandbox-exec, around glycin-core's no_sandbox_command()) is follow-up work.
{ base, world, graphics, cli, gtk, apps, web, media, audio, cargoPkg, vendorOf, rust, mkSrcPkg, mesonTools, pcPriv }:
let
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  inherit (base) gettext;
  inherit (graphics) wayland libxkbcommon mesa libdrm dbus;
  inherit (gtk) glib libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf libepoxy at-spi2-core;
  inherit (cli) lcms2 libheif libtiff;
  inherit (web) libjxl;
  inherit (media) gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad orc;
  inherit (apps) gtk4 libadwaita graphene appstream shared-mime-info desktop-file-utils;
  # meson + samurai, the meson tier's install (media/default.nix's mesonBuild)
  mesonBuild = flags: ''
    export PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true ${flags}
    samu -C _b -j''${NIX_BUILD_CORES:-8}
    samu -C _b install
  '';
  # NixOS's dropIconThemeCache / desktop-file-utils hooks (apps/gtk3.nix's dropCaches)
  dropCaches = ''rm -f "$out/share/icons/hicolor/icon-theme.cache" "$out/share/applications/mimeinfo.cache"'';
  gtkLibs = [ glib cairo pango gdk-pixbuf harfbuzz fribidi fontconfig freetype at-spi2-core libepoxy wayland libxkbcommon mesa dbus
    graphene gtk4 libtiff ];
  # The env every cargo build here takes, as cargo-build.sh sets it for cargoPkg: rustc links through the meson build's gcc
  # wrapper (store RUNPATH baked at link time), debug info kept for $debug, the build dir and rust remapped out of the NAR,
  # thin LTO off (its .llvm.<hash> symbol suffixes differ build to build: helix, hylki), the illumos libintl for gettext-sys.
  # rustc links with an absolute -o under $W, and illumos ld names the output's STT_FILE symbol (.SUNW_ldynsym, .symtab) after
  # the -o path as given, so the NAR named mk-src-pkg's build dir (gate B8, measured): rustld hands cc64 that path relative
  # to the linker's cwd, as c-recipes4.nix's svt-av1 does with its -o.
  cargoEnv = ''
    printf '%s\n' '#!/usr/bin/bash' 'a=(); o=0' \
      'for x in "$@"; do [ $o = 1 ] && x=$(realpath --relative-to=. "$x"); [ "$x" = -o ] && o=1 || o=0; a+=("$x"); done' \
      "exec $W/cc64 \"\''${a[@]}\"" > "$W/rustld"
    chmod +x "$W/rustld"
    export CARGO_HOME="$W/cargo-home" CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER="$W/rustld" CARGO_PROFILE_RELEASE_LTO=false
    export CARGO_PROFILE_RELEASE_DEBUG=2 CARGO_PROFILE_RELEASE_STRIP=none CARGO_BUILD_JOBS=''${NIX_BUILD_CORES:-8}
    export RUSTFLAGS="--remap-path-prefix=$W=/build --remap-path-prefix=${rust}=/build/rust" SOURCE_DATE_EPOCH=315532800
    export GETTEXT_DIR="$gate" GETTEXT_LIB_DIR="$gate/usr/lib/amd64" GETTEXT_INCLUDE_DIR="$gate/usr/include"
  '';
  # vendor <dir>: cargo's source replacement onto a vendor dir (the FOD copied writable, for the vfix edits)
  useVendor = v: ''
    cp -a ${v} "$W/vendor"; find "$W/vendor" ! -type l -exec chmod u+w {} +
    mkdir -p .cargo; sed 's|directory = "vendor"|directory = "'"$W/vendor"'"|' ${v}/.cargo-config.toml > .cargo/config.toml
    cmp -s Cargo.lock ${v}/.Cargo.lock || { echo "FATAL: vendor FOD is for another Cargo.lock" >&2; exit 1; }
  '';
  # The GTK/Wayland client fixups every Rust client on solnix takes (polling's epoll backend, rustix ioctls: cosmic-comp-
  # vendor-fixup.sh says why), on the crates this vendor dir has.
  clientFixups = crates: ''REQUIRED="${crates}" /usr/bin/bash ${../graphics/cosmic-comp-vendor-fixup.sh} "$W/vendor" >&2'';
in
rec {
  # glycin 2.2.6 (MPL-2.0 OR LGPL-2.1-or-later): libglycin-2 and libglycin-gtk4-2 (the C API Snapshot's Rust bindings link)
  # and the loaders: image-rs (PNG, JPEG, GIF, WebP, TIFF, ...), heif (libheif) and jxl (libjxl). No svg loader (librsvg is
  # not packaged), no thumbnailer, no introspection. The source is the GitLab tag archive, not the release tarball: the
  # tarball swaps the workspace's glycin, glycin-core, glycin-utils and glycin-common path crates for crates.io copies, and the
  # patch edits those crates. One drv, as nixpkgs' libglycin + libglycin-gtk4 + glycin-loaders: one cargo workspace.
  # The checks: every loader's config names its store path, and libglycin decodes a PNG and a JPEG through the image-rs
  # loader (a separate process), and reports a damaged PNG as an error.
  glycin-src = import <nix/fetchurl.nix> { name = "glycin-2.2.6.tar.gz";
    url = "https://gitlab.gnome.org/GNOME/glycin/-/archive/2.2.6/glycin-2.2.6.tar.gz";
    sha256 = "b020a0725fa0672e31c9a7f3d4444b5551793ec861cf4ee52c2d0ec388d14796"; };
  glycin-vendor = vendorOf { pname = "glycin-2.2.6"; src = glycin-src; narHash = "sha256-BDU810yaDeM0KXS1/r1H73aEU5nrqBUMdeBqsWr4vu8="; };
  glycin = mkSrcPkg {
    pname = "glycin"; version = "2.2.6";
    src = { inherit (glycin-src) url; sha256 = "b020a0725fa0672e31c9a7f3d4444b5551793ec861cf4ee52c2d0ec388d14796"; };
    deps = [ world glib lcms2 libheif libjxl ] ++ gtkLibs;
    linkDeps = pcPriv ++ [ cli.libde265 cli.x265 cli.dav1d cli.libhwy libjpeg-turbo base.nixChain.brotli ];
    nativeTools = [ rust glib gettext cli.gnupatch ] ++ mesonTools;
    build = ''
      patch -p1 < ${./patches/glycin-2.2.6-illumos.patch}
      ${useVendor glycin-vendor}
      ${cargoEnv}
      # glycin's loaders and libglycin are installed from cargo's release dir (meson's cp of target/release/<name>)
      ${mesonBuild "--libexecdir=libexec -Dlto=false -Dglycin-loaders=true -Dloaders=glycin-image-rs,glycin-heif,glycin-jxl -Dlibglycin=true -Dlibglycin-gtk4=true -Dglycin-thumbnailer=false -Dintrospection=false -Dvapi=false -Dcapi_docs=false -Dtests=false"}
      # the thumbnailer entries name glycin-thumbnailer, which is not built here (nixpkgs' glycin-loaders drops them too)
      rm -r "$out/share/thumbnailers"
      for l in glycin-image-rs glycin-heif glycin-jxl; do
        c="$out/share/glycin-loaders/2+/conf.d/$l.conf"
        grep -qxF "Exec = $out/libexec/glycin-loaders/2+/$l" "$c" || grep -qxF "Exec=$out/libexec/glycin-loaders/2+/$l" "$c" \
          || { echo "FATAL: $c does not name the store loader" >&2; exit 1; }
      done
      for l in glycin-2 glycin-gtk4-2; do
        "$IB/elfdump" -d "$out/lib/amd64/lib$l.so.0" | grep -q "SONAME.*lib$l.so.0" || { echo "FATAL: lib$l SONAME" >&2; exit 1; }
      done
      # libglycin through its C API: decode with the loaders just installed (XDG_DATA_DIRS = $out/share), one loader process
      cat > "$W/t.c" <<'TPROG'
#include <glycin.h>
#include <stdio.h>
int main(int argc, char **argv) {
  GError *e = NULL;
  GlyLoader *l = gly_loader_new(g_file_new_for_path(argv[1]));
  GlyImage *i = gly_loader_load(l, &e);
  if (!i) { printf("error: %s\n", e->message); return 2; }
  GlyFrame *f = gly_image_next_frame(i, &e);
  if (!f) { printf("error: %s\n", e->message); return 3; }
  printf("ok %s %ux%u\n", gly_image_get_mime_type(i), gly_frame_get_width(f), gly_frame_get_height(f));
  return 0;
}
TPROG
      "$CC" $(PKG_CONFIG_LIBDIR="$out/lib/amd64/pkgconfig:$PKG_CONFIG_LIBDIR" pkg-config --cflags --libs glycin-2) "$W/t.c" \
        -Wl,-R,"$out/lib/amd64" -o "$W/t"
      python3 -c 'import struct, zlib
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
raw = b"".join(b"\0" + b"\xff\0\0" * 8 for _ in range(6))
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 8, 6, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
open("'"$W"'/ok.png", "wb").write(png)
bad = bytearray(png); bad[-20] ^= 0xff; open("'"$W"'/bad.png", "wb").write(bytes(bad))'
      ${libjpeg-turbo}/bin/cjpeg -quality 90 > "$W/ok.jpg" < <(python3 -c 'import sys; sys.stdout.buffer.write(b"P6\n16 8\n255\n" + b"\x10\x80\xf0" * 128)')
      t() { env -i HOME="$W" XDG_DATA_DIRS="$out/share" XDG_DATA_HOME="$W/none" "$W/t" "$1"; }
      ${chk ''t "$W/ok.png"'' "^ok image/png 8x6$"}
      ${chk ''t "$W/ok.jpg"'' "^ok image/jpeg 16x8$"}
      ${chk ''t "$W/bad.png"'' "^error: .*(CRC|crc|checksum|Invalid|invalid)"}
    '';
  };

  # gst-plugin-gtk4 0.15.2 (MPL-2.0): gtk4paintablesink, the GStreamer sink Snapshot's viewfinder draws with. The crates.io
  # crate, built with plain cargo (one cdylib; nixpkgs builds gst-plugins-rs through cargo-c, which only adds the .pc file and
  # the install step here). Features as gst-plugins-rs' meson picks for this gst-plugins-base (GL winsys wayland: waylandegl)
  # and GTK 4.22 (gtk_v4_20). No dmabuf: its code is Linux-only (target_os = "linux" in sink/frame.rs). The check: GStreamer
  # loads the plugin and lists the element.
  gst-plugin-gtk4 = cargoPkg {
    pname = "gst-plugin-gtk4"; version = "0.15.2";
    src = { url = "https://static.crates.io/crates/gst-plugin-gtk4/0.15.2/download";
            sha256 = "9d22a27972c25e706b428e78356458446314c70eb31aef07d4a32b843a6dea94"; };
    vendorHash = "sha256-tAppiTsFmAeXdVVMcIP8oDQFejjTte6eO1OmZU9UhDk=";
    bins = ""; noDefault = true; features = "waylandegl,gtk_v4_20";
    libs = [ gstreamer gst-plugins-base orc gtk4 libdrm ] ++ gtkLibs ++ pcPriv;
    env = ''export CARGO_PROFILE_RELEASE_LTO=false'';
    man = ''
      mkdir -p "$out/lib/amd64/gstreamer-1.0"
      "$python3/bin/python3" -c 'import os,sys; fd = os.open(sys.argv[1], os.O_RDONLY); os.fsync(fd); os.close(fd)' target/release/libgstgtk4.so
      cp target/release/libgstgtk4.so "$out/lib/amd64/gstreamer-1.0/"
      rmdir "$out/bin"
    '';
    check = ''
      export GST_REGISTRY_1_0="$W/registry.bin" GST_PLUGIN_SCANNER_1_0=${gstreamer}/libexec/gstreamer-1.0/gst-plugin-scanner
      export GST_PLUGIN_SYSTEM_PATH_1_0="$out/lib/amd64/gstreamer-1.0:${gstreamer}/lib/amd64/gstreamer-1.0:${gst-plugins-base}/lib/amd64/gstreamer-1.0"
      ${gstreamer}/bin/gst-inspect-1.0 gtk4paintablesink > "$W/insp" 2>&1 || { echo "FATAL: gst-inspect-1.0 gtk4paintablesink" >&2; head "$W/insp" >&2; exit 1; }
      grep -q 'GTK 4 Paintable Sink' "$W/insp" || { echo "FATAL: not the gtk4 sink" >&2; head "$W/insp" >&2; exit 1; }
    '';
  };

  # Snapshot 50.0 (GPL-3.0-or-later): GNOME's camera, nixpkgs' meson build with its in-tarball vendor/. Off: x11 (no X11
  # backend in solnix's gtk4). Its meson's libseccomp lookup is for the glycin crate, which links none here (glycin.pc
  # has no libseccomp off Linux), so the line is dropped. The wrapper is NixOS's wrapGAppsHook4: the schemas of Snapshot,
  # GTK and gsettings-desktop-schemas, glycin's loaders and the MIME database on XDG_DATA_DIRS, and the GStreamer plugins
  # it asks for (camerabin, gtk4paintablesink, pipewire, videorate; aperture's check_plugins) plus the -good presets
  # nixpkgs adds. GSETTINGS_BACKEND=keyfile as Evince (apps/gtk3.nix says why). Checks: --help (every symbol bound), the launcher entry, and
  # that the wrapper's GStreamer path lists the four plugins aperture needs.
  snapshot = mkSrcPkg {
    pname = "snapshot"; version = "50.0";
    src = { url = "https://download.gnome.org/sources/snapshot/50/snapshot-50.0.tar.xz";
            sha256 = "ec9daf9883eb90330911bb51e6b69eed8c9dbdd5438e864adc90ee55a5fe9eed"; };
    deps = [ world glib gtk4 libadwaita glycin lcms2 gstreamer gst-plugins-base gst-plugins-bad appstream ] ++ gtkLibs;
    linkDeps = pcPriv ++ [ orc libdrm libjpeg-turbo apps.libxmlb apps.libfyaml base.libxml2 base.nixChain.curl base.nixChain.zstd
      base.nixChain.xz ];
    nativeTools = [ rust glib gettext desktop-file-utils gtk4 ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      [ "$(grep -c "^dependency('libseccomp'" meson.build)" = 1 ] || { echo "FATAL: snapshot libseccomp anchor" >&2; exit 1; }
      sed -i "/^dependency('libseccomp'/d" meson.build
      cp -a vendor "$W/vendor"; find "$W/vendor" ! -type l -exec chmod u+w {} +
      sed -i 's|directory = "vendor"|directory = "'"$W/vendor"'"|' .cargo/config.toml
      grep -q "$W/vendor" .cargo/config.toml || { echo "FATAL: snapshot vendor config" >&2; exit 1; }
      ${clientFixups "polling rustix"}
      ${cargoEnv}
      # one codegen unit: with 16, cargo's thin local LTO gave promoted locals .llvm.<hash> names that differed build to
      # build (--check DIFFERS in .symtab/.dynstr only, measured on snap1-s1), as helix's in cli/rust-dd1.nix
      export CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1
      ${mesonBuild "-Dx11=disabled"}
      ${dropCaches}
      s="$out/share/gsettings-schemas/snapshot-50.0/glib-2.0"; mkdir -p "$s"; mv "$out/share/glib-2.0/schemas" "$s/"; rmdir "$out/share/glib-2.0"
      glib-compile-schemas "$s/schemas"
      sed -i "s|^Exec=snapshot|Exec=$out/bin/snapshot|" "$out/share/applications/org.gnome.Snapshot.desktop"
      grep -qxF "Exec=$out/bin/snapshot --gapplication-service" "$out/share/dbus-1/services/org.gnome.Snapshot.service" \
        || { echo "FATAL: snapshot D-Bus service Exec" >&2; exit 1; }
      mv "$out/bin/snapshot" "$out/bin/.snapshot-wrapped"
      printf '%s\n' '#!/usr/bin/bash' \
        "export XDG_DATA_DIRS=\"$s/..:${apps.gsettings-desktop-schemas}/share/gsettings-schemas/gsettings-desktop-schemas-50.1:${gtk4}/share:${glycin}/share:${shared-mime-info}/share:$out/share\''${XDG_DATA_DIRS:+:\$XDG_DATA_DIRS}\"" \
        "export GST_PLUGIN_SYSTEM_PATH_1_0=\"${gstPath}\''${GST_PLUGIN_SYSTEM_PATH_1_0:+:\$GST_PLUGIN_SYSTEM_PATH_1_0}\"" \
        "export GST_PRESET_PATH=\"${gst-plugins-good}/share/gstreamer-1.0/presets\''${GST_PRESET_PATH:+:\$GST_PRESET_PATH}\"" \
        'export GSETTINGS_BACKEND="''${GSETTINGS_BACKEND:-keyfile}"' \
        "exec -a \"\$0\" \"$out/bin/.snapshot-wrapped\" \"\$@\"" > "$out/bin/snapshot"
      chmod +x "$out/bin/snapshot"
      ${chk ''env -i HOME="$W" "$out/bin/snapshot" --help'' "Enable debug messages"}
      python3 ${../desktop/gtk/desktop-entry-check.py} "$out/share/applications/org.gnome.Snapshot.desktop" "$out/bin" "$out/share/icons/hicolor"
      export GST_REGISTRY_1_0="$W/registry.bin" GST_PLUGIN_SCANNER_1_0=${gstreamer}/libexec/gstreamer-1.0/gst-plugin-scanner
      export GST_PLUGIN_SYSTEM_PATH_1_0="${gstPath}"
      for p in camerabin gtk4 pipewire videorate; do
        ${gstreamer}/bin/gst-inspect-1.0 $p > /dev/null 2>&1 || { echo "FATAL: Snapshot's GStreamer path has no $p" >&2; exit 1; }
      done
    '';
  };
  # the plugin dirs Snapshot's wrapper puts on GST_PLUGIN_SYSTEM_PATH_1_0
  gstPath = builtins.concatStringsSep ":" (map (p: "${p}/lib/amd64/gstreamer-1.0")
    [ gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad gst-plugin-gtk4 audio.pipewire ]);
}
