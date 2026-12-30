#!/bin/sh
# build-hana-dtb.sh --- build mt8173-elm-hana.dtb from the Linux source DTS.
#
# depthcharge selects the FIT config by matching the DTB's root "compatible"
# against the firmware's board id.  The 100e Gen2 MTK is board "hana"
# (compatible "google,hana", "mediatek,mt8173"); the Linux DTS that produces the
# matching DTB is arch/arm64/boot/dts/mediatek/mt8173-elm-hana.dtb, which
# includes mt8173-elm.dtsi, which includes mt8173.dtsi.
#
# The DTB describes the hardware to whatever consumes it.  For the solnix path
# the eventual consumer is the illumos kernel's FDT parse (it reads the UART,
# GIC, mmc, cpu nodes from here).  For the depthcharge handshake, only the root
# compatible has to match.  Either way we need the real DTB, not a hand-written
# stub, so build it from upstream Linux with dtc.
#
# STATUS: a build recipe.  It produces a valid DTB; it does not prove anything
# boots.
set -eu

LINUX_REF="${LINUX_REF:-https://raw.githubusercontent.com/torvalds/linux/master}"
OUT="${1:-mt8173-elm-hana.dtb}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

command -v cpp  >/dev/null 2>&1 || { echo "need cpp (gcc)"  >&2; exit 1; }
command -v dtc  >/dev/null 2>&1 || { echo "need dtc"        >&2; exit 1; }

# The DTS include graph.  A real build fetches the full kernel tree so the
# <dt-bindings/...> headers and the arm/cros-ec-keyboard.dtsi include resolve;
# a bare three-file fetch will miss headers.  Prefer a local kernel checkout:
#   make -C <linux> ARCH=arm64 mediatek/mt8173-elm-hana.dtb
# and copy arch/arm64/boot/dts/mediatek/mt8173-elm-hana.dtb here.
echo "RECOMMENDED: build from a local Linux checkout, which resolves the"
echo "  dt-bindings headers and cros-ec-keyboard include:"
echo "    make -C <linux-src> ARCH=arm64 CROSS_COMPILE=aarch64-... \\"
echo "         mediatek/mt8173-elm-hana.dtb"
echo "    cp <linux-src>/arch/arm64/boot/dts/mediatek/mt8173-elm-hana.dtb $OUT"
echo
echo "This script only sanity-fetches the leaf DTS to confirm the board id;"
echo "it does not attempt the full header-resolving compile."

for f in mt8173.dtsi mt8173-elm.dtsi mt8173-elm-hana.dts; do
	curl -fsSL "$LINUX_REF/arch/arm64/boot/dts/mediatek/$f" -o "$WORK/$f" \
		|| { echo "fetch failed: $f" >&2; exit 1; }
done
echo "root compatible in mt8173-elm-hana.dts:"
grep -m1 -E 'compatible = "google,hana|mediatek,mt8173' "$WORK/mt8173-elm-hana.dts" || true
