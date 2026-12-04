# mesa/default.nix -- pkgs.solnix.mesa: Mesa 26.3.1 for x86_64-illumos, one derivation with every driver an illumos x86
# host can use, as nixpkgs builds one mesa (pkgs/development/libraries/mesa/default.nix):
#   - gallium iris (Intel Gen8+: the X1's Iris Xe and UHD 630), llvmpipe and softpipe (CPU GL), zink (GL over Vulkan);
#   - vulkan intel (anv), nouveau (NVK, for NVIDIA under the nouveau kernel driver, src/drm-port/nouveau) and swrast
#     (lavapipe, a CPU Vulkan device);
#   - EGL + GBM on the wayland platform, and every video codec (nixpkgs' video-codecs=all), so anv carries Vulkan Video
#     decode.  anv still only offers it with ANV_DEBUG=video-decode in 26.3.1.
# Not built: crocus and hasvk (Intel Gen7 and older), gallium nouveau (NVIDIA GL goes through zink on NVK), radeonsi
# and RADV (no amdgpu port), and gallium-va: Mesa's VA-API frontend needs radeonsi, r600, nouveau, virgl or d3d12, so no
# VA driver exists for iris.  Intel's VA-API driver is intel-media-driver, outside Mesa.
#
# What 26.x needs, as nixpkgs' mesa takes it:
#   - Rust (NAK, NVK's shader compiler, and nil): rust199, bindgen-cli >= 0.71.1 (0.72.1 here), cbindgen;
#   - mesa-clc, the OpenCL C compiler that builds the internal kernels of anv, iris and NVK (meson.build
#     with_driver_using_cl): LLVM + clang 23.1.4 (llvmPackages_23, served) and SPIRV-LLVM-Translator.  libclc is NOT
#     needed: only rusticl and microsoft-clc read it (meson.build dep_clc);
#   - glslang, for anv's GLSL shaders (BVH and float64);
#   - the crates.io sources of mesa's Rust subprojects, given to meson as a package cache (MESON_PACKAGE_CACHE_DIR), as
#     nixpkgs' mesa-rust-package-cache does; each one's sha256 is the one in its subprojects/*-rs.wrap;
#   - python mako, packaging and PyYAML (u_format_parse.py).
# llvmpipe and lavapipe JIT with LLVM, so libgallium and libvulkan_lvp need libLLVM at run time, as nixpkgs' mesa does
# (its libllvm output); mesa-clc and clang stay build-time only (checked below).
# libdrm stays the core-only graphics/libs.nix one: iris, anv, NVK and the winsys use only core libdrm (drmSyncobj*,
# drmGetDevices2, drmCommand*), so no libdrm_intel or libdrm_nouveau and no libdrm move.
#
# The illumos edits are mesa-26.3.1-illumos.patch (the 24.0.9 set re-anchored on 26.3.1 plus what 26.x and NVK/zink add;
# each hunk says why), mesa-26.3.1-illumos-devnum.patch (dev_t decoding with the SVR4 major() and minor(), tested at
# configure time), mesa-26.3.1-egl-zink-swrast.patch (EGL keeps zink when it falls back to the software platform, the
# wl_shm path docs/gpu-offload-g2.md needs for GL), mesa-26.3.1-nvk-vram-only.patch (NVK_VRAM_ONLY=1 places big
# device-local buffers in VRAM only, 2 MiB aligned, so nouveau >= 1.4.1 maps them with 2 MiB pages; off by default:
# nouveau can still evict them to GART, where their VM_BIND ranges are unmapped, not remapped),
# mesa-26.3.1-wsi-blit-damage.patch (the WSI copies only the VK_KHR_incremental_present damage, unioned over the
# presents an image missed, to its PRIME or wl_shm buffer: 13.06 to 1.31 ms per 4K present at 10% damage on an A10G,
# werk /scratch/solnix-fanout1/damage1/RESULT.md; on for NVK, vk_wsi_blit_damage_only=false turns it off), and
# mesa-26.3.1-wsi-blit-two-step.patch (a blit into host memory detiles into a linear VRAM image first, then copies
# that linear image to the host: 13.06 to 7.00 ms for a whole 4K frame on an A10G, because the single tiled-to-host
# copy runs at half the link rate; on for NVK, vk_wsi_blit_two_step=false turns it off).  Two build
# settings differ from nixpkgs because our LLVM does: the store LLVM has no RTTI (-Dcpp_rtti=false), and clang lives
# in its own store path (llvmPackages split), so mesa-clc is pointed at clang's lib/ and bundles the OpenCL C headers.
# Its own directory, not graphics/: COSMIC's recipes take graphics/ whole as a source path (fixups), so a new file there
# would rebuild every COSMIC package (measured with lane-push-check).
{ mkSrcPkg, tools, pkgconf, zlib, expat, libffi, wayland, wayland-protocols, libdrm, hostTools, gnupatch, python3,
  bison, flex, gnum4, cmake, ninja, llvmPackages, rust, cargoPkg, cbindgen, spirv-tools, spirv-headers, vulkan-headers,
  vulkan-loader, glslang, gate, meson, world }:
