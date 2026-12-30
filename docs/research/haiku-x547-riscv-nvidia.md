# What solnix can take from X547's Haiku RISC-V and NVIDIA work

Researched 2026-12-03 from public sources only.  Nothing was run on the hardware it describes.

## Summary

X547 (commit name X512) keeps two branches. One ports Haiku to the Milk-V Titan, a RISC-V board.
The other ports NVIDIA's open GPU kernel modules to Haiku. Little of the code transfers to
solnix. That's mostly because X547's work fills gaps we don't have. Our NVIDIA port, MNX's
illumos layer at 615.71.09, is larger and more complete than nvidia-haiku's OS layer. NVIDIA's
own tree already supports riscv64, so X547 added nothing there. His fork of open-gpu-kernel-modules
is four small commits: a `__HAIKU__` define, version strings, Makefile flags, and a log newline.

What does transfer is three RISC-V hardware lessons and three designs.  The lessons:

- A GPU doorbell or PUT store must stay a plain store, because an AMO to a PCIe BAR faults on at
  least one RISC-V SoC.
- A userspace doorbell needs `fence iorw,iorw`.
- A hart that doesn't keep its i-cache coherent needs `fence.i` plus a remote fence on every
  change to an executable mapping.

The designs:

- The "indirect framebuffer": the GPU's copy engine moves damaged rectangles from cached system
  RAM into VRAM, and nothing touches VRAM through BAR1.
- NVK running on NVIDIA's own resource manager instead of nouveau.
- An MIT DesignWare PCIe host driver.

None of this gives us CUDA, since X547 runs none.  The one change worth making soon is to put
NVIDIA's copy engine and damage-only copies into the PRIME blit, which costs us 13.2 ms per 4K
frame.

## Sources

| repo | branch / tag | tip | what it is |
|---|---|---|---|
| github.com/X547/haiku | riscv-milkv-titan | 0ce920e245 | Haiku plus 26 commits (14 X512, 12 Ilya Chugin) over haiku master at merge-base 7e0eaedb03 |
| github.com/X547/nvidia-haiku | indirect-framebuffer | 5da5c49 | 42 commits, its own repo; MIT ("Copyright (c) 2025 X512") unless a file says otherwise |
| github.com/X547/open-gpu-kernel-modules | 570.86.16-haiku | 2badeb8 | NVIDIA 570.86.16 (81fe4fb) plus 4 commits |
| github.com/X547/mesa | nvrm-event-sync-r5 | 02864c5d3 | Mesa 26.3.0 (0a6fa60ab) plus 50 X512 commits: NVK on NVIDIA's resource manager |
| github.com/NVIDIA/open-gpu-kernel-modules | 570.86.16, 615.71.09 | | the upstream base and our pin's base |

Nothing in these trees or their commit logs says it derives from disassembling or decompiling
NVIDIA's proprietary driver.  The NVDEC decoder in nvidia-haiku, imported from air/OS, cites
NVIDIA's `nvdec_drv.h` as Mesa carries it, NVIDIA's open class headers, and byte-for-byte
comparison with ffmpeg.

## The two boards

| | Milk-V Titan | our Milk-V K3 board (SpacemiT K3 Pico ITX) |
|---|---|---|
| SoC | UltraRISC UR-DP1000: 8 UR-CP100 cores, RV64GCBH, RVA22 | SpacemiT K3: 8 X100 cores (rv64imafdcvh) and 8 A100 cores (rv64imafdcv), RVA23 |
| boot | UEFI, with a devicetree and ACPI (SPCR, MADT) | SPI-NOR U-Boot `booti` with the vendor devicetree |
| interrupts | PLIC (`ultrarisc,dp1000-plic`), with a claim erratum | AIA: APLIC plus a per-hart IMSIC |
| PCIe | one DesignWare root complex, a Gen4 x16 slot and an M.2 x4 | five DesignWare root complexes (`spacemit,k1-pcie`), Gen3, x4, x2, x2, x1 and x1, four enabled, each with a 4 GiB 64-bit prefetchable window |
| MSI | DesignWare's own MSI block | `msi-parent` is the IMSIC |
| IOMMU | none in use | `spacemit,k3-iommu`, disabled in the vendor tree, though the root complexes carry an `iommu-map` to it |
| DMA coherency | coherent; NVIDIA's RM assumes this by default | the `soc` bus is `dma-noncoherent`, and the PCIe nodes don't override it |
| page attributes | Haiku's riscv64 page tables have no PBMT field | the cores list Svpbmt, Zicbom, Zicboz, Svinval and Svnapot; our page tables don't use PBMT yet |

