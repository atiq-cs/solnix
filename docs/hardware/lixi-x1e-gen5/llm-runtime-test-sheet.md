# lixi: LLM runtime test sheet (CPU -> iGPU Vulkan -> dGPU Vulkan -> CUDA/NPU)

Run this at the machine, over ssh where a step says so.  It proves davros and llama.cpp use each compute
resource on lixi in turn, ranked by what is provable soonest.  Nothing here reboots lixi or changes a GPU
binding except where a step is explicit and gated on an operator-at-the-machine boot-once BE (the discipline the
GPU stage sheets already use: docs/hardware/lixi-x1e-gen5/gpu-stage1-sheet.md).

The hardware: Intel Iris Xe iGPU (8086:46a6, i915 bound at boot since BE solnix-11, /dev/dri/renderD128 live,
inteldrm ALDERLAKE_P gen 12), NVIDIA RTX 3080 Ti dGPU (10de:2420, GA103, nvidia modules on the media but no GSP
firmware, never attached), and the Intel AI Boost NPU (no illumos driver).

Prerequisite for every tier: the solnix store paths for davros and llama-cpp-vulkan are present on lixi (install
from the wip/llm1 wave, or copy the NARs from the llm1 bank).  Set a shell variable to each:

    DAVROS=$(nix-store -q --outputs /nix/var/nix/profiles/... )   # or the exact /nix/store/...-davros-* path
    LLAMA=/nix/store/...-llama-cpp-vulkan-0.7.0

## Tier 1 -- CPU (provable the moment BE 66 boots; davros already runs on lixi)

davros already builds and passes its full test suite on lixi (docs/reports/platforms-2026-11-24.md: make test
139 binaries, golden Paris, the e2e matrix).  This tier proves the *packaged* binary runs on the CPU.

1. A tiny model on the CPU, greedy, deterministic:

       $DAVROS/bin/davros --model stories260K.gguf --prompt "Once upon a time" \
         --max-tokens 16 --temperature 0 --simd scalar --threads 4 --no-update-check

   PASS: stdout carries ", there was a little girl named Lily. She loved to play".  (A real model such as
   SmolLM2-135M-Instruct-f16.gguf answers a real prompt; stories260K is the deterministic micro-check.)

2. The same for llama.cpp's CPU backend:

       $LLAMA/bin/llama-cli --version                                  # version: 0.7.0 ... build 11669
       $LLAMA/bin/llama-completion -m stories260K.gguf -p "Once upon a time" -n 16 --temp 0 -s 1 -t 4 -no-cnv -ngl 0

   PASS: the same story on stdout, and an "eval time = ... / 15 runs ... tokens per second" line on stderr.

