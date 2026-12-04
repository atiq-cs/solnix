/*
 * mmio.c - device-register accessors with Linux's RISC-V ordering. See mmio.h
 * for the fences and why each accessor is an out-of-line function.
 *
 * Each body is a volatile access of exactly its width bracketed by the fence
 * Linux uses: `fence w,o` before a store, `fence i,ir` after a load. The
 * accessors stay out of line so build-unix.sh can disassemble them by symbol
 * and prove the device access is a plain load or store.
 */

#include "mmio.h"

#define	MMIO_BW()	__asm__ __volatile__("fence w, o" ::: "memory")
#define	MMIO_AR()	__asm__ __volatile__("fence i, ir" ::: "memory")

unsigned char
mmio_read8(unsigned long addr)
{
	unsigned char v = *(volatile unsigned char *)addr;

	MMIO_AR();
	return (v);
}

unsigned short
mmio_read16(unsigned long addr)
{
	unsigned short v = *(volatile unsigned short *)addr;

	MMIO_AR();
	return (v);
}

unsigned int
mmio_read32(unsigned long addr)
{
	unsigned int v = *(volatile unsigned int *)addr;

	MMIO_AR();
	return (v);
}

unsigned long
mmio_read64(unsigned long addr)
{
	unsigned long v = *(volatile unsigned long *)addr;

	MMIO_AR();
	return (v);
}

void
mmio_write8(unsigned long addr, unsigned char v)
{
	MMIO_BW();
	*(volatile unsigned char *)addr = v;
}

void
mmio_write16(unsigned long addr, unsigned short v)
{
	MMIO_BW();
	*(volatile unsigned short *)addr = v;
}

void
mmio_write32(unsigned long addr, unsigned int v)
{
	MMIO_BW();
	*(volatile unsigned int *)addr = v;
}

void
mmio_write64(unsigned long addr, unsigned long v)
{
	MMIO_BW();
	*(volatile unsigned long *)addr = v;
}
