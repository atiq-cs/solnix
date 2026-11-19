# N1 STATUS: nouveau compiles against the solnix drm core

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
- mmu_notifier: SVM is not built.  pm_runtime_get/autosuspend: no runtime PM until N5.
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
