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

## Build wiring (how tbwire1 landed it)

tbt_nhi binds a PCI device (8086,1138) that the PCI nexus already enumerates,
and it uses only core DDI primitives (`ddi_regs_map_setup`, `ddi_get32`,
`ddi_soft_state_*`, all in unix/genunix).  So it needs NO kernel-nd source
patch and NO `misc/*` link dependency: a `driver_aliases` line binds it, exactly
as the iwm/iwx/bluetooth PCI leaf drivers do.  It is built the ucsi/tphkey port
way, NOT the in-gate drm-port way:

1. `src/thunderbolt/Makefile.illumos` builds `tbt_nhi.o` and links it with
   `ld -r -Breduce -M tbt_nhi.mapfile` (exports only `_init`/`_fini`/`_info`),
   against the gate uts headers.  A `test` target runs the userland CM-mode
   self-check (`tbt_nhi_test.c` over `tbt_cm.h`) and its `TBT_CM_SABOTAGE`
   negative control.
2. `pkgs/illumos/tbt-nhi-driver.nix` (modelled on `ucsi-driver.nix`) is the
   derivation: it runs the self-check gate, builds the module against
   `kernelNdSrcPatched`, asserts unresolved=0 / exports=`_init _fini _info` /
   no SIMD-x87 / a one-symbol negative control, and installs
   `kernel/drv/amd64/tbt_nhi` + `kernel/drv/tbt_nhi.conf`.
3. `pkgs/illumos/default.nix` imports it and adds `tbtNhiAliases`
   (`["pci8086,1138"]`), `mkTbtNhiDriversDb` and `mkTbtNhiKernel`.
4. `modules/config/thunderbolt-probe.nix` declares
   `hardware.thunderbolt.probe.enable` (default off); the composition in
   `modules/config/wireless-iwx.nix` lays the module into the BE kernel tree
   and writes the `driver_aliases` line only when the option is on.

The pure CM-mode decode lives in `tbt_cm.h`, shared by the kernel `tbt_nhi.c`
and the userland `tbt_nhi_test.c`, so the test exercises exactly the code the
module runs.  `gcc -fsyntax-only` of `tbt_nhi.c` against the gate uts headers
compiles clean (the only `-Wextra` hits, unused-parameter in getinfo and
missing-braces on the modlinkage, are identical to the ones stock `xhci.c`
produces under the same flags, and the gate's real warning set does not enable
them).