The boards differ in exactly the places a GPU needs: interrupt delivery, MSI routing, and DMA
coherency.  The Titan lets NVIDIA's RM assume coherent DMA.  A GPU behind our board's
`dma-noncoherent` bus would need RM told the chipset isn't I/O-coherent, plus Svpbmt attributes
or cache maintenance on every DMA buffer.  No code of X547's addresses that, because his board
doesn't need it.  This is inferred from the devicetree and not measured.  We also don't yet know
which root complex reaches an open slot on our board, or how many lanes it has.

## Candidates, ranked

| # | candidate | where (repo @ commit, path) | license | our target | take as | effort | goal |
|---|---|---|---|---|---|---|---|
| 1 | Do the PRIME and present blit on the GPU copy engine, in strips of up to 256 lines, pipelined, and copy only the damaged rectangles; hold the GPU out of its idle P-state while copying | nvidia-haiku @ 7664aba accelerant/IndirectFramebuffer.cpp; 3052e12 NvRmDemos/NvChannel.cpp; 6e1e0b8 NvRmDemos/NvRmUploadBench.cpp | MIT | Mesa's WSI PRIME path on NVK | idea; NVK already emits the copy class in nvk_cmd_copy.c | M | GPU display |
| 2 | Keep GPU doorbell and PUT writes plain stores, never AMOs, on RISC-V; check the compiler output | nvidia-haiku @ 90a0989 (commit message) | MIT | a future riscv64 build of src/drm-port/nvidia-oss | idea plus a build check | S | RISC-V GPU |
| 3 | `fence iorw,iorw` before a userspace doorbell on RISC-V | nvidia-haiku @ 76e6c42 NvRmDemos/NvChannel.cpp | MIT | any riscv64 userspace that rings a GPU doorbell | adapt (4 lines) | S | RISC-V GPU |
| 4 | Strict i-cache maintenance on every change to an executable mapping, with kernel-map flushes sent to every hart | haiku @ 977a048820 src/system/kernel/arch/riscv64/RISCV64VMTranslationMap.cpp | MIT | src/riscv/uts (hat_riscv.c, as.c, uproc.c) | idea | S | RISC-V |
| 5 | DesignWare PCIe host driver: config cycles through the DBI and an outbound ATU window, the `ranges` parser, only device 0 behind the root port, and MSI status acked before the handler runs | haiku @ 0ce920e245 src/add-ons/kernel/busses/pci/designware/ (about 1,000 lines) | MIT | src/riscv/uts/k3pcie.c | adapt the config and ATU logic; the MSI block doesn't apply, since our board uses the IMSIC | M for the driver, L with the illumos nexus and PHY | RISC-V |
| 6 | NVK over NVIDIA's resource manager: NVK without nouveau, over the same ioctls our nvidia-oss port serves | X547/mesa @ 02864c5d3 src/nouveau/vulkan/nvkmd/nvrm/ (about 4,300 lines) | MIT, but three files have no header | the nvidia-open boot environment | watch; port it if it goes upstream | L | GPU compute and display |
| 7 | A test that a device mapping survives fork() unshared | nvidia-haiku @ 73d7eb2 nvidia_gsp/nvidia/BaseDevice.cpp | MIT | src/drm-port/nvidia-oss/kernel-illumos/nvidia/nvidia_mmap.c | idea for a test | S | GPU |
| 8 | The UR-CP100 PLIC claim erratum and per-CPU routing | haiku @ 0256ead749 src/system/kernel/arch/riscv64/arch_int.cpp | MIT | src/riscv/uts/plic.c, only for UltraRISC boards | idea | - | RISC-V, other boards |
| 9 | The RISC-V boot hart from the UEFI boot protocol, and an SPCR console | haiku @ f9f2d200b0, 4b362c1fe8 | MIT | a future UEFI boot path | idea | - | RISC-V, UEFI boards |

