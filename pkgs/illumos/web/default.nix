# web/ -- WebKitGTK 6.0 (the GTK 4 API) and the libraries under it that solnix lacked (lane wk1, 2026-11-22): the network stack
# (./net.nix: libpsl, nghttp2, p11-kit, GnuTLS, libsoup 3, glib-networking, libsecret), then the image, font and text libraries
# WebKit links, then WebKitGTK itself. Its own dir, so no served drv moves: graphics/, cli/, desktop/gtk/ and apps/ are other
# lanes' files. x86 only. Store-only builds (mk-src-pkg nativeTools), each with an in-build check that runs the library on real
# input. Versions, sources and flags are nixpkgs 7f81d69's (the fork's pin) unless a comment says why; tarballs pinned by
# sha256, equal to nixpkgs' hashes (measured) where nixpkgs fetches the same file.
{ base, world, graphics, cli, gtk, apps, desktop, cargoPkg, media }:
let
  inherit (base) mkSrcPkg hostTools pkgconf;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  # fail unless <file> holds exactly <n> lines with <fixed string> (the anchor of a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  # a C test program against the just-installed library: <src> <link flags>
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
  mesonTools = [ gtk.meson_1_10 graphics.samurai cli.python3 pkgconf gtk.gtkTools ] ++ hostTools;
  mesonBuild = flags: ''
    export PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true ${flags}
    samu -C _b -j''${NIX_BUILD_CORES:-8}
    samu -C _b install
  '';
  # GObject introspection, as apps/default.nix: g-ir-scanner on PATH and the deps' GIRs on XDG_DATA_DIRS
  giNative = [ gtk.gobject-introspection ];
  giSh = "\n" + ''export HOME="$W" XDG_DATA_DIRS="$(for d in $depsArg $linkDepsArg; do printf '%s/share:' "$d"; done)"'';
  fetch = url: sha256: { inherit url sha256; };
  # a patch or data file, fetched once by Nix (a builtin:fetchurl FOD), by sha256
  fetchFile = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  h = { inherit base world graphics cli gtk apps desktop cargoPkg mkSrcPkg hostTools pkgconf chk anchor tprog mesonTools mesonBuild giNative giSh
    fetch fetchFile; };
in
let
  # the plugin sets a WebKit app's wrapper puts on GST_PLUGIN_SYSTEM_PATH_1_0 (NixOS: wrapGAppsHook's gst setup hook)
  gstPlugins = with media; [ gstreamer gst-plugins-base gst-plugins-good gst-plugins-bad gst-libav ];
  net = import ./net.nix h; libs = import ./libs.nix h; keyring = import ./keyring.nix (h // net); in
net // libs // keyring // rec {
  # with GStreamer (../media) for <video>, <audio>, Web Audio and WebCodecs: core, -base (app, pbutils, video, audio, gl) and
  # -bad (mpegts, codecparsers) at build time; orc for their .pc Requires.private
  webkitgtk_6_0 = import ./webkitgtk.nix (h // net // libs // {
    media = { deps = [ media.gstreamer media.gst-plugins-base media.gst-plugins-bad media.orc ]; }; });
  hylki = import ./hylki.nix (h // net // keyring // { webkitgtk = webkitgtk_6_0; inherit (media) gstreamer; inherit gstPlugins; });
}
