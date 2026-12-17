# Thunderbolt 4 / USB4 NHI driver (solnix), phase 1

This directory holds the phase-1 Native Host Interface (NHI) driver for the
Intel Maple Ridge Thunderbolt 4 / USB4 controller (PCI 8086,1138) on lixi. It is
the first concrete step of the USB4 connection-manager port scoped in
`docs/design-usb4-thunderbolt-port.md`. Read that document first; it holds the
architecture, the phased plan, the size estimate, the licensing determination,
and the SW-CM-vs-FW-CM go/no-go gate.

## What phase 1 is

A read-only probe driver. It:

- binds the NHI (8086,1138),
- maps BAR0 read-only,
- reads the firmware-connection-manager presence,
- reports SW-CM (the OS would own the USB4 fabric) vs FW-CM (the controller
  firmware owns it) in a single `cmn_err(CE_NOTE)` line at attach,
- and does nothing else.

It programs no rings, builds no tunnels, and authorizes no devices. It does NOT
make the dongle's USB3 ethernet or HDMI work; that needs the full connection
manager (phases a-e in the design doc). Phase 1 exists to answer the one
question that sizes the rest of the port by a factor of ~10x: is lixi SW-CM or
FW-CM? Because it only reads NHI state and does not run the ACPI `_OSC` "OS is
the connection manager" handshake, it cannot leave the fabric in an undefined
ownership state, so it is safe to attach on a daily-driver laptop.

## Clean-room constraint (hard rule)

solnix ships no GPL code. Linux's `drivers/thunderbolt` is GPL-2.0 and is NOT a
source for this driver. Every file here is written from the USB4 specification
and the public NHI register layout. The register offsets and field meanings are
facts; the implementation is ours. Do not transliterate Linux source into this
tree. See the design doc section 2 for the full licensing determination.

## Known placeholder

`TBT_NHI_FW_CM_STATUS` and its presence bit in `tbt_nhi.c` are placeholders
pending the confirmed Maple Ridge NHI firmware-CM register offset. The probe
fails safe to `TBT_CM_UNKNOWN` if the read errors, so it never reports a mode it
cannot read. Confirm the offset against the Maple Ridge NHI register
documentation (not Linux source) before the full driver trusts it for fabric
ownership. This is marked with a `shortcut:` comment at the define.

## Build wiring (for whoever lands this past phase 1)

This is a solnix `src/` driver like `src/drm-port/dgpu-pr3`. To build it into the
illumos kernel it needs, in a kernel patch listed in `pkgs/illumos/kernel-nd.nix`:

1. the source placed at `usr/src/uts/common/io/thunderbolt/tbt_nhi.c` and the
   header at `usr/src/uts/common/sys/thunderbolt/tbt_nhi.h` (or kept in
   `src/thunderbolt/` and copied in by the derivation, as drm-port does);
2. a `TBT_NHI_OBJS` entry and the object list in `usr/src/uts/intel/Makefile.files`,
   with a compile rule in `usr/src/uts/intel/Makefile.rules`;
3. a module Makefile `usr/src/uts/intel/tbt_nhi/Makefile` modeled on
   `usr/src/uts/intel/xhci/Makefile` (MODULE = tbt_nhi, CONF_SRCDIR pointing at
   the source dir, no `-Nmisc/usba` since phase 1 is not a USB HCD);
4. the PCI bind alias `"pci8086,1138"` added via `add_drv -i` in packaging (the
   same mechanism that aliases other leaf drivers), and `tbt_nhi.conf` installed.

Phase 1 verifies as dongle1 did: `gcc -fsyntax-only -ffreestanding -fno-builtin
-m64 -D_KERNEL -D__x86 -D_DDI_STRICT` against the gate uts headers compiles clean
(the only `-Wextra` hits, unused-parameter in getinfo and missing-braces on the
modlinkage, are identical to the ones stock `xhci.c` produces under the same
flags, and the gate's real warning set does not enable them).