Not taken:

- **X547's "fix riscv64 build" commit (2badeb8).**  It comments out NVIDIA's riscv64 `-march`,
  `-mabi` and `-mcmodel` flags so that Haiku's defaults apply.  NVIDIA's own flags (rv64imac,
  lp64, medany, `-mno-relax`, `-fno-pic`) already match our K3 payload build.  They don't match
  build-unix.sh, which uses lp64d, and riscv64 binutils 2.46 won't merge lp64 objects with lp64d
  ones in `ld -r`.  So we'd pick one ABI for the kernel ourselves; X547's change doesn't help.
- **nvidia-haiku's OS layer.**  It's about 4,000 lines, 355 of its interface functions panic as
  unimplemented, and it has no UVM.  Ours covers more in every area.
- **The app_server half of the indirect framebuffer** (haiku ae133da010).  That's Haiku's
  accelerant API.  We drive display through DRM/KMS and a Wayland compositor.
- **The GSP firmware files in nvidia-haiku.**  We package our own.

## RISC-V

**What X547 did.**  He did no SoC bring-up in our sense, since Haiku already booted riscv64 under
UEFI.  The 26 commits are fixes found on real silicon:

- **Boot:** UEFI loader fixes, the boot hart from the UEFI RISC-V boot protocol, an ACPI SPCR
  console, and a rounding fix to the 8250 baud divisor.  Our asy_nsuart.c already rounds the
  same way.
- **Interrupts:** UR-DP1000 PLIC support.  The UR-CP100 needs every other source masked around
  the claim.  None of this applies to an APLIC/IMSIC board.
- **PCIe:** Haiku's DesignWare driver (MIT, from 2022, first written for the SiFive FU740) gained
  the UltraRISC compatibles and a few fixes: phantom devices on bus 1, MSI acked before the
  handler, MSI controllers per PCI domain, and bus renumbering off x86.
- **MMU and caches:** Ilya Chugin fixed stale remote TLB entries after software updates of the
  accessed and dirty bits, a PTE update race, and i-cache coherency.  His commit message says the
  UR-CP100 does "not automatically maintain i-cache on store and needs strict explicit i-cache
  flushing".
- **Misaligned access:** byte-wise loads in the FDT, ACPI and FAT parsers.  Our fdt.c already
  reads bytes one at a time.
- **No IOMMU, no Svpbmt, no cache maintenance for DMA.**  Haiku maps GPU BARs with plain page
  attributes and relies on the platform's PMAs to mark the PCIe window as I/O.

**What maps onto our port:**

1. **Audit i-cache maintenance (small).**  We issue `fence.i` and an SBI remote fence only when
   ld.so maps a shared object, and when krtld patches code (docs/design-riscv-port.md, R-P28.1).
   We don't on mprotect to PROT_EXEC, on copy-on-write of executable pages, or on page-in of text.
   RISC-V lets any hart have a non-coherent i-cache, so this is right for every board, not only
   UltraRISC.
2. **Use the DesignWare driver as a second reference (medium to large).**  Put it beside the
   FreeBSD `pci_dw.c` that docs/riscv-jupiter-driver-plan.md names.  Its config-window and
   `ranges` logic maps onto k3pcie.c.  Its MSI block doesn't.  The two hard parts are untouched:
   our board's PCIe PHY setup and the illumos PCI nexus glue.
3. **Avoid two DesignWare traps (small).**  Ack the MSI status before dispatching, and expect only
   device 0 behind the root port.

**What it doesn't change.**  Before any GPU can run on solnix riscv64, we need genunix, the DDI
framework, PCIe, and loadable kernel modules.  Today the riscv64 kernel is a single static image.
Only two of its drivers use DDI calls.  Its relocation engine refuses the PC-relative and CALL
relocations that NVIDIA's riscv64 flags produce.  NVIDIA's illumos layer calls about 100 distinct
DDI, PCI and devmap functions plus kernel VM internals.  X547's branch doesn't help with any of
that.

