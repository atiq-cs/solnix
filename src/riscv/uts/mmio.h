/*
 * mmio.h - the riscv64 uts kernel's device-register accessors.
 *
 * Every driver reaches its registers through these, so the ordering rules live
 * in one place. They are Linux's readX()/writeX() for RISC-V
 * (arch/riscv/include/asm/mmio.h, checked against 6.18):
 *
 *   write: `fence w,o` and then the store. Normal-memory stores made before
 *          the call (descriptors, ring indices, a DMA buffer) become visible
 *          to the device before the register write that tells it to look.
 *   read:  the load and then `fence i,ir`. Normal-memory loads after the call
 *          (the buffer a status bit says is ready) can't be satisfied before
 *          the register read.
 *
 * RISC-V orders device accesses to the same I/O region against each other
 * without fences (the PMA "strongly ordered" channel), so two register writes
 * stay in program order; the fences are for device-versus-RAM ordering, which
 * matters for any non-coherent or out-of-order bus, the K3's PCIe included.
 *
 * NB: each accessor is one plain load or store of its width. Never an AMO or
 * LR/SC: AMOs to device memory fault on some RISC-V PCIe hosts (the UR-DP1000)
 * and are optional for I/O regions in the PMA spec. build-unix.sh
 * disassembles every mmio_* symbol in this file and fails on any of them,
 * which is why the accessors are out-of-line functions in mmio.c.
 */

#ifndef	_RISCV_MMIO_H
#define	_RISCV_MMIO_H

unsigned char	mmio_read8(unsigned long addr);
unsigned short	mmio_read16(unsigned long addr);
unsigned int	mmio_read32(unsigned long addr);
unsigned long	mmio_read64(unsigned long addr);
void		mmio_write8(unsigned long addr, unsigned char v);
void		mmio_write16(unsigned long addr, unsigned short v);
void		mmio_write32(unsigned long addr, unsigned int v);
void		mmio_write64(unsigned long addr, unsigned long v);

#endif	/* _RISCV_MMIO_H */
