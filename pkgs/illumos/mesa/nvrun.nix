# nvrun.nix -- pkgs.solnix.nvrun: run a Vulkan app on the NVIDIA dGPU (nouveau + NVK) and show its frames in COSMIC
# as an ordinary wl_shm client, G2 in docs/gpu-offload-g2.md.  The wrapper names mesa's NVK ICD as the only Vulkan
# driver and turns on Mesa's WSI software path, the one presentation route that needs no dma-buf (i915 cannot import
# one from nouveau).  GL apps get zink on NVK the same way: MESA_LOADER_DRIVER_OVERRIDE=zink, which EGL keeps on its
# wl_shm platform (mesa-26.3.1-egl-zink-swrast.patch).
{ mesa, bash, coreutils, gnused }:
derivation {
  name = "nvrun"; pname = "nvrun";
  system = "x86_64-solaris";
  builder = "${bash}/bin/bash";
  PATH = "${coreutils}/bin:${gnused}/bin";
  icd = "${mesa}/share/vulkan/icd.d/nouveau_icd.x86_64.json";
  script = ./nvrun.sh;
  args = [ "-c" ''
    set -eu
    mkdir -p "$out/bin"
    sed -e "1s|^#!.*|#!${bash}/bin/bash|" -e "s|@icd@|$icd|" "$script" > "$out/bin/nvrun"
    chmod 0555 "$out/bin/nvrun"
    # The ICD it names must exist, it must export it, and an empty command line must be refused.
    [ -f "$icd" ] || { echo "FATAL: no NVK ICD at $icd" >&2; exit 1; }
    [ "$("$out/bin/nvrun" ${bash}/bin/bash -c 'echo "$VK_DRIVER_FILES $MESA_VK_WSI_DEBUG $MESA_LOADER_DRIVER_OVERRIDE"')" = "$icd sw zink" ] || { echo "FATAL: nvrun does not set VK_DRIVER_FILES, MESA_VK_WSI_DEBUG and MESA_LOADER_DRIVER_OVERRIDE" >&2; exit 1; }
    # NVK finds the dGPU at card1 only through a libdrm that decodes a DRM minor with the SVR4 __major()/__minor()
    # (graphics/libs.nix's device patch; the SVR3 macros read every instance as 0).  So the libdrm.so.2 that NVK's ICD
    # library loads by its RUNPATH must import them.
    lib=$(sed -n 's/.*"library_path": *"\([^"]*\)".*/\1/p' "$icd")
    drm=""
    for d in $(/usr/bin/elfdump -d "$lib" | sed -n 's/.*RUNPATH *0x[0-9a-f]* *//p' | tr ':' ' '); do
      [ -f "$d/libdrm.so.2" ] && { drm=$d/libdrm.so.2; break; }
    done
    [ -n "$drm" ] || { echo "FATAL: no libdrm.so.2 on $lib's RUNPATH" >&2; exit 1; }
    [ "$(/usr/bin/elfdump -s "$drm" | sed -n -E '/ (__major|__minor)$/p' | wc -l)" -ge 2 ] \
      || { echo "FATAL: $drm decodes DRM minors with the SVR3 macros (no __major/__minor)" >&2; exit 1; }
    r=0; "$out/bin/nvrun" > /dev/null 2>&1 || r=$?
    [ "$r" = 2 ] || { echo "FATAL: nvrun with no command exited $r, not 2" >&2; exit 1; }
  '' ];
}
