# N1 STATUS: nouveau compiles against the solnix drm core

## N5, coarse runtime power-off, on an EC2 g5.2xlarge (gpu4, 2026-11-27)

- What it does (port/nouveau_illumos.c, nouveau.conf runpm=1): once no file, devmap mapping or extra drm
  reference has held the GPU for 5 s (Linux nouveau's autosuspend delay), a taskq runs the same detach as
  modunload (nouveau_obsd_detach: GSP-RM shuts down; then the drm child) and puts the GPU in PCI D3hot; the next open
  of card0 or renderD128 brings it back to D0 and attaches again.  kstat nouveau:0:gsp:managed reads 0 while it
  is off; nouveau:0:pm {d3, offs, ons} counts the cycles.  D3hot only when PMCSR No_Soft_Reset reads 1 (the
  function keeps its BARs and Resizable BAR sizes); otherwise it stays in D0 and that is logged once.  The root
  port's _PR3 power resource is not touched: cutting the slot needs the _ON, link wait and BAR/ReBAR restore of
  nvidia-oss patches 0002/0003, which the A10G can't test (no _PR3).
- A10G (PMCSR 0x0008 in D0, 0x000b while off): 3 x 8 open/BO/close cycles with no modunload, gsp:managed 1 open
  and 0 after each, ::memstat Kernel flat after cycle 1 (3267-3271, 3271-3272, 3595-3596 MB), no xa_empty or
  xapl warning.  A process holding only VRAM mappings (its drm fd closed) kept the GPU attached for all 16 s, and
  modunload was refused meanwhile; the power-off came 4-6 s after it exited.  llama-bench (Llama 2 7B, tg128
  72.8 then 73.4 t/s) and llama-server (Llama 3.1 8B) each ran across a forced power-off and reattach.
- Each detach still logs `drm_dev_unplug: stub` (the unmap of user mappings OpenBSD leaves out); the detach
  never runs under a mapping, so nothing depends on it.
- Before the first open (gpu7, 2026-11-30): with runpm the DDI attach parks the GPU in D3hot as well, and
  nouveau.conf's ddi-forceattach runs that attach 2 s after the kernel banner (9 s, at devfsadm, without it) and
  stops the auto-unload sweep (`modunload -i 0`) from detaching nouveau, which left a parked GPU in D0 with no
  driver.  A10G: PMCSR 0x000b from boot, then the first open, N5's power-off, vulkaninfo, vkadd and the 8-cycle
  gate as above; with runpm=0 it boots in D0 (0x0008).

## Stage 2: cold attach to a slot tzmon cut at boot (nvpr3, 2026-12-12)

The lixi root cause (docs/nvamp1-lixi-tzmon-boot-attach-root-cause.md): tzmon cuts the dGPU's slot and offlines its
node about 2 s after the banner, before nouveau's forceattach binds, and an offline node never attaches, so nouveau
never ran.  The pr3=1 path above only recovers a slot nouveau ITSELF cut (from its own attach or N5); it cannot
reach a tzmon boot cut.  nvidia survives the identical cut with a deliberate cold attach (nvidia-oss patch 0003,
nv_cold_poweron): a pseudo node gives a root-only minor whose open walks for the offline node, evaluates _PR3 _ON,
restores the BARs and onlines the node.  nouveau had no such path.

This adds it, mirroring 0003 (not a new mechanism):
- The shared helper (src/drm-port/dgpu-pr3) gains dgpu_pr3_cold_on (the _ON + link wait + vendor-id poll +
  dgpu_restore_bars with NO saved config image + D0 check, 0003's nv_cold_poweron power-on half) and
  dgpu_pr3_cold_attach (the device-tree walk for the offline driver-bound NVIDIA display node + ndi_devi_online,
  parameterised by driver name).  The warm dgpu_pr3_on is unchanged.  nvidia keeps its own nv_cold_poweron.
- nouveau.conf declares a pseudo node (name="nouveau" parent="pseudo"), so nouveau's attach runs even when the GPU
  node is offline, and creates the root-only nouveau-poweron minor.  The GPU still binds through nvidia.aliases.
- The open of /devices/pseudo/nouveau@0:nouveau-poweron (nouveau_il_cold_poweron, root only) runs
  dgpu_pr3_cold_attach("nouveau"): power the slot on, restore and verify the BARs, online the GPU node so nouveau's
  GPU attach runs and (pr3=1) parks it back to D3cold until the first card/renderD open.
- Safety: idempotent (re-open finds nothing offline); every post-_ON failure cuts the slot back to D3cold (no
  half-powered GPU, the state that forced lixi's cold power-drains); never automatic (the open is a deliberate step,
  so tzmon's boot cut stands until a service opens the minor).

Built and gate-green on a banjo x86 builder (2026-12-12, bootstrap->builder from the Sept x86 base restored from the
public HTTPS bank): pkgs.solnix.nouveau-driver out xk7zgfkai2by4dc6vk8g84whcwm0dci3, module sha256
cdd80686cc92e31b369a02552024782c205fcb454c6378ca9619e638f9a1075f, 872 objects, nouveau 758/758 compile, undefined=262
unresolved-vs-proto=0 unresolved-vs-kernel-nd=0, non-interface globals=0, collisions=0/42264, both negative controls
FAIL as required, SIMD gate PASS; nix-store --realise --check reproduced the same out.  The actual _ON slot power-on
cannot be tested off lixi (EC2 root ports have no _PR3); it is gated to a future supervised lixi attempt per
docs/lixi-nvk-first-frame.md.  The nix-config BE must keep tzmon's boot cut (no solnix-dgpu-off=0) and open the
poweron minor as a deliberate step (mirroring site/solnix-nvidia for rtd3).

## N1c, gate runs 1-3 (nvk3, 2026-11-19): links cleanly

Measured on nvk3-b1 (compass m5.4xlarge, the same toolchain and proto), `gmake -f gate.mk J=16 strict`:

```
negative control FAILS as required: 1 extra unresolved symbol, broken include rejected
nouveau gate: objects 758/758 compile (fail 0); drm core fail 0; port fail 0; undefined 216, unresolved vs kernel 0
```

The 216 undefined symbols resolve against unix and genunix, plus four in misc/acpica (AcpiGetDevices, AcpiGetHandle,
AcpiGetNextObject, acpica_get_handle), which is port/nouveau_illumos.c's `_depends_on`.  Run 3 also applies the three
drm-core patches i915-driver.nix applies after obsd-norcu and obsd-errno (idrlock, refcount, declock), so the drm core
nouveau links is the one i915 runs on.

The module (pkgs.solnix.nouveau-driver) builds from this tree with gate.mk's own tree and objs steps and passes
i915-driver.nix's checks: unresolved 0 against the gate proto and a kernel-nd, no exported global but the module
interface, no collision with the kernel's 41307 globals, the SIMD gate (10 instructions, all in drm_cache.o's
bracketed copies), and both negative controls.  It is reproducible (`nix-build --check`).

What N1c added:

| piece | how |
| --- | --- |
| the six OS-glue files | port/nouveau-glue.patch, applied in gate.mk's tree step, in OpenBSD's `#ifdef __linux__` / `#else` style: nouveau_drm.c keeps the Linux pci_driver, fops and dev_pm_ops under `__linux__` and adds nouveau_obsd_attach/detach (amdgpu_attach's shape: drm_attach_pci, then nvkm_device_pci_new and nouveau_drm_device_init); nouveau_gem.c's fault handler is a uvm pgo_fault (amdgpu_gem_fault's shape), and it and nouveau_prime.c init each BO with drm_gem_private_object_init (TTM owns the backing; OpenBSD's drm_gem_object_init adds an unused uao and refuses objects over 512 MiB); nouveau_bo.c revokes user mappings as OpenBSD's ttm_bo_unmap_virtual; nouveau_vga.c's switcheroo client ops are Linux-only, as OpenBSD's i915_switcheroo.c; nouveau_ttm.c sets the TTM bus and DMA tags, as radeon_ttm_init. nouveau_uvmm.c needed no edit: __mt_destroy is a port/ function |
| the illumos attach | port/nouveau_illumos.c, i915_illumos.c's shape: DDI attach checks for an NVIDIA display controller and makes card0/renderD128; the nouveau attach (GSP boot) runs on the first open; cdev ioctls through i915's Linux-to-OpenBSD ioctl decoder; detach runs the Linux remove path. Bound to nothing |
| to_pci_dev | the drm softc drm_attach_pci made is nouveau's struct device; its drm_device holds the pci_dev |
| interrupts | request_irq/free_irq on obsd-compat's pci_intr_*: MSI where the node offers it, else the fixed line (the A10G); kstat nouveau:<inst>:intr counts them |
| coherent DMA | dma_alloc_coherent on ddi_dma_mem_alloc (OpenBSD's goes through bus_dma's map/mmap calls, which obsd-compat does not implement): GSP-RM's queues and radix3 table, the falcon images |
| TTM's bus_dma | port/nv_busdma.c: bus_dmamap_create/destroy/load_raw/unload and bus_dmamem_alloc/free on obsd-compat's pages, in place of the stubs in nouveau's compat copy (port/obsd-compat-busdma.patch) |
| VM_BIND region map | port/nv_maple.c, the maple tree calls on a sorted list; port/test/test_maple.c tests it (two mutations fail it) |
| software i2c | i2c_bit_add_bus over nvkm's own bit-banger (CONFIG_NOUVEAU_I2C_INTERNAL); i2c clients made with no driver, as Linux with none loaded |
| AC power | power_supply_is_system_supplied: the ACPI AC adapters' _PSR (ACPI0003) |
| orderly_poweroff, clk_get_rate | SIGPWR to init (inittab powerfail); the Tegra clock's rate |

Still not done, each its own milestone: runtime PM (N5, done 2026-11-27 above), and the fbdev console client (deliberately not set up:
the console stays on gfxp_fb).  GEM mmap landed with N3 (below).

## N3, the VM_BIND uAPI and NVK on an EC2 g5.2xlarge (nvk5, 2026-11-19)

What the kernel side needed beyond N2:

- GEM mmap: the cdev's devmap(9E) serves a BO at its map_handle (nouveau_glue_bo_map: the exact drm_vma lookup
  drm_gem_mmap does, then a pin where the BO lives and ttm_mem_io_reserve).  A VRAM BO maps its BAR1 range
  straight to the user with devmap_devmem_setup, write-combined, as nvidia-drm's nvd_devmap does (the BAR found
  by nvidia-drm/nvidia_drm_bar1.h); no kernel mapping, so the 1 GiB kernel device arena does not bound mapped
  VRAM.  GART BOs are kmapped whole and served as a gfxp umem cookie, the way i915_il_devmap serves dumb buffers;
  cached GART pages map write-back.
- The drm_sched fence pool: Linux makes it in the gpu-sched module's init, so nothing here called
  drm_sched_fence_slab_init and the first VM_BIND panicked in pool_get.  The module's _init and _fini do it now.
- PAGE_MASK: Linux's is ~(PAGE_SIZE - 1), OpenBSD's (obsd_vm.h) is PAGE_SIZE - 1.  nouveau's ten uses are
  Linux's (VM_BIND's alignment checks among them, which rejected every aligned address with EINVAL);
  transform.sed renames them to nouveau_prelude.h's LINUX_PAGE_MASK.
