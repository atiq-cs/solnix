# graphics/zed/zed.nix -- Zed (zed-editor 1.25.3, the Rust GUI editor) as a solnix
# derivation: rust199 + the from-source gcc + the Wayland/Mesa/Vulkan graphics libraries and
# the gtk font libraries.  Same offline-cargo + closure-gate shape as graphics/wezterm/wezterm.nix,
# kept in its own subdir so a Zed edit does not move the COSMIC (or WezTerm) outputs.
#
# Zed's GUI is gpui, which in 1.25.3 renders through gpui_wgpu = wgpu 30 over Vulkan (wgpu-hal/ash
# dlopens libvulkan.so.1) and GLES on Mesa -- the same wgpu/Vulkan stack cosmic-term-wgpu proved on
# illumos, NOT the blade abstraction earlier Zed releases used.  Its gpui_linux Wayland backend
# drives the C libwayland-client (wayland-backend client_system + dlopen), so the pure-Rust
# server-backend epoll/kqueue gap maki fixed does not arise here.  Built Wayland-only: the x11
# cargo feature is declined (zed-src-fixup.py), so no X11 C libraries are linked.
#
# The illumos port (see the sibling scripts) widens Zed's own linux/freebsd cfg gates to include
# illumos, reuses the proven wayland-client 0.31.11 + calloop-wayland-source illumos patches on the
# vendored crates, turns on wgpu 30's Vulkan/GLES backends for illumos, and cuts the WebRTC collab
# transport (illumos joins freebsd's no-webrtc path).  Features cut: real-time call audio/video
# (libwebrtc/livekit) and device audio (cpal falls back to its NullHost; illumos has no ALSA).
{ rust, gcc, gate, libc, world, gccLib, cacert, graphics, gtk, openssl, vulkan-loader, mesa
, tools, python3, bash, ftPriv }:
let
  rtLibs = [ libc world gcc.lib ];

  version = "1.25.3";

  # A tarball unpacked by Nix (builtin:unpack-channel, libarchive), as wezterm.nix's unpack:
  # a solnix host's tar execs the absent gzcat.  The tree lands under <out>/tree.
  unpack = srcTar: derivation {
    name = "${srcTar.name}-unpacked"; system = "builtin"; builder = "builtin:unpack-channel";
    src = srcTar; channelName = "tree";
  };

  zed-src = import <nix/fetchurl.nix> {
    name = "zed-${version}.tar.gz";
    url = "https://codeload.github.com/zed-industries/zed/tar.gz/refs/tags/v${version}";
    sha256 = "59139825acbb7b22b60ba075bf15915051e330b5c55efc13a66e6dfa8f429dcf";
  };

  # cargo vendor (the network step) as a fixed-output derivation, pinned by its NAR hash.
  # --locked pulls the git deps (wgpu/cpal/rodio/naga/reqwest/livekit) into the vendor dir
  # alongside the crates.io crates.  outputHash is the NAR hash captured from the on-illumos
  # vendor (cli/rust-dd1.nix convention): the all-A placeholder was replaced once the FOD
  # build reported the real hash on daisy.
  vendor = derivation {
    name = "zed-${version}-vendor"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack zed-src; inherit rust;
    SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
    PATH = "${rust}/bin:${tools}/bin:${world}/bin:${world}/usr/bin";
    outputHashMode = "recursive"; outputHashAlgo = "sha256";
    outputHash = "sha256-FZZjV7dLfbL6Pc/vscnFGiG/zjLYtQQSmwqT9CNpNqI=";
    args = [ "-c" ''
      set -eu; export HOME=$PWD CARGO_HOME=$PWD/ch
      cp -RP "$src/tree" s; find s ! -type l -exec chmod u+w {} +; cd s
      cargo vendor --locked "$out" > config.toml
      cp Cargo.lock "$out/.Cargo.lock"
      sed "s|$out|vendor|" config.toml > "$out/.cargo-config.toml"
      grep -q 'directory = "vendor"' "$out/.cargo-config.toml" || { echo "FATAL: vendor config" >&2; exit 1; }
    '' ];
  };

  # The zed/ subdir, as the builder's $fixups input: the build script, the three fixups, the two
  # vendored-crate patches, and the checksum re-stamp helper.  Scoped so a Zed edit moves only Zed.
  fixups = builtins.path { name = "zed-fixups"; path = ./.; };

  a = {
    name = "zed-${version}"; pname = "zed"; inherit version;
    system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = unpack zed-src; inherit vendor rust gate tools python3 world fixups;
    runtimeBash = "${bash}/bin/bash";
    gcc = gcc; gccLibDir = "${gccLib}/lib";
    # The Wayland + Mesa + Vulkan stack wgpu links/dlopens, the real libxkbcommon, the vulkan
    # loader (libvulkan.so.1, dlopened by wgpu-hal/ash), and the gtk font libraries
    # yeslogic-fontconfig-sys probes (freetype is built from the freetype-sys bundled C).
    libDirs = builtins.concatStringsSep " " (map (d: "${d}")
      ((with graphics; [ mesa libdrm wayland wayland-protocols libxkbcommon libffi expat pixman ])
        ++ (with gtk; [ fontconfig freetype harfbuzz ])
        ++ ftPriv
        ++ [ vulkan-loader openssl ] ++ rtLibs));
    # Prepended to LD_LIBRARY_PATH by the zed wrapper so the bare-soname dlopen of
    # libvulkan.so.1 (wgpu-hal/ash) and Mesa's libEGL resolve at window-creation time, and the
    # Mesa Vulkan ICDs (anv/NVK/lvp) are found.  Both dirs are already libDirs inputs, so the
    # closure carries them; this makes the runtime dlopen deterministic.
    mesaLib = "${mesa}/lib/amd64";
    vulkanLoaderLib = "${vulkan-loader}/lib/amd64";
    vkIcd = "${mesa}/share/vulkan/icd.d/intel_icd.x86_64.json:${mesa}/share/vulkan/icd.d/nouveau_icd.x86_64.json:${mesa}/share/vulkan/icd.d/lvp_icd.x86_64.json";
    tsErrnoGate = ../../ts-errno-gate.sh;
    zeroChecksum = ../../zero-checksum.sh;
    splitDebug = ../../split-debug-od.sh;
    # the shared illumos port of wayland-backend's pure-Rust SERVER backend (poll(2) readiness +
    # post-recvmsg CLOEXEC); reused verbatim from cli/rust-fixups so there is one source of truth.
    waylandBackendFixup = ../../cli/rust-fixups/wayland-backend-illumos.py;
    args = [ ./zed-build.sh ];
    outputs = [ "out" "debug" ];
    TZ = "UTC";
  };
in
derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); })
