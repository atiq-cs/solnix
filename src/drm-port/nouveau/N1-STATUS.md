# N1 STATUS: nouveau compiles against the solnix drm core (first gate run, 2026-11-18)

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
