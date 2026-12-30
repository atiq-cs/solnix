# LLM engines on solnix: davros, llama.cpp, vLLM across CPU / iGPU / dGPU / NPU (PLAN)

Lane llm1, 2026-12-08.  The target (maintainer's words): vLLM, llama.cpp, and davros
all work on lixi and use ALL available resources (CPU, NPU, iGPU, dGPU) for model
processing.  This plan ranks the three engines by feasibility, says what builds now
without a booted GPU, what needs the vendor-GPU runtime, and what is research only.
Every claim here comes from reading the tree (read-only); nothing was built yet.

## Executive summary

- **llama.cpp CPU: done and published.**  b4991, 70 tok/s, store path
  `pzdqc1lgzkrjxc06mbmqn3x2f0837pyj-llama-cpp-b4991`.
- **llama.cpp Vulkan: a mature recipe already exists.**  `pkgs/illumos/cli/c-gpuc1.nix`
  (gpuc1 lane, 2026-11-18) builds `llama-cpp-vulkan 0.7.0` with `GGML_VULKAN=ON`:
  `libggml-vulkan.so` that links the Vulkan loader, 500+ compiled SPIR-V shaders, the
  server and tools, and an in-build check that runs CPU inference end to end plus a
  Vulkan device scan.  It is wired into the package set (`cli/default.nix` attr `c16`,
  x86 only).  It is not yet in the served `recipes.tsv`.
- **davros: builds and runs on illumos today.**  The maintainer's own engine already
  passes `make release` (0 warnings) and `make test` (139 binaries) on lixi, SunOS 5.11,
  gcc 15.3, with golden Paris, golden_regression 28/28 and the full e2e matrix green
  (`davros/docs/reports/platforms-2026-11-24.md`).  It has no solnix recipe yet.  This is
  the most tractable of the three and the clear next win.
- **vLLM: not feasible yet.**  It is Python + PyTorch; solnix has no built python3 closure
  and no torch, and torch is far heavier than the GNU leaf tools nixpkgs2 M2 proved.  Honest
  status: blocked behind the python3/torch port, not reachable this quarter.
- **The compute substrate is live on lixi.**  i915 is bound at boot (default BE since
  2026-10-27); `/dev/dri/card0` + `renderD128` exist, inteldrm attaches (ALDERLAKE_P gen 12),
  `DRM_IOCTL_VERSION` returns i915 1.6.0.  That render node is the piece the whole
  `GGML_VULKAN` stack was waiting on.  solnix's Mesa recipe builds the runtime ICDs
  `libvulkan_intel.so` (ANV, the iGPU), `libvulkan_nouveau.so` (NVK, the dGPU path) and
  `libvulkan_lvp.so` (lavapipe, CPU).  So Vulkan on the Iris Xe is **buildable now and
  runtime-reachable on lixi after a boot**, with no NVIDIA CUDA anywhere in the path.

## Feasibility ranking

### 1. davros (easiest) — C, one binary, already builds on illumos

davros is a from-scratch C inference engine on the libxtc runtime, one binary, no Python,
no third-party runtime library but libxtc.  libxtc is **vendored as a git submodule**
(`third_party/libxtc`, `.gitmodules`), not a separate solnix package: davros builds it
in-tree with libxtc's own `dist/configure`.  (The brief's premise that libxtc is a
pre-existing solnix dependency we build is wrong; there is no libxtc recipe in `pkgs/`,
and davros does not need one.)

Build inputs on illumos: gcc + g++ (the C++ compiler is needed for the chat-template
parser), gmake, pthreads, libm, and `-lrt -lsocket -lnsl`.  The Makefile OS-detects SunOS
and sets `__EXTENSIONS__`, the link libraries and UBSan trap mode itself.  `make release`
builds for the host's instruction set; a portable build carries AVX-512 / AVX2 / x86-64-v2
kernels and selects at runtime.

CPU inference is proven on the exact target hardware (lixi) and is the beachhead.  The only
new work is packaging it as a solnix derivation: a `fetchgit` with the submodule, the build
inputs above, a from-source `gmake release`, and an in-build check that runs a tiny model to
Paris (the recipe can mirror the llama-cpp-vulkan check shape).

