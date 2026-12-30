# Boot-path verdict — Lenovo 100e Gen2 MTK (board hana, MT8173)

Lane mtk100e2.  This settles the single most important open question from the
mtk100e1 scope: does depthcharge boot a FIT directly, which would remove the
u-boot blocker, or does solnix need a u-boot port.  Answer, from primary
sources: depthcharge boots a FIT directly, but solnix as it stands still needs
u-boot, because depthcharge's "direct" path is the arm64 Linux boot protocol,
which solnix's UEFI loader does not satisfy.  The u-boot port stays on the
critical path.  This is step 1 of a multi-week port, not an installable image.

## What depthcharge actually does with a FIT (verified)

Read from coreboot/depthcharge, master:

- `src/arch/arm/fit.c` (`fit_load`) parses the FIT: `/images` (kernel, fdt,
  ramdisk) and `/configurations`, matches the config whose fdt `compatible`
  best matches the firmware's board id (`google,hana` / `mediatek,mt8173`),
  decompresses and relocates the chosen `kernel` image, applies any DTB
  overlays, and returns the kernel node plus the unflattened device tree.
- `src/arch/arm/boot64.c` (`boot_arm_linux`) is the arm64 handoff.  It:
  1. reads the payload's first bytes as an `Arm64KernelHeader` and REQUIRES
     `magic == 0x644d5241` ("ARM\x64", the arm64 Linux Image magic).  A payload
     without that header is rejected: "Invalid kernel magic".
  2. reads `text_offset` and `image_size` from that Image header, finds a RAM
     relocation address honouring `text_offset` (and the PLACE_ANYWHERE flag),
  3. flushes caches, disables the MMU, and jumps:
     `handoff(fdt, 0, 0, 0)` — branch to the Image entry with x0 = FDT pointer,
     x1 = x2 = x3 = 0.  That is exactly the arm64 Linux boot protocol.

So depthcharge is a generic ChromeOS arm64-Image loader.  It knows nothing of
u-boot or UEFI.  Any payload that (a) carries the arm64 Image header and (b)
enters per the arm64 boot protocol (x0 = FDT) will run.

Proof point: postmarketOS boots the whole oak/elm/hana MT8173 family as
`device-google-oak` (`deviceinfo_dtb="mediatek/mt8173-elm*"`, aarch64,
`deviceinfo_generate_depthcharge_image="true"`,
`deviceinfo_depthcharge_board="mt8173"`), packing a mainline **Linux** kernel
directly as the signed FIT — no u-boot anywhere.  Linux satisfies (a) and (b)
itself.

## Why that does NOT remove the solnix blocker

solnix's aarch64 payload is the illumos UEFI loader (`loader64.efi` ->
`EFI/BOOT/bootaa64.efi`) which loads `unix`.  The loader is a UEFI application
(FreeBSD-loader lineage) and needs UEFI boot services to read the ZFS boot
environment and start `unix`.  illumos has NO raw "arm64 Image + x0 = FDT" entry
into the kernel.  So solnix's own binaries cannot be the direct depthcharge
payload: they have no arm64 Image header and no arm64-protocol entry.

The blocker therefore is not removed — it moves one step: the FIT payload must
be something that DOES have the arm64 Image header and arm64-protocol entry AND
can then stand up UEFI for the illumos loader.  That something is u-boot:

- u-boot on arm64 can be built with `CONFIG_LINUX_KERNEL_IMAGE_HEADER` (it emits
  a `u-boot.bin` carrying the arm64 Image header depthcharge requires), and
- u-boot has `EFI_LOADER` (it provides the UEFI environment the illumos loader
  needs).

So u-boot is a valid direct depthcharge FIT payload, and the chain is:

    depthcharge -> (signed FIT: u-boot.bin [arm64 Image] + hana DTB)
                -> u-boot (arm64 protocol entry, x0 = hana FDT)
                -> u-boot EFI_LOADER -> EFI/BOOT/bootaa64.efi (loader64.efi)
                -> illumos loader reads ZFS BE -> unix

This is exactly the solnix rpi4 model (`build_rpi4.sh`: config.txt + ATF bl31 +
`u-boot.bin` -> u-boot UEFI -> `bootaa64.efi`), with depthcharge replacing the
Broadcom firmware that normally launches u-boot.

## Does a usable mt8173 u-boot exist? No.

- Mainline u-boot `arch/arm/mach-mediatek/Kconfig`: no `TARGET_MT8173`.  The
  MediaTek targets are mt7622/7623/7629/7981/7986/7987/7988/8183/8188/8189/8195/
  8365/8512/8516/8518.  `configs/` has no mt8173 defconfig (nearest:
  mt8183_pumpkin).
- ChromeOS u-boot fork (chromiumos/third_party/u-boot) HEAD `configs/`: the SAME
  MediaTek set (mt8183/8512/8516/8518) — no mt8173.
- MrChromebox / libreboot: x86 Chromebooks only; hana is ARM, not applicable.

So the mt8173 u-boot must be built.  It is NOT a full greenfield port: coreboot
already contains the MT8173 SoC bring-up (`src/soc/mediatek/mt8173`: DRAM
calibration `dramc_pi_*`, PLLs `pll.c`, PMIC `mt6391/pmic_wrap`, EMI, UART via
`timer/spi/i2c/gpio`), and depthcharge runs on top of it today.  depthcharge
hands the payload a machine with DRAM up, clocks up, and the console UART
usable.  A u-boot mt8173 port can therefore run as a LATE payload: it does NOT
need an SPL or DRAM init; it needs the UART driver, the MediaTek clock/pericfg
glue to keep the console alive, a board/defconfig, and EFI_LOADER.  Smaller than
a from-scratch SoC port, but still a real port that must be validated on the
hardware over serial.

## The two routes (recommendation)

Route A (recommended): port u-boot to mt8173 as a late depthcharge payload, pack
`u-boot.bin` + hana DTB into the signed FIT, chain to the illumos loader.
Reuses all of solnix's existing boot.  The u-boot port is the gate.

Route B (not recommended as step 1): give the illumos loader/kernel a raw
arm64-Image/FDT entry so solnix is the direct payload with no u-boot.  This is
deep surgery on the loader and early kernel (synthesize what UEFI would have
provided) and discards the rpi4-proven path.  Only worth considering if the
u-boot port proves intractable.

## First success criterion

NOT a solnix login.  The first milestone is **u-boot's own banner on the serial
console** after depthcharge jumps to the packed FIT.  That proves: the FIT is
accepted and signed correctly, depthcharge's arm64 handoff reached the payload,
and the mt8173 u-boot UART is alive.  Everything downstream (UEFI, the illumos
loader, `unix`) comes after.  Reaching it needs the maintainer, the device in
dev-mode, and the serial rig below.