- DRM_NOUVEAU_NVIF: Linux serves it outside the drm ioctl table (nouveau_drm_ioctl, the variable-length NVIF
  argument), so OpenBSD's drmioctl refused it.  Mesa's winsys allocates its device object through it; the
  cdev hands that command to nouveau_abi16_ioctl.
- kstat nouveau:<inst>:gsp:managed (N5): 1 while GSP-RM runs (gsp->running) and no GSP RPC has timed out
  (the port patch of r535/rpc.c counts timeouts), read live under the attach lock.

drm_syncobj, timeline syncobjs and DRM_CAP_SYNCOBJ_TIMELINE needed nothing: the OpenBSD drm core has them and
nouveau's driver_features asks for them.

Module f5lnk83z (pr/nvk5), with mesa 26.3.1 built with -Dvulkan-drivers=nouveau -Dgallium-drivers=zink:

```
port/test/uapi_test: VERSION, CAP_SYNCOBJ_TIMELINE=1, GETPARAM, VM_INIT, CHANNEL_ALLOC gr, GEM_NEW + mmap +
  CPU check (GART and VRAM), VM_BIND, EXEC of a SEM_RELEASE push, binary and timeline syncobj waits,
  unsignalled point 2 times out (ETIME): PASS
vulkaninfo --summary: deviceName NVIDIA A10G (NVK GA102), driverName NVK, Mesa 26.3.1, conformance 1.4.3.0
port/test/vkadd (1M-element compute add, fence + timeline semaphore): PASS, 5 of 5
port/test/eglzink, GALLIUM_DRIVER=zink: GL_RENDERER zink Vulkan 1.4(NVIDIA A10G (NVK GA102) (MESA_NVK)),
  OpenGL ES 3.2, clear + readback correct: PASS
kstat nouveau:0:gsp:managed: 0 before the first open, 1 after; gone after modunload
```

