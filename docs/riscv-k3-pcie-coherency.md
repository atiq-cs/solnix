# riscv64 on the K3: caches, coherency and PCIe

This note covers what the riscv64 uts kernel (src/riscv/uts) does about
instruction-cache coherency, device ordering and DMA cache maintenance, and why,
measured against the board it has to run on: the Milk-V K3 (SpaceMiT K3, the
host called lixr). It ends with a plan for growing k3pcie.c from its scaffold
into a driver.

## What the K3 says about itself

Read on 2026-12-04 from lixr's running vendor Linux 6.18.3
(`/proc/device-tree`, `/proc/cpuinfo` and the installed kernel headers). Nothing
on lixr was changed.

- 16 harts: cpu@0 to cpu@7 are `spacemit,x100` cores and cpu@8 to cpu@15 are
  `spacemit,a100` cores. All of them list zicbom, zicboz, zicbop, zifencei,
  ziccif, svpbmt and svinval in `riscv,isa-extensions`, and all 16 report
  `riscv,cbom-block-size = <0x40>` (64 bytes). The two kinds differ only in
  the hypervisor extensions (h, sha and the shv* set), which the A100 cores
  lack.
- `riscv,isa` is the short string `rv64imafdcvh`. The Z extensions appear only
  in `riscv,isa-extensions`, so a kernel that searches the `riscv,isa` string
  for "zicbom" will never find it on this board.
- The `soc` node carries `dma-noncoherent`. Only the eight HDMA engines
  (hdma0 to hdma7) are marked `dma-coherent`.
- Five PCIe root complexes, all `spacemit,k1-pcie` (a DesignWare core), and
  none marked `dma-coherent`:

  | node            | lanes | domain | status   |
  |-----------------|-------|--------|----------|
  | pcie@80000000   | x4    | 0      | okay     |
  | pcie@80400000   | x2    | 1      | okay     |
  | pcie@80800000   | x2    | 2      | okay     |
  | pcie@80c00000   | x1    | 3      | disabled |
  | pcie@81000000   | x1    | 4      | okay     |

  Each one's `msi-parent` is the `riscv,imsics` node (phandle 0x7a): MSIs go
  to the per-hart IMSIC, not to the DesignWare core's own MSI block.
- On the bus: an RTL8127 10GbE at 0002:01:00.0 and an RTL8852BE Wi-Fi at
  0004:01:00.0.
- Linux's RISC-V accessors (arch/riscv/include/asm/mmio.h in those headers):
  `__io_bw()` is `fence w,o` and `__io_ar()` is `fence i,ir`. The kernel also
  exports `riscv_flush_icache`, syscall 259.

The full vendor DT dump from that session is werk
/scratch/solnix/rvicache2/k3-vendor.dts (9261 lines). Note that gen-k3-dts.py
refuses it today ("no clint@ node": 6.18's DT describes the timer as
`riscv,timer` and has no CLINT node), so the committed k3.dts still comes from
the older dump.

## What the kernel does now

### Instruction cache: exec, copy-on-write and the user flush

RISC-V lets a hart's I-cache ignore stores, and `fence.i` only covers the hart
that runs it. `ziccif` doesn't change that: it promises that instruction fetch
is atomic, not that it sees stores. Ilya Chugin's Haiku fix for the UltraRISC
UR-DP1000 (haiku-x547 977a048820, MIT) shows a shipping core that needs it:
Haiku had to keep an "executable mapping changed" flag across Protect() calls
and fence.i every hart even with no TLB entries to flush.

- `cmo.c` `sync_icache()` cleans the D-cache over the range, runs a local
  `fence.i`, and then asks the SBI to run `fence.i` on every hart (RFENCE,
  FID 0, `hart_mask_base = -1`).
- exec: `as_map()` calls it on every page it maps with PTE_X, after copying the
  PT_LOAD bytes in. The fresh page may be a reused PA whose old instructions are
  still in some hart's I-cache.
