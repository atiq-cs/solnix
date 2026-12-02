# CUDA and NVIDIA Vulkan in a Linux zone (opt-in, unfree)

solnix can run NVIDIA's own Linux driver userspace (libcuda, NVML and `nvidia-smi`, and NVIDIA's Vulkan driver) in
an lx zone, on top of the host's open nvidia kernel modules.  Programs built for Linux, such as llama.cpp's CUDA
backend or PyTorch, then run in the zone at the speed they get on Linux.  On an A10G, llama.cpp's CUDA backend
generates tokens about 1.7 times as fast as NVK, Mesa's free Vulkan driver.

The base system stays free.  NVIDIA's userspace is unfree, so you opt in to it the way NixOS asks you to, and your
machine fetches it from NVIDIA and unpacks it.  The solnix binary cache never serves it.

## Turning it on

```nix
{ lib, ... }: {
  # the NixOS opt-in: everything unfree, or (better) just this package
  nixpkgs.config.allowUnfreePredicate = p: builtins.elem (lib.getName p) [ "nvidia-linux-userspace" ];

  solnix.enableZones = true;
  solnix.firewall.enable = true;              # the zones' NAT
  solnix.zones.cuda = {
    brand = "lx";
    address = "10.231.0.5/24";
    lxKernelVersion = "5.10.0";
    nvidia.enable = true;
  };
}
```

`nvidia.enable` does three things:

- It grants the zone NVIDIA's device nodes (`allowedDevices`): /dev/nvidiactl, /dev/nvidia0 (and any other GPU),
  /dev/nvidia-uvm, /dev/nvidia-uvm-tools, and /dev/nvidia-modeset.  These are the nodes NVIDIA's container toolkit
  hands a container on Linux.
- It builds `nvidia-linux-userspace-615.71.09` on your machine.  Nix downloads NVIDIA's Linux .run (409 MB) from
  download.nvidia.com, checks its sha256, and copies out 31 files, unmodified and each checked against a pinned
  hash.  The result is 235 MB in your store.  The install hook links those files into the zone's /usr, so the zone
  reads them through its read-only /nix/store; nothing is copied into the zone.
- It makes Debian 13 the zone's default image (`lxRootfs`), because NVIDIA's libraries need glibc.

Without the opt-in, evaluation stops with a message naming `nixpkgs.config.allowUnfree`.  `nvidia.enable` on a
zone that isn't `brand = "lx"` stops evaluation too.

## What the host needs

The host's GPU must be bound to the open nvidia kernel modules at version 615.71.09, with nvidia_uvm (CUDA's
managed memory) and nvidia_modeset attached, and the kernel must carry the lx brand's NVIDIA patch (0041).  RM
refuses a userspace of another version, so the two versions are pinned together.  On a host that binds the GPU
with `hardware.graphics.nvidia.attachAtBoot`, `nvidia.enable` also turns on `hardware.graphics.nvidia.modeset`, so
the boot environment lays nvidia_modeset.conf.  That host path doesn't lay nvidia_uvm yet; see "Limits" below.

## Using it

```sh
zoneadm -z cuda boot          # or autoStart = true
zlogin cuda
nvidia-smi                    # the GPU, the driver version, the memory in use
```

In the zone, NVIDIA's libraries are where Linux programs look for them (/usr/lib/x86_64-linux-gnu).  Install the
rest of what a program needs with apt.  NVIDIA's Vulkan driver needs Debian's X client libraries, even with no X
server:

```sh
apt-get install -y libx11-6 libxext6 vulkan-tools
vulkaninfo --summary          # lists the GPU with DRIVER_ID_NVIDIA_PROPRIETARY
```

The CUDA toolkit (nvcc, cuBLAS) for building CUDA programs is a separate NVIDIA download; NVIDIA's Debian 13
repository has it (`cuda-nvcc-13-4`, `libcublas-dev-13-4`).  It goes in the zone, not in solnix.

## Testing it

configurations/nvidia-zone-test.nix is cloud-ec2 with two Debian zones: `cuda` with `nvidia.enable`, and `plain`
without it (the negative case).  On a host whose GPU is bound to the nvidia-oss CUDA module set (nvidia,
nvidia_uvm, nvidia_modeset) and which runs that configuration, boot both zones, then in each zone install
`gcc libc6-dev vulkan-tools libx11-6 libxext6` and build scripts/test-nvidia-zone-vadd.c as /root/cu/vadd
(`gcc -O2 -o vadd test-nvidia-zone-vadd.c -ldl`).  Then, in the global zone:

```sh
bash scripts/test-nvidia-zone.sh cuda plain
```

## What was measured

On an EC2 g5.xlarge (NVIDIA A10G), with configurations/nvidia-zone-test.nix, a zone `cuda` with `nvidia.enable`
and a zone `plain` without it, both Debian 13:

- scripts/test-nvidia-zone.sh passes 12 of 12 checks: the five nodes, `nvidia-smi -L`, a CUDA vector add with
  device memory and with managed (UVM) memory, and `vulkaninfo` on NVIDIA's driver.  Its three negative checks
  pass too: the plain zone has no /dev/nvidia* and no NVIDIA files, and `cuInit` fails there even with NVIDIA's
  libcuda loaded from the store.
- The soak, in the cuda zone.  Two CUDA processes at once, each holding 4 GiB, both compute correctly and
  `nvidia-smi` lists both.  A process killed with `kill -9` while it holds 8 GiB of device memory gives all of it
  back (8463 MiB in use, then 0, with no compute process left).  Two runs of 1000 processes, each doing `cuInit`, a
  context, a 1 MiB allocation and exit, all succeed, and the nvidia and UVM kernel memory caches hold exactly the
  same number of buffers before and after.  A process forked from one that has called `cuInit` can't use CUDA in
  the child (`cuInit` returns CUDA_ERROR_NOT_INITIALIZED), as on Linux; fork and exec works.
- The thermal guard's client query (`fuser -d` on /dev/nvidia0, /dev/nvidiactl and /dev/nvidia-uvm, as
  nvidia-guard.sh runs it in the global zone) lists a zone's CUDA process by its global-zone pid, and a
  `kill -STOP` then `kill -CONT` from the global zone leaves the process computing correctly.

llama.cpp 0.7.0 with Qwen3-8B Q4_K_M (`llama-bench -ngl 99 -fa 0 -p 512 -n 128 -r 1`, a fresh process per run),
on the same g5, in tokens per second.  CUDA and NVIDIA Vulkan alternated in six rounds; NVK ran from a second boot
environment on the same instance with nouveau bound instead of nvidia, through nvrun, after one warm-up run.

| backend | runs | prompt, pp512 (median, CV) | generation, tg128 (median, CV) |
|---|---|---|---|
| CUDA, in the zone | 6 | 2988 (5.0%) | 86.43 (0.14%) |
| NVIDIA Vulkan, in the zone | 6 | 2545 (1.1%) | 82.01 (0.08%) |
| NVK (Mesa 26.3.1, free), in the global zone | 3 | 1215 (0.2%) | 49.99 (0.35%) |

CUDA generates 1.73 times as fast as NVK and processes the prompt 2.46 times as fast; NVIDIA's Vulkan driver
reaches 95% of CUDA's generation speed.  Every CUDA generation run beat every NVIDIA Vulkan run, and those beat
every NVK run.  CUDA's prompt speed varied more (2755 to 3131) than its ordering against the others.

## Limits

- CUDA and Vulkan compute only.  Presenting Vulkan frames on screen from the zone needs nvidia-drm and more lx
  work, and isn't done.
- `hardware.graphics.nvidia.attachAtBoot` lays the nvidia-oss modules without nvidia_uvm, so on such a host CUDA's
  managed memory, and CUDA itself, fails in the zone until the boot environment carries the CUDA module set.
- Each CUDA process leaves an empty socket file, /tmp/.ABSK_cuda-uvmfd-..., in the zone.  libcuda opens a
  Linux abstract-namespace socket, and lx stands those in with files under /tmp that it removes only when a later
  bind reuses the name.  Each holds about 2 KB of kernel memory (a ZFS file) until removed; clear them with
  `find /tmp -name '.ABSK_cuda-uvmfd*' -type s -delete` in the zone if a long-lived zone runs many short jobs.
- One driver version, 615.71.09.  A new NVIDIA release means a new .run hash, new file hashes and new kernel
  modules, together.

## Why it's built this way

This follows NixOS.  There, `hardware.nvidia.package` is unfree and evaluation fails without
`nixpkgs.config.allowUnfree` or a predicate that admits it, and `hardware.nvidia-container-toolkit` gives a
container the host driver's userspace and its /dev/nvidia* nodes.  Here the zone takes the container's place.

Two departures, both for the licence: NVIDIA's Driver License Agreement lets the files be redistributed only
unmodified and with the agreement attached, and solnix's cache is published in the maintainer's name.  So the
package is built from NVIDIA's URL on each machine that wants it, and the files stay byte-identical: no patchelf,
no strip.  An lx zone runs them with its own Linux loader, so they need no store paths rewritten, which nixpkgs has
to do on NixOS.  The package can't reach the cache by any route: pkgs.solnix holds a function of the opt-in rather
than a derivation, so the flake's package list (what the builders build) never names it, and the publish gate
refuses any path named `nvidia-linux-userspace-*` (scripts/not-for-cache.tsv), whatever a row's flags say.