davros Vulkan (optional, a dlopen module `build/davros-vulkan.so` from `gmake VULKAN=1`)
builds on illumos against vulkan-headers / vulkan-loader / glslc, all of which solnix has.
One honest caveat: libxtc's accelerator fence path (`xtc_accel_wait_fence`) is **disabled on
illumos by design** (`ACCEL_OS := Linux FreeBSD` in davros's Makefile, with the note "illumos
stays off: its DRM sync_files poll ready early").  So on illumos davros's device thread polls
the GPU directly instead of parking a libxtc fiber on the fence fd.  The Vulkan module still
runs; the fence integration is degraded, not absent.  davros `VULKAN=1` has not been built on
illumos yet (only on FreeBSD, where it ran on RADV at 34.4 tok/s vs 14.3 CPU on a 1.7B Q8_0).

### 2. llama.cpp (next) — CPU done, Vulkan recipe exists, needs the runtime Mesa published

CPU is done and published (b4991, 70 tok/s).  The Vulkan recipe (`c-gpuc1.nix`) is mature and
builds clean per its own in-build check, which already runs a model on the CPU backend and a
Vulkan device scan.  What stands between it and a GPU run on lixi:

1. The runtime Mesa that provides `libvulkan_intel.so` (ANV) must be published.  The served
   `mesa` is 24.0.9 (software only, no Vulkan ICDs).  The ANV/NVK/lavapipe ICD Mesa is
   `pkgs/illumos/mesa/default.nix` (Mesa 26.3.1, `-Dvulkan-drivers=intel,nouveau,swrast`),
   which is the mesa-desktop / mesa2 lane's work, being staged.  llama.cpp Vulkan on the iGPU
   needs that Mesa's ANV ICD on the machine.
2. `llama-cpp-vulkan` must be built and published for x86_64-solaris (rows + bank).

### 3. vLLM (hardest) — blocked on python3 + torch

vLLM is a Python package with a PyTorch backend (and a Rust frontend in recent versions).
Running it needs a working python3 on solnix and a built torch.  nixpkgs2 M2 proved the GNU
leaf tools build as nixpkgs derivations on solnix, but the python3 closure is **not yet
built** (memory, nixpkgs2 M2/M3), and torch is a much larger C++/CUDA/LAPACK closure on top of
python3.  Do not claim vLLM works: torch does not build on solnix yet.  vLLM is correctly last
and is a multi-stage port (python3 -> numpy/scipy -> torch CPU -> vLLM), each stage its own
lane.  Even then vLLM's accelerated path assumes CUDA/ROCm; a CPU-only vLLM is possible but far
behind davros and llama.cpp for the same CPU work.

## Compute matrix

| device | engine path | state | gated on |
|---|---|---|---|
| **CPU** | llama.cpp (b4991) | **done + published**, 70 tok/s | - |
| **CPU** | davros | **builds + runs on lixi** (make test 139 pass) | packaging a recipe |
| **CPU** | whisper.cpp 1.9.5 | **published** | - |
| **iGPU (Iris Xe) Vulkan** | llama-cpp-vulkan via Mesa ANV | **buildable now**; runtime reachable on lixi after a boot | publish Mesa 26.3.1 ANV ICD + llama-cpp-vulkan |
| **iGPU (Iris Xe) Vulkan** | davros `VULKAN=1` via Mesa ANV | **buildable now** (write recipe); degraded fence path | davros recipe + Mesa ANV ICD + boot |
| **dGPU (RTX 3080 Ti) Vulkan** | llama/davros via Mesa NVK | recipe builds | the nouveau kernel DRM driver bound to the dGPU; GSP firmware (the PRIME/nvidia lanes) |
| **dGPU CUDA** | - | not reachable | proprietary NVIDIA kernel module; no illumos port.  NVK is the realistic NVIDIA path.  CUDA parity is likely never. |
| **NPU (Intel AI Boost / VPU)** | - | research only | no illumos driver for the X1E's VPU; a from-scratch port.  Honest: not on any near horizon. |

## What builds now, with no booted GPU

1. **davros CPU recipe** (new) — the first real win.  C, one binary, submodule libxtc,
   proven on lixi.
2. **davros `VULKAN=1` module** — compiles against solnix vulkan-headers/loader/glslc; proves
   the Vulkan backend builds on illumos (a build-host without a GPU answers the device scan with
   no device, exactly as `c-gpuc1.nix`'s llama check does).
3. **`llama-cpp-vulkan`** (`c-gpuc1.nix`, exists) — build + publish rows for x86_64-solaris.
4. **Mesa 26.3.1 ANV/NVK/lavapipe ICDs** — already a recipe; its publish is the mesa2/
   mesa-desktop lane's job, and it is the runtime dependency the GPU LLM paths wait on.

## What needs the vendor-GPU runtime (after BE 66 and after the PRIME stack)

- **iGPU Vulkan runtime proof** needs a lixi boot with i915 bound (already the default BE) plus
  the Mesa ANV ICD installed and `VK_DRIVER_FILES` pointed at it.  This is the first provable
  GPU acceleration and needs no NVIDIA anything.
- **dGPU Vulkan (NVK)** needs the NVIDIA open kernel modules bound to the RTX 3080 Ti with GSP
  firmware (unfree, `hardware.graphics.nvidia.acceptFirmwareLicense = true`), which has never
  attached on lixi (`docs/x1e-gpu-runtime-bind.md`).  That is the PRIME/nvbe/prime* lanes' work.
- **dGPU CUDA** is out of scope: no illumos NVIDIA kernel module exists; the NVK/Vulkan path
  replaces it for the open stack.

## NPU, honestly

The X1E Gen5 carries Intel's AI Boost NPU (the Meteor/Alder-Lake-class VPU).  There is no
illumos driver for it, and no BSD reference port to crib the way i915 cribs OpenBSD or NVK
cribs Mesa.  Supporting it means a from-scratch kernel driver plus the Level-Zero/VPU userspace.
That is a research item with no near-term path; do not plan LLM work against the NPU this cycle.

## Deliverables of this lane

- Phase 2 builds the tractable wins: a davros CPU (and Vulkan-module) recipe, and
  `llama-cpp-vulkan` rows, on a taco build host, signed on floki, banked.
- A `LIXI-LLM-TEST-SHEET.md` the operator runs on lixi after BE 66 (and after the PRIME stack
  lands) to prove CPU, then iGPU Vulkan, then dGPU Vulkan/NVK, ranked by what is provable soonest.
