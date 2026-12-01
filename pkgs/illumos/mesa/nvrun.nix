# nvrun.nix -- pkgs.solnix.nvrun: run a Vulkan app on the NVIDIA dGPU (nouveau + NVK) and show its frames in COSMIC
# as an ordinary wl_shm client, G2 in docs/gpu-offload-g2.md.  The wrapper names mesa's NVK ICD as the only Vulkan
# driver and turns on Mesa's WSI software path, the one presentation route that needs no dma-buf (i915 cannot import
# one from nouveau).  GL apps get zink on NVK the same way: MESA_LOADER_DRIVER_OVERRIDE=zink, which EGL keeps on its
# wl_shm platform (mesa-26.3.1-egl-zink-swrast.patch).
{ mesa, libdrm-devfix, bash, coreutils, gnused }:
derivation {
  name = "nvrun"; pname = "nvrun";
  system = "x86_64-solaris";
  builder = "${bash}/bin/bash";
  PATH = "${coreutils}/bin:${gnused}/bin";
  icd = "${mesa}/share/vulkan/icd.d/nouveau_icd.x86_64.json";
  drmfix = "${libdrm-devfix}/lib/amd64";
  script = ./nvrun.sh;
  args = [ "-c" ''
    set -eu
    mkdir -p "$out/bin"
    sed -e "1s|^#!.*|#!${bash}/bin/bash|" -e "s|@icd@|$icd|" -e "s|@drmfix@|$drmfix|" "$script" > "$out/bin/nvrun"
    chmod 0555 "$out/bin/nvrun"
    # The ICD it names must exist, it must export it, and an empty command line must be refused.
    [ -f "$icd" ] || { echo "FATAL: no NVK ICD at $icd" >&2; exit 1; }
    [ "$("$out/bin/nvrun" ${bash}/bin/bash -c 'echo "$VK_DRIVER_FILES $MESA_VK_WSI_DEBUG $MESA_LOADER_DRIVER_OVERRIDE"')" = "$icd sw zink" ] || { echo "FATAL: nvrun does not set VK_DRIVER_FILES, MESA_VK_WSI_DEBUG and MESA_LOADER_DRIVER_OVERRIDE" >&2; exit 1; }
    [ -f "$drmfix/libdrm.so.2" ] || { echo "FATAL: no libdrm-devfix at $drmfix" >&2; exit 1; }
    [ "$(LD_LIBRARY_PATH_64=/x "$out/bin/nvrun" ${bash}/bin/bash -c 'echo "$LD_LIBRARY_PATH_64"')" = "$drmfix:/x" ] || { echo "FATAL: nvrun does not put libdrm-devfix first on LD_LIBRARY_PATH_64" >&2; exit 1; }
    r=0; "$out/bin/nvrun" > /dev/null 2>&1 || r=$?
    [ "$r" = 2 ] || { echo "FATAL: nvrun with no command exited $r, not 2" >&2; exit 1; }
  '' ];
}
