# graphics/cosmic.nix -- COSMIC rust programs (cosmic-comp, cosmic-term) as solnix
# derivations: rust199 + the from-source gcc + the graphics libs here. Same shape as
# solnix-pkgs cosmic-term.nix (a cargo-vendor FOD + an offline build), without the
# nixpkgs stdenv: the fork world it needs does not build (cosmic2/fork-world-blockers.md).
{ rust, gcc, gate, libc, world, gccLib, cacert, graphics, openssl, tools, python3, bash, libx11 ? null, libclang ? null, inputStack ? null, pipewire ? null }:
let
  # libx11: the in-store libX11.so.6 on every cosmic binary's RUNPATH + closure.  tiny_xlib (a winit X11
  # transitive dep every GUI cosmic binary pulls) dlopens "libX11.so.6" from a #[ctor]; with the store lib on
  # the RUNPATH the runtime linker resolves the dlopen to it, not the headless builder's system /usr/lib libX11
  # (which faults in libc tdb sync at ctor-load and at fini-teardown).  null on the OI bhost path (libx11 unbuilt).
  rtLibs = [ libc world gcc.lib ] ++ (if libx11 != null then [ libx11 ] else [ ]);
  fixupFiles = [ "cosmic-comp-vendor-fixup.sh" "cosmic-comp-udev-illumos.py" "cosmic-widen-linux.py" "cosmic-apps-src-fixup.py"
    "cosmic-data.sh" "cosmic-comp-src-fixup.py" "greetd-illumos.py" "pam-sys05-illumos.py" ];
  # the source tarball unpacked by Nix (libarchive), as cargo.nix's unpack: a solnix host's tar execs the absent gzcat.
  unpack = srcTar: derivation { name = "${srcTar.name}-unpacked"; system = "builtin"; builder = "builtin:unpack-channel";
    src = srcTar; channelName = "tree"; };
  # cargo vendor needs the network; the output is pinned by its NAR hash (an FOD). Store tools only
  # (cargo.nix pattern): Nix unpacks the tarball, PATH is the store set, no host tar/gzcat.
  vendorOf = { pname, src, narHash }: derivation {
    name = "${pname}-vendor"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack src; inherit rust;
    SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    PATH = "${rust}/bin:${tools}/bin:${world}/bin:${world}/usr/bin";   # rust on PATH: cargo vendor runs rustc -vV for some workspaces
    outputHashMode = "recursive"; outputHashAlgo = "sha256"; outputHash = narHash;
    args = [ "-c" ''
      set -eu; export HOME=$PWD CARGO_HOME=$PWD/ch
      cp -RP "$src/tree" s; find s ! -type l -exec chmod u+w {} +; cd s   # unpacked by Nix (no host tar/gzcat)
      cargo vendor --locked "$out" > config.toml
      cp Cargo.lock "$out/.Cargo.lock"
      # cargo's own source-replacement config, with the vendor dir made relocatable
      sed "s|$out|vendor|" config.toml > "$out/.cargo-config.toml"
      grep -q 'directory = "vendor"' "$out/.cargo-config.toml" || { echo "FATAL: vendor config" >&2; exit 1; }
    '' ];
  };
  # realInput: solnix's libudev (+ libinput for cosmic-comp) linked for real instead of the link-only STUBs (tpad4).
  realUdev = if inputStack == null then [ ] else [ inputStack.libudev-solnix ];
  realLibinput = if inputStack == null then [ ] else [ inputStack.libudev-solnix inputStack.libinput inputStack.libevdev inputStack.mtdev ];
  cargoApp = { pname, version, src, vendor, libs, required, stubs ? false, realInput ? (if stubs then realUdev else [ ]), features ? "", prep ? "", bins, wrap ? "", NO_SOFTBUFFER_KMS ? "",
               cargoArgs ? "", install ? "", check ? "", appFixups ? "", env ? { } }: (a: derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); })) ({
    name = "${pname}-${version}"; inherit pname version; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack src; inherit vendor rust gate tools python3 world;
    # the shebang of what ships (the bin/ wrappers, start-cosmic): the store bash itself, as nixpkgs' patchShebangs writes.
    # $tools is a build-time farm whose bin/ also links into the seed build tools (a second world in every closure that
    # named $tools/bin/bash: measured 2026-11-16, all 14 served COSMIC apps carried both illumos-userland outs).
    runtimeBash = "${bash}/bin/bash";
    gcc = gcc; gccLibDir = "${gccLib}/lib";
    libDirs = builtins.concatStringsSep " " (map (d: "${d}") (libs ++ realInput ++ rtLibs));
    REAL_INPUT_LIBS = (if realInput != [ ] then "libudev.so.1" else "") + (if builtins.length realInput > 1 then " libinput.so.10" else "");
    inherit features prep bins wrap NO_SOFTBUFFER_KMS cargoArgs install check appFixups; REQUIRED = required;
    stubsSh = if stubs then ./cosmic-comp-stubs.sh else "";
    tsErrnoGate = ../ts-errno-gate.sh; zeroChecksum = ../zero-checksum.sh;
    # Only the files the builders read from $fixups (cosmic-build.sh, the preps in cosmic.nix and cosmic-apps.nix, and the
    # two scripts that find a sibling by their own path), not all of graphics/: with ./. every edit under graphics/ (a mesa
    # recipe, a libdrm patch, this file) moved every COSMIC out. A file a builder starts reading must be added here.
    fixups = builtins.path { name = "cosmic-fixups"; path = ./.; filter = p: t:
      builtins.elem (builtins.baseNameOf p) fixupFiles || builtins.match ".*/graphics/cosmic-comp(/.*)?" p != null; };
    args = [ ./cosmic-build.sh ];
  } // env);
  src = repo: sha256: import <nix/fetchurl.nix> {
    name = "${repo}-epoch-1.11.0.tar.gz"; url = "https://codeload.github.com/pop-os/${repo}/tar.gz/refs/tags/epoch-1.11.0"; inherit sha256; };
  # cargo vendor NAR hashes (FODs). A new one: set it to lib.fakeHash, build, copy the "got:".
  vendorHashes = import ./cosmic-vendor-hashes.nix;
in import ./cosmic-apps.nix { inherit src vendorOf cargoApp graphics vendorHashes openssl libclang pipewire; }
// rec {
  cosmic-comp-src = import <nix/fetchurl.nix> {
    url = "https://codeload.github.com/pop-os/cosmic-comp/tar.gz/refs/tags/epoch-1.11.0";
    sha256 = "c07778440f25e909358a37f293ddf403a28a153b02eedb30b61b846a7142ba60"; };
  cosmic-comp-vendor = vendorOf { pname = "cosmic-comp-1.11.0"; src = cosmic-comp-src;
    narHash = "sha256-QwUZzAcdHCDDyqJrd1+iFJ86PNg4FUXSeHPkuuTSJwA="; };
  cosmic-comp = cargoApp {
    pname = "cosmic-comp"; version = "1.11.0"; src = cosmic-comp-src; vendor = cosmic-comp-vendor;
    libs = with graphics; [ mesa libdrm wayland libffi expat seatd libxkbcommon pixman libdisplay-info ];
    stubs = true; bins = "cosmic-comp"; realInput = realLibinput;
    required = "rustix rustix-0.38.44 wayland-backend reis winit smithay";
    prep = "python3 $fixups/cosmic-comp-src-fixup.py $PWD";
    # the justfile's install (NixOS runs it): the default key bindings and the tiling exceptions. Without the bindings file
    # cosmic-settings-config's shortcuts() falls back to an empty map, so no default shortcut (Alt+Tab, Super) was bound.
    install = ''
      install -Dm0644 data/keybindings.ron "$out/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1/defaults"
      install -Dm0644 data/tiling-exceptions.ron "$out/share/cosmic/com.system76.CosmicSettings.WindowRules/v1/tiling_exception_defaults"
      grep -q 'key: "Tab"): System(WindowSwitcher)' "$out/share/cosmic/com.system76.CosmicSettings.Shortcuts/v1/defaults"
    '';
  };

  # The reference COSMIC client (solnix-pkgs cosmic-term.nix), built here instead of on the
  # nixpkgs fork. Same features: wayland + dbus-config, no wgpu (it panics with no backend).
  cosmic-term-src = import <nix/fetchurl.nix> {
    url = "https://codeload.github.com/pop-os/cosmic-term/tar.gz/refs/tags/epoch-1.11.0";
    sha256 = "455cdc42e8f4a5a00a033a38f65341bf1b1af621cc7d01a78da0ee2f9177a09c"; };
  cosmic-term-vendor = vendorOf { pname = "cosmic-term-1.11.0"; src = cosmic-term-src;
    narHash = "sha256-5G1J76m13BBzgcwNLQKNslutHXHm+9ai9KSfV0EPLk8="; };
  cosmic-term = cargoApp {
    pname = "cosmic-term"; version = "1.11.0"; src = cosmic-term-src; vendor = cosmic-term-vendor;
    libs = with graphics; [ libxkbcommon wayland libffi ];
    features = "wayland,dbus-config"; bins = "cosmic-term";
    required = "rustix wayland-backend winit softbuffer";
    # Draw Braille Patterns (U+2800-28FF) in the terminal ourselves, like wezterm, rather than from a font: the
    # prep patches the vendored iced_tiny_skia text renderer (the backend this build runs with, ICED_BACKEND=
    # tiny-skia) to rasterize a cell-filled 2x4 dot grid for the braille
    # range, so btm/htop graphs stay crisp whatever the terminal font (see modules/config/desktop-cosmic-config.nix).
    # The script is its own store-path input (env.brailleFixup), not part of the shared $fixups, so only this
    # package's drvPath moves, not every COSMIC app's.
    prep = "python3 $brailleFixup $PWD";
    env.brailleFixup = builtins.path { name = "cosmic-term-braille-fixup.py"; path = ./cosmic-term-braille-fixup.py; };
    wrap = "ICED_BACKEND=tiny-skia UMEM_OPTIONS=backend=mmap"; NO_SOFTBUFFER_KMS = "1";
  };
}
