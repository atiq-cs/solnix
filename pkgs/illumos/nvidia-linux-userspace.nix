# nvidia-linux-userspace 615.71.09: NVIDIA's proprietary Linux userspace (CUDA driver API, NVML, nvidia-smi, the
# Vulkan ICD and the glvnd EGL pieces it needs), unpacked from NVIDIA's own .run into a Linux root-file-system
# overlay for an lx zone (solnix.zones.<name>.nvidia.enable, modules/config/zones.nix).
#
# The version MUST equal the nvidia-oss kernel modules' (615.71.09): RM refuses a userspace of another version.
#
# LICENCE: the NVIDIA Driver License Agreement (LICENSE in the .run, installed next to the files).  The binaries are
# unfree, and solnix never serves them: this derivation is built on the user's machine from NVIDIA's download URL,
# and the public cache refuses it by name (scripts/not-for-cache.tsv, check B12).  It is a function of allowUnfree,
# so it can't be called by accident, and pkgs.solnix holds the function, not a derivation, so the flake's packages
# set (what the builders' drv_for and lane-push-check walk) never lists it.  meta.license = unfree and
# meta.hydraPlatforms = [ ], the marks nixpkgs' nvidia-x11 carries for Hydra (pkgs/os-specific/linux/nvidia-x11).
#
# The files are copied byte for byte (the Agreement's 1.1(d): "not modified in any way"): no patchelf, no strip.  An
# lx zone runs them with its own glibc loader in a Linux layout, so they need no store paths, and the out references
# nothing (allowedReferences = [ ]).  The overlay holds exactly what nvlx1 ran on the A10G (2026-12-01):
#   usr/lib/x86_64-linux-gnu  libcuda, libnvidia-ml, libnvidia-ptxjitcompiler, libnvidia-nvvm, libnvidia-gpucomp
#                             (CUDA + NVML); libGLX_nvidia (the Vulkan ICD) and libnvidia-glcore/-glsi/-tls/-glvkspirv;
#                             libEGL_nvidia + libnvidia-eglcore and glvnd's libEGL + libGLdispatch (without them the
#                             ICD hides vkCreateInstance); libnvidia-allocator, libnvidia-cfg; the SONAME links
#                             NVIDIA's installer makes (.manifest)
#   usr/bin/nvidia-smi
#   usr/share/vulkan/icd.d/nvidia_icd.json, usr/share/glvnd/egl_vendor.d/10_nvidia.json
#   usr/share/doc/nvidia-linux-userspace/LICENSE
# Not included: 32-bit libraries (the no-compat32 .run has none), GLX/OpenGL for X11 (libGLX, libOpenGL: an lx zone has
# no X server), the Wayland/GBM EGL platforms, OptiX/NGX, libcudadebugger, the persistenced daemon.
#
# Source: the same pinned .run as nvidia-gsp-firmware.nix (a makeself archive: a 1019-line shell header, then a zstd
# tar), so one download serves the firmware and this.  Store tools only; the pinned file hashes below are the gate.
{ system ? "x86_64-solaris"
, allowUnfree ? false
, tools                       # store bin dirs (":"-joined) with zstd tar head tail sed grep mktemp find digest ln
}:

let
  version = "615.71.09";
  run = import <nix/fetchurl.nix> {
    url = "https://download.nvidia.com/XFree86/Linux-x86_64/${version}/NVIDIA-Linux-x86_64-${version}.run";
    name = "NVIDIA-Linux-x86_64-${version}.run";
    sha256 = "cdceed22bbeb61248d1a6deabc2596673e3a6501698ee71ac8d2fdc28f3b70fe";
  };
  # name -> sha256 of every file taken from the .run, unmodified (nvprop1's extraction of this .run, 2026-12-01)
  pins = ''
    85a8cc8cf00419ceb295ec62c481d05b4cdbdab10f25c5375d6d24bdbe00b4d9 libcuda.so.${version}
    283793c0c30dc32f87c0e9fc9b5326fe764bad156e61afa3e997684c47b29a95 libnvidia-ml.so.${version}
    8e38b5cbac5075f965d04520a403c84f55ca4e07dfd970f169d71db193da0454 libnvidia-ptxjitcompiler.so.${version}
    9291e7cbb9f506b4f5b4aa8d4707d713b6718af7b2c63c6af8553a38cddd34ed libnvidia-nvvm.so.${version}
    f796d6f3e11390c934aeadc90ea7f346350394faa40ce7f07f4ef651dfd5687e libnvidia-gpucomp.so.${version}
    d48eb3be2b08a4b51b8b9d6f4996509b36764cc90d479aea3642f98749b632d7 libGLX_nvidia.so.${version}
    6cbc5efe0d29d4fc7d182643ccf321aad49af798e5143e4f7a7fe828a7f60ad0 libnvidia-glcore.so.${version}
    dd8eb2e8110edef25cd5017d0dbb4d5959e6d8ae8d15181d40f1554bb47b15c8 libnvidia-glsi.so.${version}
    c5ef0a045283578d9cf4b97e71f3caa1434127ff0d61e4d837f8de76d3e2924a libnvidia-tls.so.${version}
    446ca3a13bbdd2c4d8c52dc9f564d6fee054bc6610b13b008d607ccc805dc678 libnvidia-glvkspirv.so.${version}
    55bc036537d02dd4e45d1aa117f29355d8b4f992067a8eacad18702bef18f52d libEGL_nvidia.so.${version}
    d314812db5967416334e578e0e557310b9b9aaadfcb130526e29ea9f701e12c0 libnvidia-eglcore.so.${version}
    f3f0dd5660685f1cdea351fa7f0f868379114a07efdcff3cf74ab10fe6ce6a98 libnvidia-allocator.so.${version}
    986a697164712f6f2a291cb2dc3c857773e9664f23b4ea08d7f36b2f73b6d62f libnvidia-cfg.so.${version}
    6fe9b61db270defc1bd27749bc1e7fdb9faad26d710927d604d412b289a06785 libEGL.so.1.1.0
    dcaa73f46f7c1e0070740216dae2c8968b123868d89f3d5798c05c82f488764e libGLdispatch.so.0
    23448637d24ac559d1eafff075cde5ec97c1e6779c55d5d3fbdfb431d5bf3657 nvidia-smi
    0034b439a49d500db3d6e7f2d945667e1f3b5f46d19a0b8ac58fced1d555b6e2 nvidia_icd.json
    9e6f14afaa7523370ad96e6675d3357441ee3985e60405cb3e0ced30b2ddaf76 10_nvidia.json
    c692fb14ad4f499c6aee1b9e144e6905148c420e6225b17cb2937366c1e507ad LICENSE
  '';
