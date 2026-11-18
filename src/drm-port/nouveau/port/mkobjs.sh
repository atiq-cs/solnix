#!/bin/sh
# SPDX-License-Identifier: MIT
# mkobjs.sh -- regenerate port/objs.txt, the nouveau objects the gate compiles, from linux/'s Kbuild files.
# Kept: every nvif-y, nvkm-y and nouveau-y object, plus the CONFIG_ACPI and CONFIG_DRM_NOUVEAU_BACKLIGHT
# ones (both on for the X1E).  Left out: Tegra (NOUVEAU_PLATFORM_DRIVER), SVM (needs HMM), DEBUG_FS,
# COMPAT (32-bit ioctls), LEDS_CLASS, and the dispnv04 i2c encoder modules (ch7006, sil164: pre-NV50 boards).
set -eu
cd "$(dirname "$0")/../linux/drivers/gpu/drm/nouveau"
# The awk program is single-quoted on purpose: $1, $2 and $(CONFIG_...) are awk fields and Kbuild text.
find . -name Kbuild -exec awk '
	$1 ~ /^(nvkm|nvif|nouveau)-(y|\$\(CONFIG_(ACPI|DRM_NOUVEAU_BACKLIGHT)\))$/ && ($2 == "+=" || $2 == ":=") {
		for (i = 3; i <= NF; i++) print $i
	}' {} + | grep -v '^\$' | sed 's/\.o$/.c/' | LC_ALL=C sort -u