No nouveau fault, error or timeout line in /var/adm/messages across the session; modunload succeeded each time.
vkcube needs a display WSI, which a headless g5 does not have.

## N2, first runs on an EC2 g5.xlarge (nvk3, 2026-11-19)

g5.2xlarge had no capacity in us-west-2a/b/c; a g5.xlarge has the same A10G (GA102, pciex10de,2237, class 0302).  The
solnix x86 image boots on it and sshd answers in about two minutes.  The module and linux-firmware's r570 set were
copied in, `add_drv nouveau` (no alias) loads and unloads it bound to nothing, and `update_drv -a -i
'"pciex10de,2237"'` binds nouveau0, which leaves the GPU alone until the first open of renderD128.

Each first open found one illumos-side bug, fixed in port/ before the next:

| open | result | cause and fix |
| --- | --- | --- |
| 1 | `fb ctor failed: -12` | alloc_page(GFP_DMA32) got a kmem page above 4 GB, which obsd-compat refused.  port/obsd-compat-dma32.patch: contig_alloc with the ceiling, applied to nouveau's private copy of the compat objects |
| 2 | GSP-RM boots (below), then `no MSI vector` | the A10G offers MSI-X and the fixed line, not MSI.  pci_enable_msi() reports the truth (port/include/linux/pci.h), so nvkm uses the fixed line |
| 3 | `gsp: one-time init failed, -12` | vmalloc_to_page() of OpenBSD's malloc-backed vmalloc is NULL.  vmalloc/vfree on registered pages (port/nv_linux.c) |
| 4 | panic in AcpiOsFree from r535_gsp_acpi_jt | ACPI_FREE(NULL): Linux's kfree ignores NULL, illumos's AcpiOsFree does not.  ACPI_FREE skips NULL; ACPICA buffers are freed with ACPI_FREE (transform.sed) |
| 5 | GSP-RM boots, DRM registers | see below |