let
  inherit (llvmPackages) llvm clang;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };

  # SPIRV-LLVM-Translator (Apache-2.0 with LLVM exception): LLVMSPIRVLib, mesa-clc's LLVM IR -> SPIR-V step, as nixpkgs
  # (shared, external build on the store LLVM).  LLVM's libs are in its lib/, not lib/amd64 (the dir mk-src-pkg's RUNPATH
  # takes from deps), and the translator installs to lib/ as well (it ignores CMAKE_INSTALL_LIBDIR), so both get -R here.  23.1.3 is the release for LLVM 23; it needs the SPIR-V headers at the
  # commit it pins (spirv-headers-tag.conf), which are newer than the store spirv-headers 1.4.363.0 (that one lacks
  # OpSubgroupBitcastShuffleINTEL: measured), so their source tree is passed in as nixpkgs' srcOnly spirv-headers.
  spirvHeadersSlt = fetch "https://codeload.github.com/KhronosGroup/SPIRV-Headers/tar.gz/cb42dec3830d3ac67fa449ecdc0c0f73d5e74498"
    "117010e525fe36b1ce006e0e58a6e0a3b415aabc9179d912b92737f41f3f994f";
  spirv-llvm-translator = mkSrcPkg {
    pname = "spirv-llvm-translator"; version = "23.1.3";
    src = gh "KhronosGroup/SPIRV-LLVM-Translator" "refs/tags/v23.1.3" "9ed57de3f31c575c836bef8f05ce5dfa98a8d80e64d948a02aac83c2e124f842";
    deps = [ llvm ]; nativeTools = [ cmake ninja python3 ] ++ hostTools;
    build = ''
      # the headers go under $W (the fixed build dir, mapped to /build), not $TMPDIR: their path lands in the DWARF
      mkdir "$W/sph" && tar -C "$W/sph" -xzf ${spirvHeadersSlt}
      SPH=$(ls -d "$W"/sph/SPIRV-Headers-*)
      cmake -S . -B _b -G Ninja -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" -DLLVM_DIR=${llvm}/lib/cmake/llvm -DBUILD_SHARED_LIBS=YES \
        -DLLVM_SPIRV_BUILD_EXTERNAL=YES -DLLVM_INCLUDE_TESTS=OFF -DLLVM_EXTERNAL_SPIRV_HEADERS_SOURCE_DIR="$SPH" \
        -DBASE_LLVM_VERSION=23.1.0 -DCMAKE_BUILD_WITH_INSTALL_RPATH=ON "-DCMAKE_INSTALL_RPATH=$out/lib;${llvm}/lib" >&2
      ninja -C _b -j''${NIX_BUILD_CORES:-8} >&2 && ninja -C _b install >&2
      ls "$out"/lib*/libLLVMSPIRVLib.so* > /dev/null || { echo "FATAL: no libLLVMSPIRVLib" >&2; exit 1; }
      ls "$out"/lib*/pkgconfig/LLVMSPIRVLib.pc > /dev/null || { echo "FATAL: no LLVMSPIRVLib.pc" >&2; exit 1; }
      # translate a real LLVM module to SPIR-V and back
      printf 'target triple = "spir64-unknown-unknown"\ndefine spir_kernel void @k(ptr addrspace(1) %%p) {\n  store i32 7, ptr addrspace(1) %%p\n  ret void\n}\n' > "$TMPDIR/k.ll"
      ${llvm}/bin/llvm-as "$TMPDIR/k.ll" -o "$TMPDIR/k.bc"
      "$out/bin/llvm-spirv" "$TMPDIR/k.bc" -o "$TMPDIR/k.spv"
      "$out/bin/llvm-spirv" -r "$TMPDIR/k.spv" -o "$TMPDIR/r.bc"
      ${llvm}/bin/llvm-dis "$TMPDIR/r.bc" -o - | grep -q 'spir_kernel void @k' || { echo "FATAL: llvm-spirv round trip" >&2; exit 1; }
    '';
  };

  # bindgen-cli (BSD-3-Clause): mesa's rust.bindgen() for NAK/nil/NVK, on libclang 23 (nixpkgs rust-bindgen).
  # As nixpkgs' rust-bindgen-unwrapped: no "runtime" feature, so libclang is linked rather than dlopen()ed
  # from clang-sys's built-in search list, whose illumos entries are /opt/ooce/{llvm,clang}-*/lib (publish-gate
  # B13).  The vfix points that list at the store clang too, so the build script cannot find a host libclang.
  bindgen-cli = cargoPkg {
    pname = "bindgen-cli"; version = "0.72.1";
    src = { url = "https://codeload.github.com/rust-lang/rust-bindgen/tar.gz/refs/tags/v0.72.1";
            sha256 = "4ffb17061b2d71f19c5062d2e17e64107248f484f9775c0b7d30a16a8238dfd1"; };
    vendorHash = "sha256-Y6V+GUrJbceFNG7LJJVyDVX/sVVAHAmVdpG3hapB5P8=";   # nvk5-b1 rust199 cargo vendor --locked
    pkg = "bindgen-cli"; bins = "bindgen"; libs = [ clang llvm ];
    noDefault = true; features = "logging";
    # libclang sits in clang's lib/, which cargo-build.sh's RUNPATH (each lib's lib/amd64) does not cover.
    env = ''export LIBCLANG_PATH=${clang}/lib RUSTFLAGS="$RUSTFLAGS -C link-arg=-Wl,-R,${clang}/lib"'';
    prep = ''
      vfix clang-sys build/common.rs "'\"/opt/ooce/llvm-*/lib\",'" "'\"${clang}/lib\",'"
      vfix clang-sys build/common.rs "'\"/opt/ooce/clang-*/lib\",'" "'''"
    '';
    check = ''"$out/bin/bindgen" --version | grep -qx 'bindgen 0.72.1' || { echo "FATAL: bindgen --version" >&2; exit 1; }'';
  };

  # PyYAML (MIT), the pure-Python package only (lib/yaml): mesa's format tables parse YAML with it, and fall back from
  # the C loader to SafeLoader when the extension is absent (u_format_parse.py).
  pyyaml = mkSrcPkg {
    pname = "pyyaml"; version = "6.0.3";
    src = { url = "https://files.pythonhosted.org/packages/05/8e/961c0007c59b8dd7729d542c61a4d537767a59645b82a0b521206e1e25c2/pyyaml-6.0.3.tar.gz";
            sha256 = "d76623373421df22fb4cf8817020cbb7ef15c725b9d5e45f17e189bfc384190f"; };
    nativeTools = [ python3 ] ++ hostTools;
    build = ''
      mkdir -p "$out/lib/python" && cp -r lib/yaml "$out/lib/python/"
      PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$out/lib/python" python3 -c 'import yaml; assert yaml.safe_load("a: [1, 2]") == {"a": [1, 2]}' \
        || { echo "FATAL: yaml does not import" >&2; exit 1; }
    '';
  };

  # mesa's Rust subprojects: [ file url sha256 ] from subprojects/<name>-rs.wrap.
  crates = [
    [ "bitflags-2.9.1.tar.gz" "https://static.crates.io/crates/bitflags/2.9.1/download" "1b8e56985ec62d17e9c1001dc89c88ecd7dc08e47eba5ec7c29c7b5eeecde967" ]
    [ "cfg-if-1.0.0.tar.gz" "https://static.crates.io/crates/cfg-if/1.0.0/download" "baf1de4339761588bc0619e3cbc0120ee582ebb74b53b4efbf79117bd2da40fd" ]
    [ "equivalent-1.0.1.tar.gz" "https://static.crates.io/crates/equivalent/1.0.1/download" "5443807d6dff69373d433ab9ef5378ad8df50ca6298caf15de6e52e24aaf54d5" ]
    [ "errno-0.3.12.tar.gz" "https://static.crates.io/crates/errno/0.3.12/download" "cea14ef9355e3beab063703aa9dab15afd25f0667c341310c1e5274bb1d0da18" ]
    [ "hashbrown-0.14.1.tar.gz" "https://static.crates.io/crates/hashbrown/0.14.1/download" "7dfda62a12f55daeae5015f81b0baea145391cb4520f86c248fc615d72640d12" ]
    [ "indexmap-2.2.6.tar.gz" "https://static.crates.io/crates/indexmap/2.2.6/download" "168fb715dda47215e360912c096649d23d58bf392ac62f73919e831745e40f26" ]
    [ "libc-0.2.185.tar.gz" "https://static.crates.io/crates/libc/0.2.185/download" "52ff2c0fe9bc6cb6b14a0592c2ff4fa9ceb83eea9db979b0487cd054946a2b8f" ]
    [ "log-0.4.27.tar.gz" "https://static.crates.io/crates/log/0.4.27/download" "13dc2df351e3202783a1fe0d44375f7295ffb4049267b0f3018346dc122a1d94" ]
    [ "mach2-0.7.0.tar.gz" "https://static.crates.io/crates/mach2/0.7.0/download" "b0d28e293f2b8c9d2b2d1c0193bd3c1cbdc0d2cf396888dc01162f7cf9d6c3f3" ]
    [ "once_cell-1.8.0.tar.gz" "https://static.crates.io/crates/once_cell/1.8.0/download" "692fcb63b64b1758029e0a96ee63e049ce8c5948587f2f7208df04625e5f6b56" ]
    [ "paste-1.0.14.tar.gz" "https://static.crates.io/crates/paste/1.0.14/download" "de3145af08024dea9fa9914f381a17b8fc6034dfb00f3a84013f7ff43f29ed4c" ]
    [ "pest-2.8.0.tar.gz" "https://static.crates.io/crates/pest/2.8.0/download" "198db74531d58c70a361c42201efde7e2591e976d518caf7662a47dc5720e7b6" ]
    [ "pest_derive-2.8.0.tar.gz" "https://static.crates.io/crates/pest_derive/2.8.0/download" "d725d9cfd79e87dccc9341a2ef39d1b6f6353d68c4b33c177febbe1a402c97c5" ]
    [ "pest_generator-2.8.0.tar.gz" "https://static.crates.io/crates/pest_generator/2.8.0/download" "db7d01726be8ab66ab32f9df467ae8b1148906685bbe75c82d1e65d7f5b3f841" ]
    [ "pest_meta-2.8.0.tar.gz" "https://static.crates.io/crates/pest_meta/2.8.0/download" "7f9f832470494906d1fca5329f8ab5791cc60beb230c74815dff541cbd2b5ca0" ]
    [ "proc-macro2-1.0.86.tar.gz" "https://static.crates.io/crates/proc-macro2/1.0.86/download" "5e719e8df665df0d1c8fbfd238015744736151d4445ec0836b8e628aae103b77" ]
    [ "quote-1.0.35.tar.gz" "https://static.crates.io/crates/quote/1.0.35/download" "291ec9ab5efd934aaf503a6466c5d5251535d108ee747472c3977cc5acc868ef" ]
    [ "remain-0.2.12.tar.gz" "https://static.crates.io/crates/remain/0.2.12/download" "1ad5e011230cad274d0532460c5ab69828ea47ae75681b42a841663efffaf794" ]
    [ "roxmltree-0.20.0.tar.gz" "https://static.crates.io/crates/roxmltree/0.20.0/download" "6c20b6793b5c2fa6553b250154b78d6d0db37e72700ae35fad9387a46f487c97" ]
    [ "rustc-hash-2.1.1.tar.gz" "https://static.crates.io/crates/rustc-hash/2.1.1/download" "357703d41365b4b27c590e3ed91eabb1b663f07c4c084095e60cbed4362dff0d" ]
    [ "rustix-1.1.4.tar.gz" "https://static.crates.io/crates/rustix/1.1.4/download" "b6fe4565b9518b83ef4f91bb47ce29620ca828bd32cb7e408f0062e9930ba190" ]
    [ "syn-2.0.87.tar.gz" "https://static.crates.io/crates/syn/2.0.87/download" "25aa4ce346d03a6dcd68dd8b4010bcb74e54e62c90c573f394c46eae99aba32d" ]
    [ "thiserror-2.0.11.tar.gz" "https://static.crates.io/crates/thiserror/2.0.11/download" "d452f284b73e6d76dd36758a0c8684b1d5be31f92b89d07fd5822175732206fc" ]
    [ "thiserror-impl-2.0.11.tar.gz" "https://static.crates.io/crates/thiserror-impl/2.0.11/download" "26afc1baea8a989337eeb52b6e72a039780ce45c3edfcc9c5b9d112feeb173c2" ]
    [ "ucd-trie-0.1.6.tar.gz" "https://static.crates.io/crates/ucd-trie/0.1.6/download" "ed646292ffc8188ef8ea4d1e0e0150fb15a5c2e12ad9b8fc191ae7a8a7f3c4b9" ]
    [ "unicode-ident-1.0.12.tar.gz" "https://static.crates.io/crates/unicode-ident/1.0.12/download" "3354b9ac3fae1ff6755cb6db53683adb661634f67557942dea4facebec0fee4b" ]
    [ "windows-link-0.2.0.tar.gz" "https://static.crates.io/crates/windows-link/0.2.0/download" "45e46c0661abb7180e7b9c281db115305d49ca1709ab8242adf09666d2173c65" ]
    [ "windows-sys-0.61.1.tar.gz" "https://static.crates.io/crates/windows-sys/0.61.1/download" "6f109e41dd4a3c848907eb83d5a42ea98b3769495597450cf6d153507b166f0f" ]
    [ "xml-1.2.1.tar.gz" "https://static.crates.io/crates/xml/1.2.1/download" "b8aa498d22c9bbaf482329839bc5620c46be275a19a812e9a22a2b07529a642a" ]
    [ "zerocopy-0.8.13.tar.gz" "https://static.crates.io/crates/zerocopy/0.8.13/download" "67914ab451f3bfd2e69e5e9d2ef3858484e7074d63f204fd166ec391b54de21d" ]
    [ "zerocopy-derive-0.8.13.tar.gz" "https://static.crates.io/crates/zerocopy-derive/0.8.13/download" "7988d73a4303ca289df03316bc490e934accf371af6bc745393cf3c2c5c4f25d" ]
  ];
  crateLinks = builtins.concatStringsSep "\n" (map (c: "ln -s ${fetch (builtins.elemAt c 1) (builtins.elemAt c 2)} \"$TMPDIR/pkgcache/${builtins.elemAt c 0}\"") crates);
  # mesa and tinymesa build one tree: the same source and inputs (mesa adds glslang) and the same configure step.
  mesaArgs = {
    src = { url = "https://archive.mesa3d.org/mesa-26.3.1.tar.xz";
            sha256 = "4e4e438eac7b840a9383988cbb7c08dad8041da544b9319fc26d319fa7348961"; };
    # world: rustc links the Rust parts (NAK, nil) against libumem, which is the userland's (as every cargoPkg's RUNPATH)
    deps = [ zlib expat wayland libdrm vulkan-loader world ];
    linkDeps = [ wayland-protocols libffi spirv-tools spirv-headers vulkan-headers llvm clang spirv-llvm-translator ];
    nativeTools = [ pkgconf python3 bison flex gnum4 gnupatch cmake ninja rust bindgen-cli cbindgen llvm wayland ] ++ hostTools;
  };
  # The devnum patch's major()/minor() fix, checked against the patched tree (./mesa-devnum-test.c): the test must pass
  # with the tree's src/util/illumos_devnum.h and fail without it (the negative control), and every file the patch
  # covers must include the header.
  devnumCheck = ''
    for f in src/nouveau/vulkan/nvk_physical_device.c src/vulkan/wsi/wsi_common_wayland.c \
             src/intel/vulkan/anv_physical_device.c src/gallium/drivers/zink/zink_screen.c \
             src/gallium/drivers/iris/iris_utrace.c src/intel/perf/intel_perf.c; do
      grep -q '^#include "util/illumos_devnum.h"$' "$f" || { echo "FATAL: $f lacks util/illumos_devnum.h" >&2; exit 1; }
    done
    $CC -D__EXTENSIONS__ -Isrc -o "$TMPDIR/devnum-test" ${./mesa-devnum-test.c} && "$TMPDIR/devnum-test" \
      || { echo "FATAL: mesa-devnum-test: a solnix DRM minor does not decode" >&2; exit 1; }
    $CC -D__EXTENSIONS__ -DDEVNUM_NEG -o "$TMPDIR/devnum-neg" ${./mesa-devnum-test.c} && "$TMPDIR/devnum-neg" \
      || { echo "FATAL: mesa-devnum-test's negative control passed: the test cannot see the bug" >&2; exit 1; }
  '';
  # The configure step, given the meson flags that differ: tinymesa keeps the NVK-only set it was built with.
  mesaConfigure = flags: ''
      patch -p1 < ${./mesa-26.3.1-illumos.patch}
      patch -p1 --fuzz=0 < ${./mesa-26.3.1-illumos-devnum.patch}
      ${devnumCheck}
      mkdir "$TMPDIR/pkgcache"
      ${crateLinks}
      export MESON_PACKAGE_CACHE_DIR="$TMPDIR/pkgcache"
      export PYTHONPATH=${tools.mako}/lib/python:${tools.markupsafe}/lib/python:${tools.packaging}/lib/python:${pyyaml}/lib/python
      # mesa-clc and bindgen: clang's headers and libclang-cpp live in the clang store path, not LLVM's libdir
      export LIBCLANG_PATH=${clang}/lib LIBRARY_PATH=${clang}/lib CPLUS_INCLUDE_PATH=${clang}/include
      export MESA_CLANG_RESOURCE_PREFIX=${clang}/lib
      export BINDGEN_EXTRA_CLANG_ARGS="-isystem ${clang}/lib/clang/23/include -isystem ${gate}/usr/include"
      # build-time tools (mesa_clc, vtn_bindgen2) run from the build tree before install
      export LD_LIBRARY_PATH=${clang}/lib:${llvm}/lib:${spirv-llvm-translator}/lib:${spirv-llvm-translator}/lib/amd64
      # meson 1.10 (mesa 26 needs >= 1.5; graphics/tools.nix's mesonBuild is 1.4.2) and ninja: samurai rejects the
      # depfiles rustc writes for meson's Rust targets ("bad depfile: multiple outputs", measured)
      export PATH="${meson}/bin:$PATH" PYTHONDONTWRITEBYTECODE=1
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        ${builtins.concatStringsSep " " flags}
  '';
  cArgs = "'-Dc_args=-D_POSIX_PTHREAD_SEMANTICS -D__EXTENSIONS__ -Wno-error=incompatible-pointer-types -Wno-error=pointer-sign'";
  cppArgs = "'-Dcpp_args=-D_POSIX_PTHREAD_SEMANTICS -D__EXTENSIONS__'";
  tinymesaFlags = [
        "-Dvulkan-drivers=nouveau -Dgallium-drivers=zink -Dplatforms=wayland -Degl=enabled -Dgbm=enabled"
        "-Dgles1=disabled -Dgles2=enabled -Dopengl=true -Dglx=disabled -Dglvnd=disabled"
        "-Dllvm=enabled -Dshared-llvm=enabled -Ddraw-use-llvm=false -Dcpp_rtti=false"
        "-Dmesa-clc=enabled -Dmesa-clc-bundle-headers=enabled -Dintel-rt=disabled"
        "-Dvideo-codecs= -Dzstd=disabled -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled"
        cArgs cppArgs
        "'-Dc_link_args=-lsocket -lnsl' '-Dcpp_link_args=-lsocket -lnsl' -Drust_args=-Clink-arg=-lsocket"
  ];
  # libLLVM is in llvm's lib/, which mk-src-pkg's RUNPATH (each dep's lib/amd64) does not cover.
  llvmRpath = "-Wl,-R,${llvm}/lib";
  mesaFlags = [
        "-Dvulkan-drivers=intel,nouveau,swrast -Dgallium-drivers=iris,llvmpipe,softpipe,zink"
        "-Dplatforms=wayland -Degl=enabled -Dgbm=enabled"
        "-Dgles1=disabled -Dgles2=enabled -Dopengl=true -Dglx=disabled -Dglvnd=disabled"
        "-Dllvm=enabled -Dshared-llvm=enabled -Dcpp_rtti=false"
        "-Dmesa-clc=enabled -Dmesa-clc-bundle-headers=enabled -Dintel-rt=disabled"
        "-Dvideo-codecs=all -Dzstd=disabled -Dvalgrind=disabled -Dlibunwind=disabled -Dlmsensors=disabled"
        cArgs cppArgs
        "'-Dc_link_args=-lsocket -lnsl ${llvmRpath}' '-Dcpp_link_args=-lsocket -lnsl ${llvmRpath}' -Drust_args=-Clink-arg=-lsocket"
  ];