- copy-on-write: `hat_as_cow_fault()` calls it when the page it copies is
  executable. Fork's share itself maps the same PA, so it needs nothing.
- The eager fork copy, `as_copy_leaf()`, does the same; it isn't called today.
- There is no mprotect: mmap ignores prot and anon pages are RW only, so no
  other path makes a user page executable.
- User code that writes instructions (a JIT, a libffi trampoline) calls
  `sync_instruction_memory(3C)`, which on this kernel is the
  `riscv_flush_icache` syscall (259, Linux's number and argument shape; flags 0
  and 1 accepted, anything else EINVAL).
- The cost is one SBI call per executable page on every exec. Linux instead
  flushes lazily per mm: it keeps a mask of harts whose I-cache may be stale
  for that mm and runs fence.i when the mm next runs there. That is the
  upgrade, marked as a `shortcut:` in as_map().

The boot gate `/bin/icachetest` writes `addi a0, zero, V; ret`, syncs, runs it,
and then for 8 rounds runs the code on one hart, rewrites and syncs it on
another, and runs it again on the first; one spinning child per online hart
keeps the scheduler moving it. Under QEMU virt `-smp 2` and `-smp 4` all 8
rounds cross harts and none sees stale code; with one hart it reports SKIP. Its two negative controls (a user
`fence.i` on the writing hart only, and no sync at all) also see no stale code
under QEMU, because QEMU's TCG has no I-cache to go stale: a store to a page
that holds translated code drops those translations. The test only shows a
difference on hardware with a non-coherent I-cache, which is the K3's case to
measure.

### Device registers: ordering against memory

`mmio.c` holds the only device-register accessors the uts kernel uses:
`mmio_read8/16/32/64` (the load, then `fence i,ir`) and `mmio_write8/16/32/64`
(`fence w,o`, then the store), Linux's fences exactly. RISC-V keeps accesses to
one I/O region in order among themselves; these fences add the ordering against
normal memory that DMA needs: descriptor stores reach memory before the doorbell
write, and buffer loads can't run ahead of the status read that says the buffer
is ready.

The virtio GPU driver in src/riscv-port/rp64/kernel/virtio_gpu.c is still on
its own accessors, because it also builds into a standalone harness that has no
mmio.c.

### No AMOs to device memory

