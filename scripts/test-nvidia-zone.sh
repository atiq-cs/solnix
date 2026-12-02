#!/usr/bin/env bash
# test-nvidia-zone.sh <zone> <neg zone> [cu dir] (root in the GZ of a host running configurations/nvidia-zone-test.nix,
# both zones booted, the GPU bound to nvidia-oss with nvidia_uvm and nvidia_modeset attached).  Checks
# solnix.zones.<name>.nvidia.enable end to end on the GPU.  [cu dir] (default /root/cu) holds vadd, built in each zone
# (docs/nvidia-compute-zone.md: a CUDA driver API vector add, PTX JIT), and each zone has Debian's vulkan-tools,
# libx11-6 and libxext6 (NVIDIA's Vulkan driver links libX11 and libXext; without them the loader skips its ICD).
#   POS (zone): the nodes, nvidia-smi -L names a GPU, vadd PASS with device and managed (UVM) memory, vulkaninfo lists
#               the GPU on NVIDIA's ICD.
#   NEG (neg zone: the same image without nvidia.enable): no /dev/nvidia*, no NVIDIA files in its /usr, and cuInit
#               fails even with NVIDIA's libcuda loaded from the store (LD_LIBRARY_PATH), so the device grant is what
#               the zone lacks.
set -u
Z=$1 N=$2 CU=${3:-/root/cu}; bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
inz() { zlogin "$1" "/usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin HOME=/root $2" 2>&1; }
want() { if echo "$3" | grep -qE "$2"; then ok "$1"; else fail "$1: $(echo "$3" | tail -3 | tr '\n' ' ')"; fi; }
for d in nvidiactl nvidia0 nvidia-uvm nvidia-uvm-tools nvidia-modeset; do
  want "$Z: /dev/$d" "^c" "$(inz "$Z" "ls -l /dev/$d")"
done
want "$Z: nvidia-smi -L names a GPU" '^GPU 0: ' "$(inz "$Z" 'nvidia-smi -L')"
want "$Z: vadd, device memory" 'device vadd n=[0-9]+ mismatches=0 PASS' "$(inz "$Z" "$CU/vadd")"
want "$Z: vadd, managed (UVM) memory" 'managed vadd n=[0-9]+ mismatches=0 PASS' "$(inz "$Z" "$CU/vadd managed")"
want "$Z: vulkaninfo, NVIDIA's ICD" 'DRIVER_ID_NVIDIA_PROPRIETARY' "$(inz "$Z" 'vulkaninfo --summary')"
want "NEG $N: no /dev/nvidia*" '^none$' "$(inz "$N" 'sh -c "ls /dev/nvidia* 2>/dev/null || echo none"')"
want "NEG $N: no NVIDIA files in /usr" '^none$' \
  "$(inz "$N" 'sh -c "ls /usr/bin/nvidia-smi /usr/lib/x86_64-linux-gnu/libcuda.so.1 2>/dev/null || echo none"')"
U=$(zonecfg -z "$Z" info attr name=solnix-install | sed -n 's/^[[:space:]]*value: //p' | xargs grep -o 'LX_NVIDIA=[^ ]*' | cut -d= -f2)
[ -n "$U" ] || fail "$Z: no LX_NVIDIA in its install env"
want "NEG $N: cuInit fails with NVIDIA's libcuda but no nodes" '^cuInit +[1-9][0-9]* ' \
  "$(inz "$N" "env LD_LIBRARY_PATH=$U/usr/lib/x86_64-linux-gnu $CU/vadd")"
exit $bad
