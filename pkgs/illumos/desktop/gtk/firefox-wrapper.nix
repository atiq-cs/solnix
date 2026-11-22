# desktop/gtk/firefox-wrapper.nix -- nixpkgs' wrapFirefox for solnix: firefox and firefox-esr are this small derivation
# over the built browser (firefox-unwrapped, firefox-esr-unwrapped), so a run-time library or variable is added without
# rebuilding Firefox. What it does, as nixpkgs' wrapper.nix does on Linux:
#   * links the unwrapped tree into $out and copies lib/firefox/firefox and firefox-bin (Firefox finds its libraries and
#     omni.ja relative to its own real path, so the executable must live in $out);
#   * writes bin/firefox with LD_LIBRARY_PATH prefixed by the libraries it dlopen()s (speechSynthesisSupport: libspeechd.so.2,
#     SpeechDispatcherService.cpp's PR_LoadLibrary), MOZ_APP_LAUNCHER, MOZ_LEGACY_PROFILES=1, MOZ_ALLOW_DOWNGRADE=1, and
#     MOZ_ENABLE_WAYLAND=1 as the unwrapped build's own launcher has;
#   * rewrites the desktop entry and the icon links to point into $out.
# Not done (nothing here needs it yet): extra prefs/policies, native messaging hosts, GTK_PATH, gsettings schemas, xdg-utils
# on PATH. The unwrapped build's own launcher (bin/firefox) is replaced, as nixpkgs replaces it.
{ browser, coreutils, findutils, gnused, bash, speechd }:
let
  libPath = "${speechd}/lib/amd64";
in
derivation {
  inherit (browser) name pname;
  system = "x86_64-solaris";
  builder = "${bash}/bin/bash";
  inherit browser libPath;
  PATH = "${coreutils}/bin:${findutils}/bin:${gnused}/bin";
  args = [ "-c" ''
    set -eu
    [ -x "$browser/lib/firefox/firefox" ] || { echo "FATAL: $browser has no lib/firefox/firefox" >&2; exit 1; }
    [ -f "${speechd}/lib/amd64/libspeechd.so.2" ] || { echo "FATAL: no libspeechd.so.2 in ${speechd}" >&2; exit 1; }
    # Link the runtime; copy the executables, which resolve paths from their own location.
    cd "$browser"
    find . -type d -exec mkdir -p "$out"/{} \;
    find . \( -type f -o -type l \) ! -path ./bin/firefox ! -path ./lib/firefox/firefox ! -path ./lib/firefox/firefox-bin \
      ! -path ./share/applications/firefox.desktop -exec ln -s "$browser"/{} "$out"/{} \;
    for f in lib/firefox/firefox lib/firefox/firefox-bin; do cp "$browser/$f" "$out/$f"; chmod 0555 "$out/$f"; done
    # The icon links are relative into lib/firefox and the tree is linked file by file, so they resolve inside $out as is.
    sed "s|$browser|$out|g" "$browser/share/applications/firefox.desktop" > "$out/share/applications/firefox.desktop"
    printf '%s\n' "#!${bash}/bin/bash" \
      "export LD_LIBRARY_PATH=$libPath\''${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}" \
      'export MOZ_APP_LAUNCHER=firefox MOZ_LEGACY_PROFILES=1 MOZ_ALLOW_DOWNGRADE=1' \
      'export MOZ_ENABLE_WAYLAND=''${MOZ_ENABLE_WAYLAND-1}' \
      "exec $out/lib/firefox/firefox \"\$@\"" > "$out/bin/firefox"
    chmod 0555 "$out/bin/firefox"
    [ -n "$(sed -n "\\|^export LD_LIBRARY_PATH=$libPath|p" "$out/bin/firefox")" ] \
      || { echo "FATAL: wrapper lacks the speechd path" >&2; exit 1; }
    [ -z "$(find "$out" -type l ! -exec test -e {} \; -print | head -1)" ] || { echo "FATAL: dangling links in $out" >&2; exit 1; }
  '' ];
}