Open 5, from /var/adm/messages:

```
drm: NVIDIA GA102 (b72000a1)
drm: gsp: RM version: 570.144
drm: bios: version 94.02.75.00.01
drm: drm: VRAM: 23028 MiB
drm: drm: GART: 536870912 MiB
drm:pid688:nouveau_accel_gr_init *ERROR* drm: failed to create kernel channel, -12
drm:pid688:nouveau_accel_ce_init *ERROR* drm: failed to create ce channel, -12
drm: drm: MM: using CPU for buffer copies
```

DRM_IOCTL_VERSION on renderD128 and card0 returns `nouveau 1.4.0`, repeatably.  `modunload` then succeeds, and a
second open after the reload boots the GSP again with the same lines.  The VBIOS came from PRAMIN or the GSP (the
A10G exposes no ROM BAR to the guest).  Two problems remain for the next N2 session: the kernel channels fail with
ENOMEM (gr and ce, so no acceleration yet; the likely path is the push buffer's TTM allocation, whose OpenBSD pool uses
bus_dma, which obsd-compat does not implement), and the fixed line logs `psm: set_irq: _SRS failed` (EC2's ACPI
routing for INTx; no interrupt has been seen to arrive yet).  The detach path logs `drm_dev_unplug: stub` and an
`!xa_empty(&drm_minors_xa)` warning from OpenBSD's drm_drv.c.

