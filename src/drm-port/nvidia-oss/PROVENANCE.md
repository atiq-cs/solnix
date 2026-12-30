# PROVENANCE — nvidia-oss (vendored NVIDIA open-kernel-module illumos port)

**Driver-port pattern: `vendor-open-kernel-module`** — the third reusable
solnix driver-port pattern, alongside the NetBSD-drm2 cribs (`netbsd-ref/`,
where solnix *rewrites* the shim against illumos) and the Mesa ICDs (userspace
GPU drivers). This pattern is distinct: the upstream already ships a working
illumos kernel-interface layer, so solnix **vendors the tree verbatim** and adds
only an off-hardware compile gate + license-gated packaging in NEW files —
nothing upstream is edited. Use it whenever an upstream driver already has an
illumos port we want to track at a pin.

This directory is a **verbatim vendor** of the illumos port of NVIDIA's
open-gpu-kernel-modules, less one file. No upstream file is edited; any solnix
glue lives in NEW files alongside this tree (`build.nix`, `build-objs-gate.sh`,
`build-objs-negctl.sh`, `LICENSE-AUDIT.md`, and this file). The one file left
out is `kernel-open/nvidia-uvm/uvm_common.c`, NVIDIA's only GPL-2.0-only
source; solnix's clean-room MIT `kernel-illumos/nvidia-uvm/uvm_common_mit.c`
replaces it (see "License posture" below).

## Upstream

| field | value |
| --- | --- |
| upstream URL | https://github.com/nwilkens/open-gpu-kernel-modules |
| branch | `illumos` |
| commit (pin) | `822ece714e0a118e1861bdbdacae81dcbeac4f2a` (short `822ece7`) |
| commit subject | "Merge pull request #2 from nwilkens/illumos-console" (tip of `illumos`, merging `illumos-console` 886521c) |
| commit date | 2026-10-26 22:05:27 -0400 (the 10 commits since the previous pin 8da2326 date from 2026-10-22 to 2026-10-26) |
| author | Nick Wilkens &lt;nick.wilkens@mnxsolutions.com&gt; (MNX Solutions) |
| NVIDIA driver version | **615.71.09** (`version.mk`: `NVIDIA_VERSION = 615.71.09`) |
| license | **MIT** (see `COPYING`; "Except where noted otherwise, the individual files within this package are licensed as MIT") |
| clone date | 2026-11-23 (previous pin 8da2326, cloned 2026-10-11) |
| vendored by | `git archive --format=tar 822ece7 | tar -x` (clean export, no `.git`, no working-tree edits) |
| file count | 4170 files at the pin (8da2326 had 4164; +6: nv-console-range.h, tests/console/{Makefile,scanout_range_test.c,vis_user_ioctl_test.c}, tests/pci/{check_handle_cache.py,test_check_handle_cache.py}), verbatim, less `src/` (fetched, src-FETCH.md), `nouveau/nouveau_firmware_layout.ods` and `kernel-open/nvidia-uvm/uvm_common.c` (removed; GPL-2.0-only); every vendored file cmp-identical to `git archive 822ece7`, and the pre-update tree was cmp-identical to 8da2326 |

Fork lineage: this is MNX Solutions' / Nick Wilkens' illumos port of NVIDIA's
upstream `NVIDIA/open-gpu-kernel-modules` (the open-source GPU kernel modules,
NVIDIA version 615.71.09). The illumos interface layer (`kernel-illumos/`) is
MNX's work; the OS-agnostic Resource Manager (`src/`) and shared OS-neutral
sources (`kernel-open/`) are NVIDIA's upstream MIT source.

## Hardware scope — IMPORTANT

**Turing+ only.** This driver is the GSP-firmware generation of NVIDIA's open
kernel modules: it supports Turing (TU1xx), Ampere, Ada, Hopper, Blackwell and
later GPUs, which carry the GSP (GPU System Processor) that runs the signed
firmware the open modules depend on. It does **NOT** cover Pascal or earlier,
and in particular **does NOT cover the X1 dGPU** (pre-Turing). The X1 remains
out of scope for this port.

No GPU firmware blob is bundled. `src/` is NVIDIA's redistributable MIT RM
source; `nv-kernel.o` is *built from* that source (not a shipped blob).

