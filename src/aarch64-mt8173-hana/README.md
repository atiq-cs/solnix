# solnix on the Lenovo 100e Chromebook Gen2 MTK (board "hana", MT8173) — bring-up

This directory holds the scaffold for booting solnix (aarch64 illumos) on the
Lenovo 100e Chromebook 2nd Gen MTK (Lenovo model 81QB, ChromeOS board `hana`,
SoC MediaTek MT8173).  **Nothing here has booted on the hardware.**  Read
PLAN.md in the lane directory for the full effort estimate and ordered path;
this README captures the boot-format make-or-break and the operator's rig.

## Hardware (confirmed from primary sources, not a spec-sheet summary)

Sources: Linux mainline `arch/arm64/boot/dts/mediatek/mt8173.dtsi` and
`mt8173-elm.dtsi`; Google's ChromeOS `recovery2.conf`; the u-boot and Linux
device-tree Makefiles.

- SoC `mediatek,mt8173`: 2x Cortex-A72 + 2x Cortex-A53, big.LITTLE, PSCI SMP.
- GIC: `arm,gic-400` at 0x10221000.  This is GICv2 class, the same class
  solnix already drives in QEMU-virt and on rpi4 (the `gictwo` driver already
  claims `arm,gic-400`).  It is NOT the GICv3+ACPI case that cost the Graviton
  metal campaign months.
- Console UART0 `mediatek,mt8173-uart` / `mt6577-uart` at 0x11002000.  A MediaTek
  variant of the 8250/16550, not a PL011.  solnix's aarch64 port already has an
  NS16550 driver; the MediaTek part adds a highspeed register and a different
  baud-divisor scheme, so this is "extend NS16550," not greenfield.
- eMMC: `mediatek,mt8173-mmc` (MSDC), mmc0 at 0x11230000.  No illumos MediaTek
  MSDC driver exists; this is new.
- GPU: `img,img-gx6250`, `img,img-rogue` at 0x13000000 (PowerVR GX6250, Rogue).
  solnix's PowerVR Mesa userspace driver DOES list GX6250 in its device table,
  but it is built on x86_64 and gated on a kernel DRM port.  No accelerated
  graphics initially; framebuffer/serial only.
- Embedded controller: `google,cros-ec-spi`.  The KEYBOARD is a cros-ec matrix
  keyboard (via `arm/cros-ec-keyboard.dtsi`), not i2c-HID.  The TRACKPAD is
  `elan,ekth3000` on i2c and the touchscreen is `elan,ekth3500` on i2c.
- Display: MediaTek DRM (`mt8173-mmsys`, disp-ovl, disp-rdma) driving the panel
  over DSI (`dsi0`) through a bridge, not a raw eDP controller.
- Wifi: Marvell `mwifiex` on SDIO (not MediaTek, not PCIe).

## The make-or-break: depthcharge cannot run the solnix loader

solnix's aarch64 boot path is entirely UEFI:

    u-boot (or platform firmware) -> illumos EFI loader (loader64.efi ->
    EFI/BOOT/bootaa64.efi) -> unix

The illumos loader is a UEFI application (FreeBSD-loader lineage).  It needs
UEFI boot services to read the ZFS boot environment and load `unix`.  There is
no raw "arm64 Image + x0=FDT" entry into the illumos kernel.

A MediaTek Chromebook boots via **depthcharge** (inside the stock coreboot
firmware), which loads a vboot-signed FIT image from a ChromeOS kernel partition
(KERN-A) and jumps to the arm64 payload per the Linux arm64 boot protocol
(x0 = FDT pointer).  depthcharge provides NO UEFI and runs NO EFI loader.

