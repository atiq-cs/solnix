# solnix UCSI driver - status

IMPLEMENTED (ucsi2, 2026-12-13).  The scoping skeleton (ucsi1) is now a real
driver: transport, command core, the async model, the DisplayPort-alt-mode
enter sequence, the build glue, and the solnix wiring.  SCOPE.md and DESIGN.md
hold the design; acpi-findings.md and port-mapping.md hold the firmware evidence
and the Linux->illumos mapping.

## What the driver does
- Binds the ACPI device \_SB.UBTC (_HID "USBC000") as a leaf driver.
- Reads the mailbox base from _CRS (Memory32Fixed on lixi) and maps it.
- Runs UCSI commands through the mailbox + the UCSI _DSM (func 1 WRITE, func 2
  READ), with completion detected by polling CCI (via _DSM READ, which returns
  a fresh CCI synchronously through the embedded controller).
- At attach runs the UCSI init handshake: reset the PPM, then
  SET_NOTIFICATION_ENABLE for command-complete and connector-change, before any
  other command.
- On a connector-change Notify, dispatches work to a taskq that runs
  GET_CONNECTOR_STATUS, GET_ALTERNATE_MODES, then SET_NEW_CAM enter=1 when a
  DisplayPort-alt-mode partner is present.
- GET_CAPABILITY at attach as the first transport proof.

## Files
- ucsi.c       transport, command core, Notify + taskq, attach/detach, _CRS map.
- ucsi_dp.c    the pure DP decision logic (status parse, DP-mode scan, pin pick).
- ucsi.h       UCSI constants, mailbox offsets, command encodings.
- ucsi_dp.h    the ucsi_dp.c interface.
- ucsi_dp_test.c  the userland gate test + its UCSI_DP_SABOTAGE negative control.
- Makefile.illumos / ucsi.mapfile / ucsi.conf   the build and bind glue.

## Build + gate
- pkgs/illumos/ucsi-driver.nix builds it the tphkey-driver.nix way: the gate
  runs ucsi_dp_test (+ its sabotage negative control), links the module with a
  dependency on misc/acpica, and fails closed on any unresolved symbol, a bad
  export set, a SIMD instruction, or a negative control that does not add
  exactly one unresolved symbol.  Output: $out/kernel/drv/amd64/ucsi +
  $out/kernel/drv/ucsi.conf.

## solnix wiring
- hardware.usbc.dpAltMode.enable (modules/config/usbc-dp-altmode.nix): lays the
  module into the BE kernel, writes a ucsi.conf with ucsi-dp-alt-mode=1, and
  binds the ACPI compatible name (pkgs.solnix.ucsiAliases).  Default OFF.

## Known open questions (confirm on lixi; see docs/usbc-dp-altmode-test.md)
1. The exact driver_aliases compatible name acpinex emits for _HID "USBC000"
   (read it from `prtconf -v` of the UBTC node).  ucsiAliases lists the likely
   forms; a non-matching alias binds nothing and is harmless.
2. Whether i915 fires Type-C hotplug on the mux flip or needs a poke after
   SET_NEW_CAM.
3. The _DSM/EC round-trip timing and whether the Notify command-complete
   actually fires on illumos as it does on Linux.

## Caveat
Built + gate-green + source-reviewed off hardware.  The final proof (SET_NEW_CAM
lighting a USB-C monitor) is a supervised on-lixi session; EC2 has no UCSI
device and no USB-C, so it cannot run there.