## NVIDIA

### The kernel port

nvidia-haiku has the same shape as MNX's illumos port.  NVIDIA's own Makefiles build the
OS-agnostic resource manager and NVKMS objects, with a few flag changes.  Those objects link into
Haiku kernel add-ons that implement NVIDIA's `os_*` and `nv_*` interface.  It supports Turing and
newer GPUs only (GSP firmware), at 570.86.16, without nvidia-uvm.  Ours is at 615.71.09, with UVM,
NVSwitch, caps, i2c, crypto and runtime power management.  Ours is ahead in every area.

**riscv64 support is already in NVIDIA's tree.**  The 570 and 615 releases both carry
`NVCPU_RISCV64` and `fence iorw,iorw` before display-channel and push-buffer kickoff.  They have
a write-combined page protection for riscv64, and an I/O-coherent chipset entry for the SiFive
FU740 and PLDA XpressRich hosts.  Their Makefiles have riscv64 compiler flags.  NVIDIA's README
lists only x86_64 and aarch64 as supported targets.  But X547 built and ran these paths on real
RISC-V silicon against an Ampere-class card (his tests name an RTX A2000).  That's the useful
fact: NVIDIA's resource manager and modesetting code run on a RISC-V host.

**What our port would need for riscv64.**  None of it comes from X547:

- **Our illumos layer's x86 assumptions.**  nvidia_dma.c assumes PCI bus addresses equal CPU
  physical addresses, and its DMA cache-invalidate and flush hooks are empty because "x86 DMA is
  cache coherent".  nvidia_os.c uses `sfence`.  The UVM shim treats acquire and release as
  compiler-only barriers because x86 is TSO, which is wrong on RISC-V.  `cpu_relax` is `pause`,
  and the Makefile names amd64 and i86pc.
- **A non-coherent PCIe path, if our board has one.**  RM's chipset table would need the host
  bridge marked non-coherent, and the DMA hooks would need real cache maintenance.  NVIDIA's Linux
  code does that only for aarch64, so as far as I can tell non-coherent riscv64 is untested
  anywhere.  This is new work and the hardest part.
- **An ABI choice.**  The kernel builds lp64 or lp64d; see "Not taken" above.

**About the AMO fault.**  NVKMS writes the display channel's PUT with a relaxed
`__atomic_store_n`.  X547 found that GCC 13.2 compiled it to `amoswap`, and the UR-DP1000's PCIe
faults on an AMO to a BAR.  He requires GCC 13.3 or later.  I checked riscv64 GCC 15.3: relaxed
and sequentially consistent stores compile to a plain `sw`, the latter with a `fence rw,w` before
it.  Only read-modify-write atomics emit AMOs.  A riscv64 NVIDIA build should fail if the
disassembly of any function that writes a BAR contains an AMO.

### Display without Linux DRM

Haiku has no DRM.  The accelerant calls NVKMS directly through `/dev/nvidia-modeset`, which is what
nvidia-drm does on Linux.  We already have that path through nvidia-drm over our OpenBSD-derived
DRM layer.

**What the indirect framebuffer is, and why.**  Normally Haiku's app_server draws straight into
the scanout buffer through a CPU mapping of VRAM.  With the indirect framebuffer it works like
this instead:

- The accelerant hands app_server a write buffer in cached system RAM.
- On each present, the GPU's copy engine copies only the damaged rectangles into one of three
  VRAM scanout buffers, and the accelerant then flips to that buffer.
- Screen reads go the other way, into a read buffer in system RAM.
- The copies are pipelined and split into strips of at most 256 lines.  At the GPU's idle clocks,
  one large rectangle copies several times slower than overlapping strips.
- The present spins up to 200 us, then sleeps until the completion interrupt.
- A hardware cursor is required, since nothing draws into scanout any more.

