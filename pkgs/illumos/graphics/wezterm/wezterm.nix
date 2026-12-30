# graphics/wezterm/wezterm.nix -- WezTerm (the GPU-accelerated terminal) as a solnix
# derivation: rust199 + the from-source gcc + the Wayland/Mesa graphics libraries and the
# gtk font libraries.  Same offline-cargo + closure-gate shape as graphics/cosmic.nix, kept
# in its own subdir so a WezTerm edit does not move the COSMIC outputs (cosmic.nix's fixups
# input is ./. , so every byte of graphics/ is an input to every COSMIC derivation).
#
# WezTerm renders with glium = OpenGL ES over EGL on Mesa (no wgpu needed).  It builds
# freetype/harfbuzz/zlib/libpng from bundled C submodules (fetched here as FODs and placed by
# the builder, since the build.rs git fetch cannot run in the sandbox).  Its `window` crate
# compiles an X11 backend unconditionally even in a Wayland-only build; on X11-free solnix the
# X11 C libraries are link-only stubs and the runtime X11 fallback is patched out, so X11 is
# never entered.  See FEASIBILITY.md / the sibling scripts for the full reasoning.
{ rust, gcc, gate, libc, world, gccLib, cacert, graphics, gtk, openssl, tools, python3, bash }:
let
  rtLibs = [ libc world gcc.lib ];

  # The WezTerm release tag.  Pin a tagged release, not a continuous build.
  version = "20240203-110809-5046fc22";

  # A tarball unpacked by Nix (builtin:unpack-channel, libarchive), as cosmic.nix's unpack:
  # a solnix host's tar execs the absent gzcat.  The tree lands under <out>/tree.
  unpack = srcTar: derivation {
    name = "${srcTar.name}-unpacked"; system = "builtin"; builder = "builtin:unpack-channel";
    src = srcTar; channelName = "tree";
  };

  wezterm-src = import <nix/fetchurl.nix> {
    name = "wezterm-${version}.tar.gz";
    url = "https://codeload.github.com/wezterm/wezterm/tar.gz/refs/tags/${version}";
    sha256 = "3a02a68016ef48cdb2127308be20acafe94a568411e95b0e64dc590cf877b401";
  };

  # The font-stack git submodules WezTerm's deps/*/build.rs builds from (pinned at the release
  # tag's gitlinks).  Each is a codeload tarball FOD, unpacked and placed by the builder.
  sub = name: rev: sha256: unpack (import <nix/fetchurl.nix> {
    name = "${builtins.replaceStrings [ "/" ] [ "-" ] name}-${builtins.substring 0 12 rev}.tar.gz";
    url = "https://codeload.github.com/${name}/tar.gz/${rev}"; inherit sha256;
  });
  freetype2Src = sub "wez/freetype2" "e4586d960f339cf75e2e0b34aee30a0ed8353c0d"
    "sha256-LKcK29Fb4jVpdiMZ98rDzZJyD2BCQXkWVAvRIPGBAvU=";
  zlibSrc = sub "madler/zlib" "cacf7f1d4e3d44d871b605da3b647f07d718623f"
    "sha256-bU1mQMoxIWIJle4lWUUWGCEhh1K1UaGhgPQhX30STUU=";
  libpngSrc = sub "glennrp/libpng" "8439534daa1d3a5705ba92e653eda9251246dd61"
    "sha256-xzr0ODhbclI4RD7ZwjBls+1hTgSyTNS5Vg8aWHzn8g8=";
  harfbuzzSrc = sub "harfbuzz/harfbuzz" "894a1f72ee93a1fd8dc1d9218cb3fd8f048be29a"
    "sha256-F+2oqYYdNHpulc0rMRIwHOkNzGSbDpZiPMicbKQYDmY=";

  # cargo vendor (the network step) as a fixed-output derivation, pinned by its NAR hash.
  # --locked pulls the xcb-imdkit git dep into the vendor dir alongside the crates.io crates.
  vendor = derivation {
    name = "wezterm-${version}-vendor"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack wezterm-src; inherit rust;
    SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    PATH = "${rust}/bin:${tools}/bin:${world}/bin:${world}/usr/bin";
    outputHashMode = "recursive"; outputHashAlgo = "sha256";
    outputHash = "sha256-2UPHbJFYAHdJtn+PVDPnMgLJ8GqTTFirlxKXWXxuOCY=";   # wezterm's cargo-vendor FOD (captured + --check-verified on banjo x86)
    args = [ "-c" ''
      set -eu; export HOME=$PWD CARGO_HOME=$PWD/ch
      cp -RP "$src/tree" s; find s ! -type l -exec chmod u+w {} +; cd s
      cargo vendor --locked "$out" > config.toml
      cp Cargo.lock "$out/.Cargo.lock"
      sed "s|$out|vendor|" config.toml > "$out/.cargo-config.toml"
      grep -q 'directory = "vendor"' "$out/.cargo-config.toml" || { echo "FATAL: vendor config" >&2; exit 1; }
    '' ];
  };

  # The wezterm/ subdir, as the builder's $fixups input: only the files the builder reads
  # (the build script, the src fixup, the X11 stub generator, the checksum re-stamp, and the
  # xcb-imdkit stub crate).  Scoped so a WezTerm edit moves only WezTerm.
  fixups = builtins.path { name = "wezterm-fixups"; path = ./.; };

  a = {
    name = "wezterm-${version}"; pname = "wezterm"; inherit version;
    system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack wezterm-src; inherit vendor rust gate tools python3 world fixups;
    inherit freetype2Src zlibSrc libpngSrc harfbuzzSrc;
    runtimeBash = "${bash}/bin/bash";
    gcc = gcc; gccLibDir = "${gccLib}/lib";
    # The Wayland + Mesa stack glium/EGL and the window crate link, the real libxkbcommon, and
    # the gtk font libraries fontconfig links (freetype/harfbuzz are built from bundled C, but
    # fontconfig is a real system lib WezTerm probes via pkg-config).
    libDirs = builtins.concatStringsSep " " (map (d: "${d}")
      ((with graphics; [ mesa libdrm wayland wayland-protocols libxkbcommon libffi expat pixman ])
        ++ (with gtk; [ fontconfig freetype harfbuzz ])
        ++ [ openssl ] ++ rtLibs));
    # Mesa's lib/amd64, prepended to LD_LIBRARY_PATH by the wezterm-gui wrapper so the bare-soname
    # dlopen("libEGL.so.1") in window/src/egl.rs resolves Mesa's libEGL (and its libGLESv2/libgbm/
    # libgallium carrying the iris DRI driver).  mesa is already a libDirs input, so the closure
    # carries the GL stack; this just makes the runtime dlopen deterministic.
    mesaLib = "${graphics.mesa}/lib/amd64";
    tsErrnoGate = ../../ts-errno-gate.sh;
    zeroChecksum = ../../zero-checksum.sh;
    splitDebug = ../../split-debug-od.sh;
    args = [ ./wezterm-build.sh ];
    outputs = [ "out" "debug" ];
    TZ = "UTC";
  };
in
derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); })