## Tree layout (preserved verbatim)

    COPYING                top-level MIT license (+ the "linked into a Linux
                           module" GPL note, which does not apply to the
                           illumos build — see LICENSE-AUDIT.md)
    README.md              upstream README (supported-GPU table drives the
                           PCI aliases)
    Makefile               top-level build (dispatches to kernel-illumos/ on
                           TARGET_OS=SunOS)
    utils.mk  version.mk   shared build machinery; version.mk pins 615.71.09
    kernel-illumos/        THE illumos interface layer (MNX glue) — 51 .c +
                           headers, ~31k lines. The porting surface.
      Makefile             builds nvidia / nvidia_modeset / nvidia_i2c /
                           nvidia_uvm .kmod; the `objs:` target (line 267)
                           compiles every glue .o with NO nv-kernel.o link —
                           this is the off-hardware compile gate
      nvidia/              core nvidia driver glue (ddi/pci/intr/mem/mmap/...)
      nvidia-modeset/      nvkms illumos glue
      nvidia-i2c/          GPU I2C controller glue
      nvidia-uvm/          UVM illumos glue + lkpi/ linux-KPI shadow headers
      common/inc/          nv-illumos-kpi.h, nv-illumos-pci-dev.h, ...
    kernel-open/           NVIDIA's OS-neutral kernel-open sources (UVM shared
                           sources + nv_uvm_interface.c); the illumos UVM
                           build compiles a subset of these
    src/                   NVIDIA Resource Manager (OS-agnostic, ~2.1M lines) —
                           compiled to nv-kernel.o / nv-modeset-kernel.o for the
                           final .kmod link (NOT needed by the compile gate).
                           *** NOT vendored here: 107 MB, mostly generated
                           GSP-firmware-as-C; fetched as a pinned FOD at commit
                           822ece7 — see src-FETCH.md. .gitignore excludes it so
                           the repo stays lean (we cut .git 79M->15M). ***
    nouveau/               (unused by the illumos build)
    nv-compiler.sh         upstream helper

## Reproduce

    git clone https://github.com/nwilkens/open-gpu-kernel-modules /tmp/nwilkens-nv
    cd /tmp/nwilkens-nv && git checkout 822ece7
    git archive --format=tar 822ece7 | tar -x -C src/drm-port/nvidia-oss
    unlink src/drm-port/nvidia-oss/kernel-open/nvidia-uvm/uvm_common.c

## Upstream delta since 8da2326, and the solnix patches on top (2026-11-23, nvu1)

The 10 commits 8da2326..822ece7 (5242335, 48d8426, 024ee24, 005c059 and 9bedae1 by neirac, the rest by Nick
Wilkens; all on his `illumos` branch), against what solnix carries:

| his commit | what | against solnix |
| --- | --- | --- |
| 5242335 | PCI config by BDF during GPU attach (BDF-only handle via pci_cfgacc, promoted when the node attaches) | replaces the nvidia_pci.c half of our patch 0006; 0006 keeps the other two root walks |
| 48d8426 | skip the UVM GPU procfs file when procfs is off | the same hunk as our uvm patch 0002: dropped |
| 024ee24, 005c059, 9bedae1, 4122e09, 7566b32, 5907144 | the boot framebuffer as the illumos console (gfxp_fb VIS ioctls, scanout check, console-only open) | new; inert unless the boot framebuffer lies in this GPU's FB BAR at its base (nv_is_boot_console) |
| 03902b1 | MIT headers on his new console files | licence only |
| 886521c | TODO: pinned user memory also hangs process exit | documents what our 0007 fixes |

solnix patches still applied (`patches/`, then `../nvidia-oss-uvm-patches/` for nvidia_uvm), none of which he
carries: 0001 nvidia_modeset refuses to load before RM init, 0002-0005 the coarse RTD3 series (power-off on idle,
cold attach + Resizable BAR restore, no hold-off, the rm_up kstat), 0006 no root walk in attach (now
os_is_nvswitch_present() and the cold-attach lookup only: nvidia_os_platform.c:264 at 822ece7 still walks from
the root under nv_global_lock, the nvf1 deadlock), 0007 revoke a user pin on unmap, and uvm 0003 (build
uvm_common_mit.c in place of the GPL uvm_common.c).  0001-0005 and 0007 apply to 822ece7 unchanged.


## License posture (per module)

Full audit in `LICENSE-AUDIT.md`. Summary:

- The illumos **glue** (`kernel-illumos/`) is MIT/permissive: **0 GPL, 0 CDDL**.
- `COPYING` is **dual MIT/GPLv2**: individual files MIT "except where noted",
  but "when linked together to form a kernel module, the resulting module is
  dual licensed as MIT/GPLv2". That sentence is about Linux kernel modules;
  the illumos modules link no GPL code, so solnix takes the MIT side.