The reason is that CPU access to VRAM through BAR1 is slow, reads especially.  It's slower still
on a RISC-V host without write-combining.  The copy engine reading cached RAM over PCIe is fast,
and the CPU only ever touches cached memory.

**For our PRIME cost, the idea applies.**  On an A10G, we measured Mesa's WSI PRIME blit (tiled
VRAM to linear host memory) at 13.2 ms per 4K frame.  The same copy into VRAM took 0.26 ms, and a
plain VRAM-to-host copy took 6.9 ms at the card's PCIe link rate.  X547's code points at three
changes, which can be tried in this order:

1. **Copy only the damage.**  Mesa copies the whole image every frame, while a desktop frame
   usually changes a small part of the screen.  This is the largest win, and it's a change to
   Mesa's WSI that we would write.
2. **Copy in pipelined strips on the copy engine.**  NVK already has the copy class.
3. **Keep the clocks up while copying.**  X547 measured the copy engine "several times slower" in
   the GPU's lowest P-state.

Rerun the A10G measurement with changes 2 and 3 to see how close the blit gets to the 6.9 ms
link floor.

**For hybrid laptop display, it doesn't apply directly.**  The open problem there is ownership.
In hybrid mode the dGPU owns one external output and the iGPU owns the panel, and nouveau's
modesetting hasn't run on illumos yet.  Once it does, the same design is the way to show a
compositor's surface on the dGPU's output: copy the damage into a triple-buffered dGPU scanout
buffer with the dGPU's copy engine, instead of with the CPU.

### Userspace

- **Vulkan:** NVK over NVIDIA's resource manager (candidate 6).  It's Mesa 26.3.0 plus an `nvkmd`
  backend that covers device enumeration, channels, semaphores via NVIDIA events, dma-buf import
  and export through RM's export-object-to-fd controls, sparse binding, and host-memory import.
  A later commit builds it on Linux against nvidia.ko.  So NVK isn't tied to nouveau, though only
  out of tree.  It targets the 570.86.16 ioctl ABI; ours is 615.71.09, and the escape headers
  differ.  It needs Rust for NAK, and X547 doesn't build it on riscv64 yet.
- **GL:** Zink on that NVK, which matches what we already run on nouveau's NVK.
- **Compute:** Vulkan compute, plus hand-built compute launches of NVK-compiled shaders without
  Vulkan.  A 4K NV12-to-RGB pass takes 0.18 ms VRAM to VRAM, and 2.5 ms into system memory, on an
  RTX A2000.
- **CUDA:** none.  There's no libcuda, no UVM, and OpenCL is disabled.  CUDA on solnix stays
  NVIDIA's closed userspace in an lx zone (docs/nvidia-compute-zone.md), or GGML_VULKAN on NVK.

On our nvidia-open boot environment, NVK over RM would give a free Vulkan driver on NVIDIA's own
kernel stack.  That's a second free path beside nouveau, useful where nouveau's power management
or display support lags.  I wouldn't start the port yet.  It's an out-of-tree fork at a different
RM version, and the nouveau default works.  Revisit it if it goes upstream, or if the nouveau
power-management and display work stalls.

### Our other open items

- **nvidia_uvm when a boot environment binds the GPU at boot:** nothing here, since nvidia-haiku
  has no UVM module.
- **Native CUDA:** nothing here.

## Licenses

- The Haiku files above carry MIT headers.  nvidia-haiku is MIT, except NVDEC (air/OS, MIT, with
  one BSD-3 WebM table) and NVIDIA's firmware files.
- X547's Mesa files are MIT through Mesa.  nvRmApi.c, nvRmSemSurf.c and nv-haiku.h have no header
  at all.  Copying those needs X547's confirmation; until then they're an idea only.
- Nothing ranked involves GPL code.

## Not checked

- Nothing ran on a Titan, on our board, or on a GPU.  This doc rests on source, commit messages,
  and one compile-only GCC check.
- Our board's PCIe coherency, and which root complex reaches an open slot, come from the
  devicetree, not from a measurement.  One `lspci -vv` under the vendor Linux would settle both.
- The strip-split speedup is X547's claim, not something we've benchmarked.