in
if !allowUnfree then
  throw ''
    nvidia-linux-userspace-${version} is NVIDIA's proprietary Linux driver userspace (libcuda, NVML, the Vulkan ICD),
    under the NVIDIA Driver License Agreement: unfree.  Set nixpkgs.config.allowUnfree = true (or an
    allowUnfreePredicate that admits "nvidia-linux-userspace") to build it on this machine from NVIDIA's download.
  ''
else
derivation {
  name = "nvidia-linux-userspace-${version}";
  pname = "nvidia-linux-userspace";
  inherit system run version pins;
  builder = "/usr/bin/bash";
  PATH = tools;
  allowedReferences = [ ];
  args = [ "-c" ''
    set -eu
    for t in zstd tar head tail sed grep mktemp find digest ln; do
      command -v $t >/dev/null || { echo "nvidia-linux-userspace: no $t on PATH" >&2; exit 1; }
    done
    w=$(mktemp -d "''${TMPDIR:-/tmp}/nvlu.XXXXXX")
    head -n 1 "$run" | grep -q '^#! /bin/sh' || { echo "nvidia-linux-userspace: not a makeself .run" >&2; exit 1; }
    [ "$(sed -n 4p "$run")" = skip=1019 ] || { echo "nvidia-linux-userspace: makeself skip changed" >&2; exit 1; }
    tail -n +1019 "$run" | zstd -dc | (cd $w && tar xf -)
    L=$out/usr/lib/x86_64-linux-gnu
    mkdir -p $L $out/usr/bin $out/usr/share/vulkan/icd.d $out/usr/share/glvnd/egl_vendor.d \
      $out/usr/share/doc/nvidia-linux-userspace
    # every pinned file, copied unmodified, then checked against its pin
    printf '%s\n' "$pins" | while read -r h f; do
      [ -n "$f" ] || continue
      case $f in
        nvidia-smi) d=$out/usr/bin ;;
        nvidia_icd.json) d=$out/usr/share/vulkan/icd.d ;;
        10_nvidia.json) d=$out/usr/share/glvnd/egl_vendor.d ;;
        LICENSE) d=$out/usr/share/doc/nvidia-linux-userspace ;;
        *) d=$L ;;
      esac
      cp "$w/$f" "$d/$f"
      [ "$(digest -a sha256 "$d/$f")" = "$h" ] || { echo "nvidia-linux-userspace: $f is not the pinned $h" >&2; exit 1; }
    done
    chmod 0555 $L/*.so* $out/usr/bin/nvidia-smi
    chmod 0444 $out/usr/share/vulkan/icd.d/* $out/usr/share/glvnd/egl_vendor.d/* $out/usr/share/doc/nvidia-linux-userspace/*
    # the SONAME links NVIDIA's installer makes (its .manifest's *_SYMLINK lines for these files)
    cd $L
    for so in libcuda.so.1:libcuda.so.${version} libcuda.so:libcuda.so.1 \
        libnvidia-ml.so.1:libnvidia-ml.so.${version} libnvidia-ml.so:libnvidia-ml.so.1 \
        libnvidia-ptxjitcompiler.so.1:libnvidia-ptxjitcompiler.so.${version} \
        libnvidia-nvvm.so.4:libnvidia-nvvm.so.${version} \
        libGLX_nvidia.so.0:libGLX_nvidia.so.${version} libEGL_nvidia.so.0:libEGL_nvidia.so.${version} \
        libEGL.so.1:libEGL.so.1.1.0 \
        libnvidia-allocator.so.1:libnvidia-allocator.so.${version} libnvidia-cfg.so.1:libnvidia-cfg.so.${version}; do
      ln -s "''${so#*:}" "''${so%%:*}"
    done
    cd /; find $w -delete
  '' ];
} // {
  meta = {
    description = "NVIDIA's Linux ${version} driver userspace (CUDA, NVML, nvidia-smi, the Vulkan ICD) for an lx zone";
    homepage = "https://www.nvidia.com/object/unix.html";
    # lib.licenses.unfree (./meta/licenses.json is nixpkgs' lib.licenses at the flake's pin)
    license = (builtins.fromJSON (builtins.readFile ./meta/licenses.json)).unfree;
    hydraPlatforms = [ ];
    platforms = [ "x86_64-solaris" ];
  };
}