- `src/` (Resource Manager) is **MIT**; `nv-kernel.o` is built from it, no blob.
- **0 GPL files** in the vendored tree. The pinned upstream has exactly one
  GPL-2.0-only file, `kernel-open/nvidia-uvm/uvm_common.c` (NVIDIA's own:
  UVM's module parameters, the errno and NV_STATUS conversions, a spin-loop
  helper, the UUID string, assert hooks), used only by `nvidia_uvm`. solnix
  removed it from this tree and does not build it: the clean-room MIT
  `kernel-illumos/nvidia-uvm/uvm_common_mit.c`, written from the MIT
  `uvm_common.h` interface and its MIT callers only (its process is in
  `kernel-illumos/nvidia-uvm/CLEAN-ROOM.md`), takes its place. The module
  build, which starts from the pinned upstream archive, deletes the GPL file
  from its copy and fails if any UVM source in it carries a GPL notice.

| built module | source | effective license |
| --- | --- | --- |
| `nvidia`, `nvidia_modeset`, `nvidia_i2c` | glue (MIT) + RM (MIT) | **MIT** |
| `nvidia_uvm` | glue (MIT) + UVM (MIT) + `uvm_common_mit.c` (MIT) | **MIT** |

`pkgs/illumos/nvidia-oss.nix` builds them as:

| attribute | modules | `meta.license` | compile gate |
| --- | --- | --- | --- |
| **`nvidia-oss`** | nvidia + nvidia_modeset + nvidia_i2c | `lib.licenses.mit` | `gate-mit` |
| **`nvidia-oss-cuda`** | adds `nvidia_uvm` | `lib.licenses.mit` | `gate-uvm` |

`nvidia_uvm` stays off by default as a hardware feature
(`hardware.graphics.nvidia.uvm`), not as a licence gate.

## Compile gate (off-hardware) and the header delta

The gate (`kernel-illumos/gate.mk` + `build-objs-gate.sh` +
`build-objs-negctl.sh`) runs `gmake -f gate.mk <goal> ILLUMOS_SRC=<tree>` on an
illumos host: it compiles every glue `.c` to `.o` via the upstream `objs:`
machinery -- NO `nv-kernel.o`, NO RM link, NO GPU. Needs gcc, GNU binutils
(`gld`/`gobjcopy`), and an illumos-gate SOURCE tree for `ILLUMOS_SRC`
(`-I usr/src/uts/{i86pc,intel,common}`); `ctfconvert` is only for the `.kmod`
link, not the gate.

**EC2 result (2026-10-11, OpenIndiana, gcc 14.3.0, GNU ld 2.46.1,
`ILLUMOS_SRC` = illumos-gate master):**

- `gate-mit` (MIT: nvidia + modeset + i2c) -- **34/34 objects CLEAN, 0 errors.**
- `gate-uvm` (nvidia_uvm, then with the GPLv2 `uvm_common.c`) -- 130 objects, **1 file fails**:
  `kernel-illumos/nvidia-uvm/uvm_illumos_stack.c`.
- Negative control (both goals): breaking a header include makes the gate FAIL
  as required (non-vacuous).

**2026-11-21 (OpenIndiana gcc 14.3.0, `ILLUMOS_SRC` = kernelNdSrcPatched):**
`gate-uvm` compiles all 131 objects with `uvm_common_mit.o` in place of
`uvm_common.o`, 0 errors; `gate-mit` 34/34; the gate-uvm negative control
fails as required. `nvidia-oss-cuda-modules` links all four modules with
unresolved = 0 against kernelNd, and `--check` rebuilds it bit for bit.

### Header delta (gate-uvm's one gap -- a header reconciliation, not a port bug)

`uvm_illumos_stack.c` line 38 declares `#pragma weak thread_splitstack` and uses
the bare symbol (lines 48/73/127). `#pragma weak` needs a prior C declaration
for gcc to bind the identifier; the port relies on a sys header providing
`thread_splitstack()` (the joyent/OI illumos the port was built against declares
it). **Our illumos-gate master has no `thread_splitstack`** -- not in
`usr/src/uts/common/sys/*.h`, not in the running kernel symbols. The port even
handles a kernel lacking the symbol at runtime (`if (thread_splitstack == NULL)
...`), but still needs the declaration to compile. The fix is a single `extern`
prototype in a solnix UVM glue header (not a change to any upstream file);
runtime resolution of the weak symbol is a separate question for a gate tree
that actually ships `thread_splitstack`. This is the measured "needs this one
header reconciled" deliverable, not a hand-patch of 51 files.
