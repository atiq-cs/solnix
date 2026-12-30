# cli/c-dd1b.nix -- more C tools of the maintainer's nix-config (lane dd1, 2026-11-19), as ./c-dd1.nix: each attr's drv pname and
# version are the x86 queue job's; store-only builds with an in-build check; sources, patches and flags nixpkgs f4a03c0's, pinned
# by sha256. A new file, so no served drv moves; x86 only.
{ base, mkSrcPkg, world, chk, hostTools, cmake, gnupatch, yyjson, python3, ... }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
in {
  # fastfetch (MIT): the system information tool, on its own SunOS backend, as nixpkgs' fastfetch-unwrapped (system yyjson).
  # Departs from nixpkgs: no optional GPU/desktop/image libraries (vulkan, wayland, x11, dbus, ...) and no embedded pci.ids or
  # amdgpu.ids (hwdata is not served and solnix's libdrm ships no amdgpu.ids): the GPU module names devices by id. Check: --version
  # and the OS/Kernel/CPU/Memory modules.
  fastfetch = mkSrcPkg {
    pname = "fastfetch"; version = "2.70.0";
    src = gh "fastfetch-cli/fastfetch" "refs/tags/2.70.0" "8aa01bd3faff2be1d94f231d76489ce6d9f781f51f6e93eafe82359d6d8669af";
    deps = [ world yyjson ]; nativeTools = [ cmake python3 base.pkgconf ] ++ hostTools;
    build = ''
      off=""; for f in VULKAN WAYLAND XCB_RANDR XRANDR DRM VADRM VAX11 VDPAU GIO DCONF EET DBUS SQLITE3 RPM EGL GLX OPENCL FREETYPE ELF \
        IMAGE_LOGO IMAGEMAGICK7 IMAGEMAGICK6 CHAFA ZLIB LIBZFS; do off="$off -DENABLE_$f=OFF"; done
      cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_SYSCONFDIR="$out/etc" \
        -DENABLE_SYSTEM_YYJSON=ON -DENABLE_DIRECTX_HEADERS=OFF -DENABLE_EMBEDDED_PCIIDS=OFF -DENABLE_EMBEDDED_AMDGPUIDS=OFF \
        -DBUILD_FLASHFETCH=OFF -DBUILD_TESTS=OFF -DENABLE_LTO=OFF $off -DCMAKE_C_COMPILER="$CC" >&2
      cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2
      cmake --install _b >&2
      ${chk ''"$out/bin/fastfetch" --version'' "^fastfetch 2\\.70\\.0"}
      ${chk ''HOME="$W" "$out/bin/fastfetch" --pipe --logo none -s OS:Kernel:CPU:Memory'' "^Kernel: SunOS 5\\.11"}
    '';
  };
  # btop (Apache-2.0): the resource monitor, from its v1.4.8 tag (nixpkgs': cmake, fortify on), with illumos support from
  # upstream PR https://github.com/aristocratos/btop/pull/1845 (head 85e70cda8781771bf9376425a7a2936a741b8f17; open on 2026-11-19):
  # ../patches/btop/btop-1845-sunos.patch, its CMake hunks only (README.md there). btop 1.4.8 has no illumos collector, so this is
  # the PR's src/sunos one (kstat, procfs). No GPU (BTOP_GPU off: its collectors are Linux, macOS, and BSD only) and no tests (gtest
  # by FetchContent), and LTO off (nixpkgs has it on: CMake's IPO probe fails with solnix's gcc and the illumos link-editor).
  # Check: --version, and the default config btop writes for the SunOS build.
  btop = mkSrcPkg {
    pname = "btop"; version = "1.4.8";
    src = gh "aristocratos/btop" "refs/tags/v1.4.8" "67e07c21b770a6d884c5e50ba1d2cfc90732ea57459367d8732ec7ecbeb3be5f";
    deps = [ world ]; nativeTools = [ cmake gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${../patches/btop/btop-1845-sunos.patch} >&2
      cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_BUILD_TYPE=Release -DBTOP_LTO=OFF -DBTOP_STATIC=OFF -DBTOP_FORTIFY=ON \
        -DBTOP_GPU=OFF -DBUILD_TESTING=OFF -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_C_COMPILER="$CC" >&2
      cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2
      cmake --install _b >&2
      ${chk ''"$out/bin/btop" --version'' "btop version: .*1\\.4\\.8"}
      ${chk ''HOME="$W" "$out/bin/btop" --default-config | grep -c "^[a-z_]* = "'' "^[0-9][0-9]$"}
    '';
  };
}