in
{
  inherit spirv-llvm-translator bindgen-cli;
  mesa = mkSrcPkg ({
    pname = "mesa"; version = "26.3.1";
  } // mesaArgs // {
    nativeTools = mesaArgs.nativeTools ++ [ glslang ];
    build = ''
      patch -p1 < ${./mesa-26.3.1-egl-zink-swrast.patch}
      patch -p1 < ${./mesa-26.3.1-nvk-vram-only.patch}
      patch -p1 < ${./mesa-26.3.1-wsi-blit-damage.patch}
      patch -p1 < ${./mesa-26.3.1-wsi-blit-two-step.patch}
    '' + mesaConfigure mesaFlags + ''
      ninja -C _b -j''${NIX_BUILD_CORES:-16}
      ninja -C _b install
      # Every driver this recipe promises, checked so a build without one fails.
      L=$out/lib/amd64
      for f in lib/amd64/libgallium-26.3.1.so lib/amd64/libEGL.so.1 lib/amd64/libGLESv2.so.2 lib/amd64/libgbm.so.1 \
               lib/amd64/libvulkan_intel.so lib/amd64/libvulkan_nouveau.so lib/amd64/libvulkan_lvp.so; do
        [ -e "$out/$f" ] || { echo "FATAL: mesa did not install $f" >&2; exit 1; }
      done
      for icd in intel:libvulkan_intel nouveau:libvulkan_nouveau lvp:libvulkan_lvp; do
        j="$out/share/vulkan/icd.d/''${icd%%:*}_icd.x86_64.json"
        grep -q "\"library_path\": \"$L/''${icd#*:}.so\"" "$j" || { echo "FATAL: ICD json path in $j" >&2; exit 1; }
      done
      for s in iris_screen_create zink_create_screen llvmpipe_create_screen softpipe_create_screen; do
        nm -p "$L/libgallium-26.3.1.so" | grep -c "$s" | grep -qv '^0$' || { echo "FATAL: no $s in libgallium" >&2; exit 1; }
      done
      # NAK is in NVK (its Rust symbols)
      nm -p "$L/libvulkan_nouveau.so" | grep -c nak_compile_shader | grep -qv '^0$' || { echo "FATAL: no NAK in NVK" >&2; exit 1; }
      # mesa-clc is build-only: no library may need clang or the translator at run time.  llvmpipe and lavapipe JIT
      # with libLLVM, so libgallium and lvp need it, found through their RUNPATH (llvm's lib/, not lib/amd64).
      for l in "$L"/*.so*; do
        [ -h "$l" ] && continue
        ! elfdump -d "$l" | grep NEEDED | grep -q -E 'libclang|LLVMSPIRV' || { echo "FATAL: $l needs clang at run time" >&2; exit 1; }
        if elfdump -d "$l" | grep NEEDED | grep -q libLLVM; then
          elfdump -d "$l" | grep RUNPATH | grep -q "${llvm}/lib" || { echo "FATAL: $l needs libLLVM, RUNPATH lacks it" >&2; exit 1; }
        fi
      done
      elfdump -d "$L/libgallium-26.3.1.so" | grep NEEDED | grep -q libLLVM || { echo "FATAL: llvmpipe without libLLVM" >&2; exit 1; }
    '';
  });

  # tinymesa (tinygrad/tinymesa, MIT): NIR + NAK as one shared library, the shader compiler tinygrad's NV backend loads
  # (DEV=NV:NAK).  It is tinymesa's NAK half on mesa's own tree, with the NVK-only configuration it was first built with: tinymesa's NAK const-offsets
  # patch (tinymesa-nak-const-offsets.patch, its patches/0002 at tinymesa d39ea6f), the gnu_symbol_visibility drop its
  # apply_patches.py makes, and a src/tinymesa/meson.build with only the NAK library (no freedreno ir3, no llvmpipe:
  # tinygrad binds those for other devices).  Only that one target is built.
  tinymesa = mkSrcPkg ({
    pname = "tinymesa"; version = "26.3.1";
  } // mesaArgs // {
    build = ''
      patch -p1 --fuzz=0 < ${./tinymesa-nak-const-offsets.patch}
      for d in compiler compiler/nir nouveau/compiler util; do
        sed -i '/gnu_symbol_visibility/d' src/$d/meson.build
      done
      mkdir src/tinymesa
      cat > src/tinymesa/meson.build <<'EOF'
      # The entry points tinygrad's autogen/mesa.py binds for NAK, kept by -u through link_whole.
      syms = ['nak_compiler_create', 'nak_compiler_destroy', 'nak_nir_options', 'nak_preprocess_nir',
        'nak_compile_shader', 'nak_shader_bin_destroy', 'blob_reader_init', 'nir_deserialize', 'nir_serialize',
        'glsl_type_singleton_init_or_ref', 'glsl_type_singleton_decref', 'nir_builder_init_simple_shader',
        'blob_init', 'ralloc_free']
      args = []
      foreach s : syms
        args += '-Wl,-u,' + s
      endforeach
      shared_library('tinymesa', link_whole : [ _libnir ], link_args : args, dependencies : [ idep_nak ],
        install : true, install_tag : 'tinymesa')
      EOF
      echo "subdir('tinymesa')" >> src/meson.build
    '' + mesaConfigure tinymesaFlags + ''
      ninja -C _b -j''${NIX_BUILD_CORES:-16} src/tinymesa/libtinymesa.so
      # meson's install drops the build-tree RUNPATH entries; the tag installs this one library only
      meson install -C _b --no-rebuild --tags tinymesa
      # tinygrad looks the entry points up by name, and must not pull LLVM in with the library.
      for s in nak_compile_shader nir_deserialize glsl_type_singleton_init_or_ref; do
        elfdump -s -N .dynsym "$out/lib/amd64/libtinymesa.so" | grep -E "GLOB +D +[0-9]+ +\.text +$s\$" > /dev/null \
          || { echo "FATAL: libtinymesa.so does not export $s" >&2; exit 1; }
      done
      ! elfdump -d "$out/lib/amd64/libtinymesa.so" | grep NEEDED | grep -q -E 'libLLVM|libclang' \
        || { echo "FATAL: libtinymesa.so needs LLVM" >&2; exit 1; }
    '';
  });
}