3. davros uses every CPU core: run a real model under the server and watch the thread sweep pick the box's
   core count (davros's startup placement probe), or `--threads $(psrinfo | wc -l)` and confirm the tok/s scales.

Ranked first because davros's CPU engine is already proven on this exact silicon; only the packaging is new.

## Tier 2 -- iGPU Vulkan (ANV on the Iris Xe; provable after BE 66 boots, no NVIDIA needed)

The live i915 gives /dev/dri/renderD128.  Mesa's Intel ICD (libvulkan_intel.so, built by pkgs/illumos/mesa) is
the Vulkan driver for the Iris Xe.  A COSMIC session already points VK_DRIVER_FILES at the Intel ICD
(desktop-cosmic-config.nix); outside a session, set it by hand.  Note /dev/dri/* is 0600 to the console user
(logindevperm), so run these from a console login on lixi, not a bare ssh, unless the device perms are opened.

0. Confirm the render node and the ICD:

       ls -l /dev/dri/                      # card0, renderD128 exist
       MESA=/nix/store/...-mesa-26.3.1      # the ANV ICD build
       export VK_DRIVER_FILES=$MESA/share/vulkan/icd.d/intel_icd.x86_64.json

1. The Vulkan device scan sees the Iris Xe (not "(none)"):

       $LLAMA/bin/llama-cli --list-devices
       $DAVROS/bin/davros --list-devices

   PASS: a Vulkan device named for the Intel Iris Xe (Alder Lake-P) appears.  NEG control: with
   VK_DRIVER_FILES pointed at a nonexistent json, the scan reports no device -- so a PASS means the ICD bound.

2. A model on the iGPU through Vulkan:

       $LLAMA/bin/llama-cli -m SmolLM2-135M-Instruct-f16.gguf -p "The capital of France is" -n 8 --temp 0 -ngl 99
       $DAVROS/bin/davros --model SmolLM2-135M-Instruct-f16.gguf --server --device vulkan --gpu-layers all --port 8080 &
       curl -s localhost:8080/v1/completions -d '{"prompt":"The capital of France is","max_tokens":8,"temperature":0}'

   PASS: the model loads with its layers on the Vulkan device (the log names the Intel GPU) and answers.
   NB: davros's CLI --prompt does not take --device vulkan (platforms report); use --server for the GPU path.
   NB: davros's libxtc accel fence is off on illumos (Makefile ACCEL_OS=Linux,FreeBSD), so the device thread
   polls the GPU; the Vulkan path still runs, it is just not the fiber-parked fence model.

3. A/B tok/s: the same model and prompt on -ngl 0 (CPU) vs -ngl 99 (Vulkan), interleaved, temperature 0,
   nothing else on the box.  Report both numbers honestly (software-tuned CPU AVX2 may rival the Iris Xe on a
   tiny model; the win grows with model size, as the FreeBSD RADV A/B showed: 2.4x on a 1.7B at Q8_0).

This is the first real GPU-accelerated LLM on solnix, on the open Intel stack, with no NVIDIA CUDA in the path.

## Tier 3 -- dGPU Vulkan (NVK on the RTX 3080 Ti; after the PRIME/nvidia stack lands)

Gated on the NVIDIA open kernel driver binding the dGPU with GSP firmware (unfree,
hardware.graphics.nvidia.acceptFirmwareLicense), which has never attached on lixi (docs/x1e-gpu-runtime-bind.md),
plus a supervised boot-once BE at the machine with the deadman and a dump armed (the GPU stage-sheet discipline).

1. After the dGPU attaches and /dev/dri/card1 + renderD129 (or the nvrun wrapper's node) exist, point the ICD at
   NVK (nvrun sets VK_DRIVER_FILES to mesa-nvk's nouveau_icd.x86_64.json; docs/gpu-offload-g2.md):

       nvrun $LLAMA/bin/llama-cli --list-devices          # the NVK device (RTX 3080 Ti) appears
       nvrun $DAVROS/bin/davros --model <model>.gguf --server --device vulkan --gpu-layers all --port 8081 &

   PASS: the device scan names the NVIDIA GPU through NVK, and a model decodes on it.

2. A/B: iGPU-ANV vs dGPU-NVK vs CPU on the same model.  The dGPU should win on a large model.

NVK (libvulkan_nouveau.so) is compile-complete and the ICD is wired; this tier is purely hardware-gated on the
nouveau/nvidia-open DRM runtime.

## Tier 4 -- CUDA and NPU (not reachable; stated for completeness)

- **dGPU CUDA:** NVIDIA's proprietary CUDA kernel module has no illumos port and never will from us.  The open
  NVK/Vulkan path (Tier 3) is the NVIDIA route on solnix.  Do not plan a CUDA tier; there is nothing to run.
- **NPU (Intel AI Boost / VPU):** no illumos driver exists, and no BSD reference to crib.  A driver plus the
  Level-Zero/VPU userspace is a from-scratch research effort.  There is nothing to test today; record it as open.

## Order of proof (soonest first)

1. CPU davros + llama.cpp  -- the moment BE 66 boots (davros already runs on lixi).
2. iGPU Vulkan (ANV)       -- after BE 66, with the Mesa ANV ICD installed; no NVIDIA needed.
3. dGPU Vulkan (NVK)       -- after the nouveau/nvidia-open DRM + GSP firmware attach (the PRIME stack + a
                              supervised session), then nvrun.
4. CUDA / NPU              -- not reachable; nothing to run.
