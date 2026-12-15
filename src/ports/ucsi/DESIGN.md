# solnix UCSI driver - design and illumos mapping

A small illumos driver that makes USB-C DisplayPort-alt-mode external displays
work on laptops whose firmware exposes the standard UCSI-over-ACPI interface
(lixi, a ThinkPad X1 Extreme Gen5, is the target).

## The problem this solves

A USB-C monitor stays dark on illumos because no driver ever issues the USB-PD
command that enters DisplayPort alt mode.  The hardware evidence (ORCH's read of
lixi's i915 registers) is unambiguous: the Type-C ports are READY, the dongle's
USB data path works (its ethernet is up), but DFLEXDPPMS is 0 (no Type-C lane in
DP mode) and DP-alt-live is 0.  i915's DP-alt code is present and ready; the one
missing piece is the host entering DP alt mode.

On this class of laptop the USB-PD negotiation over the CC lines, and the lane
mux, are done by the platform firmware and the embedded controller.  The OS does
not run a PD stack; it talks to a small ACPI mailbox and issues UCSI commands.
So the solnix driver is bounded: a UCSI mailbox client, not a PD stack.

## Evidence that lixi exposes a usable UCSI ACPI interface

From lixi's ACPI (SSDT "UsbCTabl"; full evidence in the ucsi1 lane
acpi-findings.md and ssdt12.dsl):

- Device `\_SB.UBTC`, `_HID "USBC000"`, `_CID "PNP0CA0"` - the ACPI USB Type-C /
  UCSI device Linux's ucsi_acpi binds to.
- Mailbox: `OperationRegion (USBC, SystemMemory, UBCB, 0x38)` whose field layout
  is the UCSI struct byte-for-byte (VERSION, reserved, CCI, CONTROL,
  MESSAGE_IN, MESSAGE_OUT).  `_CRS` publishes the region, base = UBCB.
- Transport: `_DSM` with UUID `6f8398c2-7ca4-11e4-ad36-631042b5008f` (the UCSI
  ACPI UUID); function 0 returns 0x1F, function 1 WRITE, function 2 READ.
- Notification: `Notify(\_SB.UBTC, 0x80)` on a connector change, driven by the
  EC query `QUERY_METHOD_UCSI`.

This is the portable UCSI-over-ACPI case: a SystemMemory mailbox plus the
standard `_DSM`.  It is not a non-ACPI embedded-controller PD path.

## Layer -> illumos mapping

| Linux (ucsi_acpi.c / ucsi.c)            | solnix illumos                               |
|-----------------------------------------|----------------------------------------------|
| `acpi_evaluate_dsm(h, guid, 1, func)`   | `AcpiEvaluateObject(h, "_DSM", arglist, ret)` with a 4-element package (buffer UUID, int rev, int func, empty package) - `ucsi_dsm()` |
| `devm_memremap(res->start, len, WB)`    | `AcpiOsMapMemory(base, 0x1000)`; base from `_CRS` |
| `readl/writel` on `ua->base`            | `bcopy` to/from the mapped kva at the UCSI offsets |
| `acpi_install_notify_handler(...)`      | `AcpiInstallNotifyHandler(h, ACPI_DEVICE_NOTIFY, cb, ctx)` - `ucsi_notify()`, which dispatches connector-change work only |
| platform_driver + `_HID` match          | a `dev_ops` driver bound by `_HID "USBC000"`; model is `uts/i86pc/io/acpi_drv/acpi_drv.c` |
| `ucsi_run_command()` (submit/wait/ack)  | `ucsi_run_command()`: write CONTROL, `_DSM` WRITE, poll CCI via `_DSM` READ for COMMAND_COMPLETE, read MESSAGE_IN, ACK_CC_CI |
| typec class, partner/cable/PDO, power   | NOT PORTED - the DP-alt goal does not need the Type-C object model |
| `ucsi_reset_ppm` + `SET_NOTIFICATION_ENABLE` | the UCSI init handshake at attach: reset the PPM (poll for RESET_COMPLETE), then arm command-complete and connector-change notifications before any other command |
| `wait_for_completion`                   | `ucsi_wait_cci`: poll CCI via `_DSM` READ with a bounded deadline.  The UCSI ACPI transport returns a fresh CCI synchronously on `_DSM` READ, so completion is polled (as Linux's reset path does); the Notify is used only to trigger connector-change work |

All the ACPICA and DDI primitives are present in the solnix illumos tree
(`uts/intel/sys/acpi/acpixf.h`, `acpiosxf.h`): `AcpiEvaluateObject`,
`AcpiOsMapMemory`, `AcpiInstallNotifyHandler`, `AcpiGetHandle`, and the
`ACPI_OBJECT` / `ACPI_OBJECT_LIST` / `ACPI_BUFFER` types.

## The DisplayPort-alt-mode enter sequence (the point of the driver)

On attach, the UCSI init handshake (`ucsi_reset_ppm` then
`SET_NOTIFICATION_ENABLE` with command-complete + connector-change), then
`GET_CAPABILITY (0x06)` -> connector count.

On `Notify(0x80)` for a connector:
1. `GET_CONNECTOR_STATUS (0x12)` - partner present, change flags.
2. `GET_ALTERNATE_MODES (0x0c)` - partner modes; find DP (SVID 0xff01).
3. `GET_CAM_SUPPORTED (0x0d)` - the DP CAM (Connector Alternate Mode) offset.
4. `SET_NEW_CAM (0x0f)` with enter=1 - **enter DP alt mode** (the command
   nothing on illumos issues today).  Encoding in `ucsi.h`
   `UCSI_CMD_SET_NEW_CAM()`, from Linux displayport.c.
5. `ACK_CC_CI (0x04)`.

After `SET_NEW_CAM` enter the EC/IOM re-muxes the USB-C lanes to DisplayPort;
i915's Type-C hotplug then surfaces the sink over the normal DP path.  Whether
i915 needs an explicit hotplug poke after the mux flip is the main open question
and is only answerable on lixi.

## Where this lands in solnix

An out-of-tree leaf driver `src/ports/ucsi/` (ucsi.c transport + command core,
ucsi_dp.c the DP decision logic, ucsi.h / ucsi_dp.h constants, Makefile.illumos,
ucsi.mapfile, ucsi.conf, ucsi_dp_test.c the gate test), built against the gate
proto headers and the kernelNd source the mkTphkeyKernel way
(pkgs/illumos/ucsi-driver.nix).  The _HID match "USBC000" is a driver_aliases
compatible name the ACPI nexus (acpinex) emits for \_SB.UBTC; the
hardware.usbc.dpAltMode option lays the module and writes the alias.

## Scope boundary

In scope: enter DisplayPort alt mode on connector change so a USB-C monitor
lights up.  Out of scope (named, not needed for first light): a Type-C class,
partner/cable/PDO modelling, power-role control, multiple-alt-mode arbitration,
hotplug UI, and any PD negotiation (the firmware owns PD).