So solnix's kernel/loader CANNOT be the direct depthcharge payload.  The only
path that reuses solnix's existing boot is to **chainload u-boot**: put a
u-boot build (as the FIT's arm64 `kernel` payload) + the hana DTB into the
signed kernel partition; depthcharge jumps to u-boot; u-boot stands up a UEFI
environment; u-boot's UEFI loads bootaa64.efi -> unix.  This is exactly the
rpi4 model, with depthcharge replacing "firmware runs u-boot."

### The blocker inside the make-or-break

**Upstream u-boot has no MT8173 support.**  `arch/arm/mach-mediatek` has
mt8183/mt8188/mt8195/... but not mt8173; there is no mt8173 defconfig.
postmarketOS boots these `google-hana` devices by packaging a mainline *Linux*
kernel directly as the FIT (Linux implements the arm64 boot protocol itself) —
a route illumos cannot take because illumos needs its EFI loader.

So the first real gate is not "pack a FIT" (pack-depthcharge-fit.sh does that),
it is **getting a u-boot that runs on MT8173 far enough to provide UEFI**: early
UART, the MediaTek clock/pericfg, DRAM already up (coreboot does DRAM), and the
EFI_LOADER payload path.  That is its own mini-port.

## The operator's rig (what the maintainer needs physically)

1. The 100e in **developer mode**: power+esc+refresh to recovery, Ctrl-D, wait
   out the wipe, then at the dev screen boot from USB with Ctrl-U.  Set
   `crossystem dev_boot_usb=1 dev_boot_signed_only=0` from a crosh/VT2 shell.
2. **Serial console.**  A Chromebook has no exposed UART header; the console
   comes out over the **servo / SuzyQ (SuzyQable) debug cable** plugged into the
   USB-C port, which exposes the cros-ec and AP UARTs as USB CDC-ACM devices
   (`/dev/ttyUSB*`).  This is the MediaTek analog of the Milk-V serial rig: no
   console, no bring-up.  115200 8N1.  (Some boards also break the AP UART onto
   the headphone jack via a cros-ec mode switch; the SuzyQ is the reliable one.)
3. A USB stick with a GPT whose KERN-A partition holds the packed, signed FIT
   (`cgpt`), plus a ZFS data partition for the solnix BE once boot works.
4. A SPI-flash backup of the stock firmware via `flashrom -p linux_mtd` before
   any firmware change, so the device is recoverable.

## Files here

- `pack-depthcharge-fit.sh` — wraps a u-boot payload + hana DTB into a signed
  ChromeOS kernel partition.  UNTESTED; needs futility, mkimage, and an actual
  mt8173 u-boot Image (the blocker above).
- `build-hana-dtb.sh` — recipe to produce `mt8173-elm-hana.dtb` (build from a
  local Linux checkout so the dt-bindings headers resolve).

Neither script boots anything by itself.  They are the packaging half of a path
whose other half (mt8173 u-boot, and then the illumos driver work) does not
exist yet.

## Boot-path verdict (resolved by lane mtk100e2)

The crux question the scope left open — does depthcharge boot a FIT directly,
which would drop the u-boot requirement — is now answered from primary sources
in BOOT-PATH-VERDICT.md.  Short form: depthcharge DOES boot a FIT payload
directly, but its "direct" path is the arm64 Linux boot protocol (it checks the
arm64 Image header magic and jumps with x0 = FDT), which solnix as it stands
does not satisfy.  The illumos loader needs UEFI, so u-boot stays on the
critical path purely to supply UEFI; the u-boot payload itself is what
satisfies depthcharge.  No usable MT8173 u-boot exists in mainline u-boot or the
ChromeOS u-boot fork (both list only mt8183/8512/8516/8518 for MediaTek), so it
must be built — but as a LATE depthcharge payload, since coreboot already brings
up DRAM, clocks and the UART.  See BOOT-PATH-VERDICT.md for the evidence and the
two routes.

The serial-console + dev-mode rig the maintainer must set up before any of this
can be tested is in FIRST-BOOT.md.  No solnix image boots on the 100e today; the
first success criterion is u-boot output on serial, not a solnix login.