The PMA spec lets a platform refuse AMOs to I/O regions, and the UR-DP1000's
PCIe faults on an AMO to a BAR (X547 found this with NVIDIA's doorbell writes).
QEMU accepts them, so an accessor that turned into `amoswap` would pass every
gate and fault on hardware. build-unix.sh runs `mmio-noamo-check.sh` on the
linked image: it disassembles every `mmio_read*`/`mmio_write*` and fails on
any `amo*`, `lr` or `sc`, and also fails if it finds no accessor at all.

### DMA cache maintenance

`cmo_dma_sync(kva, len, whom)` is the cache half of ddi_dma_sync(9F), with
illumos's `whom` values. On a Zicbom hart, DDI_DMA_SYNC_FORDEV runs `cbo.clean`
over every 64-byte block (the CPU's writes reach memory before the device
reads), and FORCPU and FORKERNEL run `cbo.inval` (the CPU's next read comes
from memory, where the device wrote). With no CMO backend it's the data fence
alone, which is enough on a coherent platform. The kernel has no DMA handle type
yet, so it takes the buffer's kernel VA; ddi_dma_sync() becomes this call on the
handle's KVA plus offset once handles exist.

Note that `cbo.inval` discards dirty bytes that share a block with the buffer,
so a FORCPU buffer must start and end on 64-byte boundaries.

`cmo_init()` picks the backend from cpu@0's `riscv,isa-extensions` or its
`riscv,isa` string, so it finds Zicbom on the K3's vendor DT, and warns if
`riscv,cbom-block-size` is below the 64 bytes the loops step by. The kernel
encodes the Zicbom ops as `.insn` words, so its `-march` needs no `_zicbom`;
build-unix.sh compiles each helper once with `_zicbom` added and fails unless
objdump decodes the words as `cbo.clean`, `cbo.inval` and `cbo.flush`.

### Known gaps

- The generated k3.dts carries `riscv,isa` only (gen-k3-dts.py writes no
  `riscv,isa-extensions`), so a kernel booted with it picks no CMO backend on
  the K3. The generator should copy `riscv,isa-extensions` and
  `riscv,cbom-block-size` through, and learn 6.18's DT (no `clint@`).
- No driver calls `cmo_dma_sync()` yet; virtio needs none, and the K3 drivers
  are scaffolds.
- Svpbmt: the kernel maps device memory with the PMA defaults and sets no PBMT
  bits. A BAR mapped for write-combining (a framebuffer) will need PBMT=NC.

## Growing k3pcie.c

k3pcie.c today finds the first `spacemit,k1-pcie` node, prints its DBI base,
link speed and lane count, and stops. The K3's RCs are DesignWare cores, so the
host side follows the DesignWare driver that Haiku carries
(src/add-ons/kernel/busses/pci/designware, MIT, 2022, read at haiku-x547
0ce920e245), alongside FreeBSD's pci_dw.c that
docs/riscv-jupiter-driver-plan.md already names. Haiku's is smaller and fits
in one read; port whichever reads closer once the illumos nexus shape is chosen.

1. **Resources from the DT.** The K3 node's `reg-names` are dbi, dbi2, atu,
   config and link (pcie@80000000: DBI at 0x80000000, ATU at 0x80300000, a
   64 KiB config window at 0x11_0000_0000). Haiku reads reg 0 as DBI and reg 1
   as config; the K3 needs the lookup by name, because its config window is
   entry 3, not 1. Parse `ranges` the way Haiku's ReadResourceInfo() does
   (seven cells per entry: type, child address, parent address, size), which
   gives the I/O window, the 32-bit MMIO window and the 64-bit prefetchable
   window. Parse `interrupt-map` for INTx.
2. **Bring-up before any config cycle.** Clocks (dbi, mstr, slv), resets and
   the two `phys` each RC names (the DT's phy-pcie@ nodes). This
   is the part neither Haiku nor FreeBSD can help with, and it is most of the
   work.
3. **Config access through the iATU.** Haiku's ConfigAddress(): bus 0 is the
   root port itself, read through DBI, and only device 0 function 0 exists
   there. Bus 1 is the link partner: program outbound window 1 as CFG0 and
   accept only device 0 (anything else shows phantom devices, Haiku's fix
   509f8fd058). Buses above 1 are CFG1. AtuMap() writes base, limit, target
   and type, then sets the enable bit and polls for it. Haiku puts the iATU at
   DBI + 0x300000 (the "unrolled" layout); the K3's DT gives the ATU its own
   `reg` entry named `atu` (0x80300000 on pcie@80000000, which happens to be
   that same DBI + 0x300000), so take the address from the named entry.
4. **Outbound memory windows** from `ranges`, on the remaining iATU indices,
   and then the illumos host-bridge nexus over the existing PCI framework.
5. **MSI: not Haiku's.** Haiku's MsiInterruptCtrlDW.cpp drives the DesignWare
   core's own MSI block (and its fix, 0ce920e245, acks the status bit before
   calling the handler). The K3's RCs name the IMSIC as `msi-parent`, so MSIs
   are writes to a hart's IMSIC page, routed by the aia.c code we already
   have. Skip the DWC MSI block entirely.
6. **Coherency rules for every driver behind it:** none of the five RCs is
   `dma-coherent`, so every DMA buffer goes through `cmo_dma_sync()` (FORDEV
   before the device reads, FORCPU before the CPU reads), every register goes
   through `mmio.c`, and no register access may be an AMO.