## N2, second session on an EC2 g5.2xlarge (nvk4b, 2026-11-19)

The ENOMEM was TTM, as suspected.  nouveau's push buffers are GART buffers (TTM_PL_TT); OpenBSD's TTM backs a
ttm_tt with bus_dma (ttm_sg_tt_init creates a map, ttm_pool_alloc_page calls bus_dmamem_alloc and
bus_dmamap_load_raw), and obsd-compat stubs those, so nouveau_sgdma_create_ttm returned NULL and ttm_tt_create
returned -ENOMEM.  port/nv_busdma.c implements the six calls TTM makes on obsd-compat's uvm_pglistalloc pages (so
PHYS_TO_VM_PAGE, vmap and kmap work on them), and port/obsd-compat-busdma.patch drops the stubs from nouveau's
private compat copy.  obsd-compat/ is unchanged, so i915 and nvidia-drm do not move.

Module 4qa3xljk (pr/nvk4), g5.2xlarge (g5.xlarge had no capacity in us-west-2a/b/c), three loads in a row:

```
drm: drm: MM: using COPY for buffer copies
drm: drm: selftest: gr channel 1: busy fence 0, lazy fence 0, 176 us
drm: drm: selftest: ce channel 2: busy fence 0, lazy fence 0, 2871 us
nouveau:0:intr:calls 3   nouveau:0:intr:claimed 2
```

- Channels: gr (channel 1) and ce (channel 2) are created, and nouveau uses the copy engine for buffer moves.
- GPU work: with selftest=1 in nouveau.conf, a fence on each channel completes both by polling (the GPU ran the
  push buffer and released the fence semaphore) and by sleeping (the GPU's non-stall interrupt reached nouveau's
  handler, which signalled the fence).
