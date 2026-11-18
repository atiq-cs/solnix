/* SPDX-License-Identifier: MIT */
/*
 * <linux/elf.h> for nouveau on illumos: the tagged Linux ELF structs the GSP
 * firmware loader (nvkm/subdev/gsp) uses.  illumos' <sys/elf.h> declares the
 * same layouts as untagged typedefs (Elf32_Ehdr, ...), so `struct elf32_hdr`
 * cannot alias them; these are tagged copies of those layouts, checked against
 * the illumos sizes below.
 */
#ifndef _NVK1_LINUX_ELF_H
#define _NVK1_LINUX_ELF_H
#include <sys/elf.h>

struct elf32_hdr {
	unsigned char	e_ident[EI_NIDENT];
	Elf32_Half	e_type, e_machine;
	Elf32_Word	e_version;
	Elf32_Addr	e_entry;
	Elf32_Off	e_phoff, e_shoff;
	Elf32_Word	e_flags;
	Elf32_Half	e_ehsize, e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx;
};
struct elf64_hdr {
	unsigned char	e_ident[EI_NIDENT];
	Elf64_Half	e_type, e_machine;
	Elf64_Word	e_version;
	Elf64_Addr	e_entry;
	Elf64_Off	e_phoff, e_shoff;
	Elf64_Word	e_flags;
	Elf64_Half	e_ehsize, e_phentsize, e_phnum, e_shentsize, e_shnum, e_shstrndx;
};
struct elf32_shdr {
	Elf32_Word	sh_name, sh_type, sh_flags;
	Elf32_Addr	sh_addr;
	Elf32_Off	sh_offset;
	Elf32_Word	sh_size, sh_link, sh_info, sh_addralign, sh_entsize;
};
struct elf64_shdr {
	Elf64_Word	sh_name, sh_type;
	Elf64_Xword	sh_flags;
	Elf64_Addr	sh_addr;
	Elf64_Off	sh_offset;
	Elf64_Xword	sh_size;
	Elf64_Word	sh_link, sh_info;
	Elf64_Xword	sh_addralign, sh_entsize;
};
_Static_assert(sizeof (struct elf32_hdr) == sizeof (Elf32_Ehdr), "elf32_hdr layout");
_Static_assert(sizeof (struct elf64_hdr) == sizeof (Elf64_Ehdr), "elf64_hdr layout");
_Static_assert(sizeof (struct elf32_shdr) == sizeof (Elf32_Shdr), "elf32_shdr layout");
_Static_assert(sizeof (struct elf64_shdr) == sizeof (Elf64_Shdr), "elf64_shdr layout");
#endif
