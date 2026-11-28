# nvrun.nix -- pkgs.solnix.nvrun: run a Vulkan app on the NVIDIA dGPU (nouveau + NVK) and show its frames in COSMIC
# as an ordinary wl_shm client, G2 in docs/gpu-offload-g2.md.  The wrapper names mesa-nvk's NVK ICD as the only Vulkan
# driver and turns on Mesa's WSI software path, the one presentation route that needs no dma-buf (i915 cannot import
# one from nouveau).  Vulkan only: Zink GL needs a Mesa change first (the doc's last section).
{ mesa-nvk }:
derivation {
  name = "nvrun"; pname = "nvrun";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  PATH = "/usr/bin";
  icd = "${mesa-nvk}/share/vulkan/icd.d/nouveau_icd.x86_64.json";
  script = ./nvrun.sh;
  args = [ "-c" ''
    set -eu
    mkdir -p "$out/bin"
    sed "s|@icd@|$icd|" "$script" > "$out/bin/nvrun"
    chmod 0555 "$out/bin/nvrun"
    # The ICD it names must exist, it must export it, and an empty command line must be refused.
    [ -f "$icd" ] || { echo "FATAL: no NVK ICD at $icd" >&2; exit 1; }
    [ "$("$out/bin/nvrun" /usr/bin/bash -c 'echo "$VK_DRIVER_FILES $MESA_VK_WSI_DEBUG"')" = "$icd sw" ] || { echo "FATAL: nvrun does not set VK_DRIVER_FILES and MESA_VK_WSI_DEBUG" >&2; exit 1; }
    r=0; "$out/bin/nvrun" > /dev/null 2>&1 || r=$?
    [ "$r" = 2 ] || { echo "FATAL: nvrun with no command exited $r, not 2" >&2; exit 1; }
  '' ];
}