- Interrupts: the fixed line (IRQ 10, level, `::interrupts` shows nouveau#0 at IPL 9) delivers.  kstat
  nouveau:<inst>:intr counts handler calls and the calls nvkm claimed.  Negative control: with selftest=0 the same
  attach counts 0 and 0, so the claimed interrupts are the selftest's lazy fences.
- `psm: set_irq: _SRS failed` is harmless here: apic_acpi_irq_configure tries _SRS on the link device first
  (apic_unconditional_srs), and when EC2's firmware refuses it, falls back to the link's current _CRS IRQ
  (mp_platform_common.c), which is the line that delivered above.
- Unload: modunload succeeds after each open and the next open boots the GSP again.  The detach still logs
  `drm_dev_unplug: stub` and the `!xa_empty(&drm_minors_xa)` warning, as in the first session.
- /dev/dri: the minor names count from nouveau.conf's drm-card-base (default 0; 1 where i915 is card0), and
  share/nouveau/devlink.tab carries the type-only ddi_display:drm rule; with it added, devfsadm made
  /dev/dri/card0 and renderD128.

## N1b, gate run 5 (nvk2, 2026-11-19)

Measured on nvk2-b1 (compass m5.4xlarge, same toolchain and proto as the first run), `gmake -f gate.mk J=16`:

```
negative control FAILS as required: 1 extra unresolved symbol, broken include rejected
nouveau gate: objects 753/758 compile (fail 5); drm core fail 0; port fail 0; unresolved vs kernel 27
```

The gate now also compiles port/port-objs.txt (port/nv_linux.c, port/nv_illumos.c) with nouveau's flags and
links them in, so their bodies count against the unresolved list.  All the shims live under
src/drm-port/nouveau/port/, not obsd-compat/: i915-driver.nix and nvidia-drm-driver.nix take all of
obsd-compat/ into their sources, so an edit there would rebuild both drivers.

What fills each former gap (none returns a fixed success where the real call could fail):

| interface | how |
| --- | --- |
| ioremap, ioremap_wc, iounmap | psm_map_phys_new() with HAT_STRICTORDER or HAT_MERGING_OK (write-combining under PAT); a list records each mapping's size for iounmap |
| io_mapping_create_wc/free | one ioremap_wc() window; OpenBSD's io_mapping_map_wc() hands out offsets |
| PCI ROM (pci_map_rom, enable/disable) | the ROM BAR at 0x30: size by the all-ones probe, enable bit 0, ioremap |
| pci_get_domain_bus_and_slot, pci_find_capability, pci_resource_flags | obsd-compat config access by tag; OpenBSD's capability walk and BAR type |
| ACPI (_DSM, _ROM, _DOD, MXM) | port/include/linux/acpi.h has ACPICA's object layout, so the Linux names call misc/acpica directly; acpi_check_dsm/evaluate_dsm/evaluate_integer/has_method as Linux's drivers/acpi/utils.c; ACPI_HANDLE(dev) is acpica_get_handle() on the device's dip |
| struct page | OpenBSD's struct vm_page (transform.sed, as OpenBSD's own amdgpu/i915 ports) |
| vmap/vunmap | Linux's one-argument vunmap() through a size registry over OpenBSD's vunmap(addr, size) |
| DMA sync, noncoherent alloc | x86 DMA is coherent and OpenBSD maps 1:1: a memory barrier, and coherent memory |
| strings, locks, small helpers | kstrndup, kstrtol (ddi_strtol), strscpy 2-arg, tolower, refcount_dec_and_mutex_lock, irq rwlock variants, list_rotate_left, array3_size, crc32_le, GUID_INIT, get_unaligned_le16 |
| current->comm/pid, pid_nr | OpenBSD's curproc->p_p fields |
| &pdev->dev | OpenBSD's pdev->_dev, the drm parent device whose dv_private is the dip |

Interfaces that are inert by design, each commented where it is defined:
- Tegra SoC calls (regulators, Tegra IOMMU stream id, dma_*_attrs, iommu_map): only reachable from the Tegra
  platform device, which an x86 build never creates; they fail with -ENODEV like Linux's x86 stubs.
- request_module: no i2c client modules on illumos; only pre-GSP thermal chips and NV04 TV encoders ask.
- mmu_notifier: SVM is not built.  pm_runtime_get/autosuspend: stubs; N5's power-off is the port's own (above).
- video_is_primary_device: false (`shortcut:` comment in nv_illumos.c), true on neither N2 target.
- ACPI video bus EDID: none (no illumos ACPI video driver); eDP panels are read over DP AUX.
- Platform ROM (pdev->rom): none on illumos; shadowpci's "platform" source finds nothing and the next source runs.

### Left after run 5

