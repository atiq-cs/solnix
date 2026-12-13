# solnix UCSI driver - status

SKELETON (ucsi1, 2026-12-13).  This is a scoping deliverable with a compiling-
shape skeleton, not a working driver.  The full scope, effort estimate and
build-vs-defer recommendation live in the ucsi1 lane SCOPE.md; DESIGN.md in this
directory holds the illumos mapping.

## Done
- ucsi.h: the UCSI constants and mailbox offsets needed for the DP-alt path,
  cross-checked against lixi's firmware (SSDT "UsbCTabl").
- ucsi.c skeleton:
  - `_init`/`_fini`/`_info`, `dev_ops`, `modldrv` (loadable-module shape).
  - `ucsi_attach`/`ucsi_detach`: soft state, recover the ACPI handle, install
    the Notify handler, call the first-proof probe.
  - `ucsi_dsm()`: build and evaluate the UCSI `_DSM` (the one new piece of
    ACPICA glue, since no in-tree illumos driver evaluates a `_DSM` with args).
  - `ucsi_run_command()`: the command core (write CONTROL, `_DSM` WRITE, wait on
    the Notify-signalled cv, `_DSM` READ, read MESSAGE_IN, ACK_CC_CI).
  - `ucsi_notify()`: ACPI Notify 0x80 handler; reads CCI, wakes the command
    waiter.
  - `ucsi_probe_firmware()`: read VERSION + GET_CAPABILITY as the first proof
    the transport round-trips to the firmware.

## Not done (next, in order)
1. `_CRS` read to get the mailbox physical base (UBCB) before
   `AcpiOsMapMemory`.  `acpidev_resource.c` is the model.  Small.  (Marked
   `shortcut:` in ucsi_attach.)
2. The `_HID "USBC000"` bind: confirm the ACPI framework attaches a devinfo node
   for USBC000 and this driver binds to it (add the name to the match path).
3. Build against the solnix illumos uts headers (verify ACPICA symbol names:
   `acpica_get_handle`, `AcpiOsFree`, `dev_err` vs `cmn_err`).
4. The DP-alt enter sequence in `ucsi_notify`: GET_CONNECTOR_STATUS ->
   GET_ALTERNATE_MODES -> GET_CAM_SUPPORTED -> SET_NEW_CAM enter -> ACK.
5. On-lixi test (supervised): load the module, confirm GET_CAPABILITY returns a
   sane connector count, then confirm SET_NEW_CAM enter lights a USB-C monitor
   and whether i915 needs a hotplug poke.

## Known risks (see SCOPE.md for the full list)
- On-lixi iteration is mandatory and sets the calendar.
- The `_DSM`/EC round-trip timing and the Notify/command-complete handshake.
- Whether i915 fires Type-C hotplug on the mux flip or needs a nudge.

## Build caveat
This skeleton has NOT been compiled against the solnix uts headers.  Treat the
exact ACPICA/DDI symbol spellings and the `dev_err` signature as to-be-verified
in step 3; the structure and the primitive choices are confirmed present in
`uts/intel/sys/acpi/acpixf.h` and `acpiosxf.h`.
