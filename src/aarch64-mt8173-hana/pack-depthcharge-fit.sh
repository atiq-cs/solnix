#!/bin/ksh93
# pack-depthcharge-fit.sh --- package a u-boot payload + the MT8173 hana DTB
# into a vboot-signed ChromeOS kernel partition for depthcharge.
#
# STATUS: UNTESTED SCAFFOLD. This encodes the boot path we believe the Lenovo
# 100e Chromebook Gen2 MTK (board "hana", SoC mt8173) needs. No one has booted
# solnix on this hardware yet.  Do NOT treat a successful pack as a successful
# boot.  See README.md in this directory for the make-or-break analysis and the
# serial-console rig the operator needs to read the result.
#
# The boot chain this script targets:
#   depthcharge (in the stock coreboot firmware, dev-mode)
#     -> loads this signed FIT kernel partition (KERN-A on USB or eMMC)
#     -> jumps to the arm64 payload per the Linux arm64 boot protocol (x0 = FDT)
#   payload = u-boot (NOT illumos: illumos has no raw-Image/FDT entry)
#     -> u-boot provides a UEFI environment
#     -> u-boot loads EFI/BOOT/bootaa64.efi (the illumos loader64.efi)
#     -> loader reads the ZFS BE and boots `unix`
#
# THE BLOCKER this script cannot paper over: upstream u-boot has NO mt8173
# support (mach-mediatek has mt8183/mt8188/mt8195..., not mt8173). So UBOOT_IMAGE
# below must come from an mt8173 u-boot port, which does not yet exist.  Until it
# does, the only thing that can go in the FIT is a bare illumos-incompatible
# payload.  This is why the first milestone is "u-boot on mt8173", not "pack".

set -euo pipefail

usage() {
	print -u2 "usage: $0 -u UBOOT_IMAGE -d HANA_DTB -o OUT_KPART"
	print -u2 "  -u  arm64 u-boot Image (an mt8173 u-boot port; see README)"
	print -u2 "  -d  mt8173-elm-hana.dtb (built from the Linux source DTS)"
	print -u2 "  -o  output kernel-partition blob to flash to KERN-A"
	exit 2
}

UBOOT_IMAGE=""
HANA_DTB=""
OUT_KPART=""
while getopts "u:d:o:" opt; do
	case $opt in
	u) UBOOT_IMAGE=$OPTARG ;;
	d) HANA_DTB=$OPTARG ;;
	o) OUT_KPART=$OPTARG ;;
	*) usage ;;
	esac
done
[[ -n $UBOOT_IMAGE && -n $HANA_DTB && -n $OUT_KPART ]] || usage
[[ -f $UBOOT_IMAGE ]] || { print -u2 "$0: no such u-boot image: $UBOOT_IMAGE"; exit 1; }
[[ -f $HANA_DTB ]]    || { print -u2 "$0: no such DTB: $HANA_DTB"; exit 1; }

# futility (vboot_reference) must be on PATH to sign the partition.  On a
# ChromeOS/dev host it is /usr/bin/futility; built from vboot_reference otherwise.
command -v futility >/dev/null 2>&1 || {
	print -u2 "$0: futility not found.  Build it from the ChromiumOS"
	print -u2 "    vboot_reference tree, or run on a ChromeOS dev image."
	exit 1
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The FIT source: one kernel (the u-boot payload) + one fdt (the hana DTB).
# depthcharge selects a config by matching the fdt's root "compatible" against
# the firmware's board compat ("google,hana" / "mediatek,mt8173").
cat > "$WORK/fit.its" <<EOF
/dts-v1/;
/ {
	description = "solnix u-boot payload for mt8173 hana (UNTESTED)";
	#address-cells = <1>;
	images {
		kernel@1 {
			description = "u-boot (mt8173 port)";
			data = /incbin/("$UBOOT_IMAGE");
			type = "kernel_noload";
			arch = "arm64";
			os = "u-boot";
			compression = "none";
			load = <0x40080000>;
			entry = <0x40080000>;
		};
		fdt@1 {
			description = "mt8173 elm-hana devicetree";
			data = /incbin/("$HANA_DTB");
			type = "flat_dt";
			arch = "arm64";
			compression = "none";
		};
	};
	configurations {
		default = "conf@1";
		conf@1 {
			kernel = "kernel@1";
			fdt = "fdt@1";
		};
	};
};
EOF

# mkimage (u-boot tools) assembles the FIT from the .its.
command -v mkimage >/dev/null 2>&1 || {
	print -u2 "$0: mkimage (u-boot-tools) not found."
	exit 1
}
mkimage -f "$WORK/fit.its" "$WORK/fit.itb"

# The ChromeOS kernel partition wants a kernel command line and a dummy
# bootloader stub alongside the FIT.  depthcharge passes cmdline to the payload.
print -n "console=ttyS0,115200n8 cros_secure" > "$WORK/cmdline"
dd if=/dev/zero of="$WORK/bootloader.bin" bs=512 count=1 2>/dev/null

# Pack + sign.  --arch arm is what makes vbutil_kernel wrap a FIT rather than a
# bzImage.  The dev keys ship with vboot_reference; dev-mode accepts them when
# dev_boot_signed_only=0 (see README, crossystem setup).
futility vbutil_kernel \
	--pack "$OUT_KPART" \
	--keyblock /usr/share/vboot/devkeys/kernel.keyblock \
	--signprivate /usr/share/vboot/devkeys/kernel_data_key.vbprivk \
	--version 1 \
	--arch arm \
	--vmlinuz "$WORK/fit.itb" \
	--bootloader "$WORK/bootloader.bin" \
	--config "$WORK/cmdline"

print "packed signed kernel partition: $OUT_KPART"
print "NEXT: flash to KERN-A of a USB stick (cgpt) and boot in dev-mode (Ctrl-U),"
print "      or dd to the eMMC KERN-A.  Read the result on the servo/suzyq UART."
print "REMINDER: this proves packaging only.  It will not boot until an mt8173"
print "          u-boot port exists (UBOOT_IMAGE).  See README.md."