The 5 files that don't compile are the driver's OS-facing glue, where OpenBSD rewrites each Linux driver
it ports (its amdgpu_drv.c and amdgpu_gem.c carry `#ifdef __linux__` blocks): nouveau_drm.c (file_operations,
pci_driver, dev_pm_ops, the module init), nouveau_gem.c (the mmap fault handler as a uvm_pagerops pgo_fault,
as OpenBSD's ttm_bo_vm_fault), nouveau_bo.c (drm_vma_node_unmap), nouveau_vga.c (vga_switcheroo client ops),
nouveau_uvmm.c (maple tree destroy).  These are N1c: they want an illumos attach file (the i915_illumos.c
shape) more than more shims.

The 27 unresolved symbols: 21 are defined in those 5 files (nouveau_bo_*, nouveau_gem_*, nouveau_modeset).
The other 6:
- nouveau_to_pci_dev: the attach code's (N1c).
- nouveau_i2c_bit_add_bus: nouveau's software i2c on OpenBSD's i2c_bitbang (N1c; GSP parts use the
  hardware i2c through RM).
- i2c_new_client_device, i2c_unregister_device, i2c_client_has_driver: i2c clients for external sensors
  (pre-GSP only).
- orderly_poweroff, clk_get_rate: pre-GSP therm and the Tegra clk.
- hw_power: OpenBSD's power_supply_is_system_supplied() reads its AC-adapter variable; nvkm/subdev/clk/base.c
  asks it to pick the AC or battery clock profile (pre-GSP).  Needs the illumos AC state (acpi_drv) in N1c.

## First gate run (nvk1, 2026-11-18)

Measured on nvk1-b1 (compass m5.4xlarge, solnix x86 image), gcc 14.3.0 + binutils from
pkgs.solnix.solnix-dev (k0z9j60k), gate proto 601ihrx7, OpenBSD drm 37a498de, `gmake -f gate.mk J=16`.

```
negative control FAILS as required: 1 extra unresolved symbol, broken include rejected
nouveau gate: objects 696/758 compile (fail 62); drm core fail 0; undefined 401, unresolved vs kernel 229
```

- **drm core: 101/101 objects** (files.drm drm + ttm + drm_sched, drm_drv.c, and drm_gpuvm.c, which OpenBSD
  leaves out of its build).  Two gate-local fixes: the kmap_atomic rename i915-driver.nix also makes, and
  PS_EXITING for scheduler/sched_entity.c (i915's build doesn't compile the scheduler).
- **nouveau: 696/758 objects** (92%).  Before the shims in port/, 0/758 compiled: every file includes
  nvif/os.h, whose Linux headers (reboot.h, i2c.h, maple tree, lock names) don't exist or differ on OpenBSD.
- The linked object (`ld -r` of all 797 objects with obsd-compat) has 401 undefined symbols; 229 of them are
  not in unix, genunix, gfx_private or acpica.
- Negative control: a call to a function nothing defines must add exactly one unresolved symbol, and a file
  with a broken include must fail to compile.  Checked that it can fail: with the fake name added to the
  kernel symbol list, `gmake -f gate.mk negctl` stops with "NEGATIVE CONTROL DID NOT FAIL".

## The 229 unresolved symbols, by where they come from

`port/classify-unresolved.py` looks up each symbol's definition in the nouveau sources:

| group | symbols | resolved by |
| --- | ---: | --- |
| nouveau's own functions, defined in the 62 files that don't compile yet | 225 | N1b: making those files compile |
| `nouveau_to_pci_dev` | 1 | N1c/N2: the illumos attach code (it maps a struct device to the drm_device's pci_dev) |
| `orderly_poweroff` | 1 | pre-GSP therm subdev only (nvkm/subdev/therm/temp.c); GA103 has no therm subdev.  A stub that logs |
| `clk_get_rate` | 1 | Tegra gk20a clock only; leave the Tegra objects out of objs.txt |
| `nvkm_subdev_type` | 1 | defined in nvkm/core/subdev.c (a failing file; the classifier's pattern misses its split declaration) |

So, as of this run, **nouveau needs almost nothing from the illumos kernel beyond what the i915 port's
compat layer already provides**; nearly all the missing pieces are inside the 62 files.  The kernel
interfaces they need show up as compile errors, not link errors, because they're undeclared.  Next run's
unresolved list will be the true OS-interface list.

## The 62 files that don't compile, by missing Linux interface (first error of each)

| missing interface | files | notes |
| --- | ---: | --- |
| kernel misc: request_module, notifier blocks, WQ_MAX_ACTIVE, get_unaligned_le16, crc32_le, kzalloc_obj, list_rotate_left, put_device | 11 | small headers and helpers; crc32 needs a body |
| io mapping: ioremap, ioremap_wc, iounmap, io_mapping_create_wc/free | 9 | BAR mapping; illumos ddi_regs_map_setup / devmap underneath (obsd-compat has bus_space) |
| PCI: ROM (pci_map_rom), resources, pm_cap, max_bus_speed, pci_get_domain_bus_and_slot, device_link_add, VGA arbiter | 8 | nouveau reads the VBIOS through PCI ROM, ACPI _ROM or PRAMIN (bios/shadow*.c) |
| memory: struct page vs OpenBSD's vm_page, vmap/vunmap arity, vm_fault, inode | 7 | nouveau_bo.c, nouveau_gem.c, nouveau_ttm.c, mmu/mem.c, mmu/umem.c: the TTM/GEM glue i915 also needed |
| strings: kstrndup, kstrtol, strscpy (2-arg), tolower | 7 | trivial |
| locks: refcount_dec_and_mutex_lock, write_lock_irq, __mutex_init, unrcu_pointer | 6 | includes nvkm/core/subdev.c, event.c, fifo/chan.c, mmu/vmm.c (core files) |
| ACPI: GUID_INIT, acpi_evaluate_dsm/acpi_check_dsm, ACPI_HANDLE(dev) | 4 | GSP r570 reads _DSM tables (Optimus, NBCI) to configure the GPU; needs the ACPICA calls the RTD3 patch uses |
| backlight / LED | 2 | nouveau_backlight.c, nouveau_drm.c (nouveau_drm.c is the driver core: important) |
| i2c adapter fields (owner, dev) | 2 | i2c/bus.c, i2c/auxch.c (DP AUX: needed for display) |
| Tegra (regulators, tegra iommu) | 2 | leave out of objs.txt for x86 |
| runtime PM (pm_runtime_get) | 1 | nouveau_display.c; N5's RTD3 work |
| maple tree destroy | 1 | nouveau_uvmm.c (VM_BIND): N3 |
| DMA sync (dma_sync_single_for_device) | 1 | nvkm/falcon/fw.c: firmware upload to the falcons, needed for GSP boot |
| ACPI_VIDEO_DISPLAY_LCD | 1 | nouveau_acpi.c |

The GSP-RM path: 44 of 49 nvkm/subdev/gsp objects compile, including 7 of 8 r570 files.  The five failing
ones are r535/gsp.c and r570/gsp.c (the message-queue and boot core: crc32, ELF, _DSM), r535/bar.c (ioremap),
r535/disp.c (ACPI), and gh100.c (Hopper, not needed for GA103).

The uAPI files: the abi16 and exec ioctls (nouveau_abi16.c, nouveau_exec.c) compile.  The driver core and
the GEM, scheduler and VM_BIND files (nouveau_drm.c, nouveau_gem.c, nouveau_sched.c, nouveau_uvmm.c) don't
yet.

## Next (N1b), in order

1. The kernel-misc, string and lock helpers (24 files, mostly one-liners in port/nouveau_prelude.h or
   port/include).
2. io mapping on obsd-compat's bus_space, and the PCI ROM / resource accessors (17 files).
3. The memory group (struct page vs vm_page): follow what OpenBSD's i915 does in i915_gem and TTM (7 files).
4. ACPI _DSM through ACPICA (4 files), DMA sync, the i2c adapter fields.
5. Drop the Tegra-only objects (gk20a clk/volt, gp10b ltc, device/tegra.c) from objs.txt.
Then the unresolved list is the true OS-interface list, which N1c fills with bodies.
