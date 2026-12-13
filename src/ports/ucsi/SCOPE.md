# SCOPE: an illumos UCSI driver for USB-C DisplayPort-alt-mode on lixi

ucsi1, 2026-12-13.  solnix main at origin/main c747beb3.  Evidence in this dir:
acpi-findings.md, port-mapping.md, ssdt12.dsl (the UsbCTabl disassembly), linux-ref/.

## (a) Is lixi's UCSI ACPI interface real and usable?  YES -- the portable case.

Dumped lixi's ACPI (sudo acpidump -b; reads firmware memory via /dev/xsvc, touches no
GPU and no hardware registers -- the safe read authorised by the brief).  The SSDT
"UsbCTabl" defines exactly the interface Linux's ucsi_acpi driver binds to:

  Device (\_SB.UBTC)
    _HID = "USBC000"   (the ACPI USB Type-C / UCSI device)
    _CID = "PNP0CA0"

  Mailbox:  OperationRegion (USBC, SystemMemory, UBCB, 0x38)
    Field layout is the UCSI spec struct byte-for-byte:
    VERSION(2) reserved(2) CCI(4) CONTROL(8) MESSAGE_IN(16) MESSAGE_OUT(16).
    _CRS also publishes it as Memory32Fixed, base = UBCB (set at runtime by firmware).

  Transport:  Method (_DSM) with UUID 6f8398c2-7ca4-11e4-ad36-631042b5008f
    == Linux UCSI_DSM_UUID exactly.
    Func 0 -> 0x1F (funcs 1..4 present);  Func 1 = WRITE (push CONTROL+MESSAGE_OUT to EC);
    Func 2 = READ (pull CCI+MESSAGE_IN from EC).

  Notification:  Method (NTFY) does ECRD() then Notify(\_SB.UBTC, 0x80) "Status Change".
    Driven by the EC query QUERY_METHOD_UCSI -> UBTCNTFY in the DSDT.
    => connector-change arrives as a standard ACPI Notify(0x80) on UBTC.

This is UCSI-over-ACPI with a SystemMemory mailbox and the standard _DSM.  The platform
firmware plus the embedded controller do ALL the USB-PD / CC-line negotiation.  The OS
driver is a small mailbox client.  This is the bounded, portable case, not an embedded
non-ACPI EC path and not a from-scratch PD stack.

## (b) Ported-driver design

A single illumos nexus-leaf driver, "ucsi", bound to ACPI _HID "USBC000".

Binding.  illumos ships the full ACPICA (same codebase Linux uses) and an ACPI device
framework (uts/i86pc/io/acpi_drv/acpi_drv.c, 2116 lines, is the working model): it walks
the ACPI namespace, matches _HID/_CID from a name table, creates a devinfo node, and
installs Notify handlers.  ucsi adds "USBC000" to that match path (or attaches under the
generic acpidev_device class) and takes the ACPI handle of \_SB.UBTC.

Transport (direct port of ucsi_acpi.c, ~330 Linux lines -> ~250 illumos lines):
  - Read UBCB (the mailbox physical base) and map 0x1000 with AcpiOsMapMemory.
  - WRITE:  store CONTROL(+MESSAGE_OUT) into the mapped struct, then AcpiEvaluateObject
    on _DSM(guid, rev 1, func 1).
  - READ:   AcpiEvaluateObject on _DSM(..., func 2), then load CCI / VERSION / MESSAGE_IN
    from the mapped struct.
  (AcpiEvaluateObject, AcpiOsMapMemory, AcpiGetHandle all confirmed present in
   uts/intel/sys/acpi/acpixf.h and acpiosxf.h.)

Command core (the needed slice of ucsi.c, ~100-150 lines): ucsi_run_command = write the
64-bit CONTROL, _DSM WRITE, wait for CCI COMMAND_COMPLETE (poll, or cv on the notify),
read MESSAGE_IN, then ACK_CC_CI.  Skip the entire Linux typec class, partner/cable/PDO
objects, power roles, debugfs and PM.

Connector-change notify:  AcpiInstallNotifyHandler(UBTC, ACPI_DEVICE_NOTIFY, cb).  On
Notify(0x80), run GET_CONNECTOR_STATUS; if a DP-alt partner is present, run the enter
sequence; ACK_CC_CI.

DP-alt enter sequence (the point of the whole driver):
  GET_CAPABILITY(0x06) at attach -> connector count.
  per changed connector:
    GET_CONNECTOR_STATUS(0x12)   -> partner present + change flags
    GET_ALTERNATE_MODES(0x0c)    -> partner modes, find DP (SVID 0xFF01)
    GET_CAM_SUPPORTED(0x0d)      -> the DP CAM offset
    SET_NEW_CAM(0x0f) enter=1    -> ENTER DP-alt-mode   <<< the one command that unblocks lixi
    ACK_CC_CI(0x04)
  SET_NEW_CAM encoding:
    cmd = 0x0f | (con_num<<16) | (1<<23) | (cam_offset<<24) | ((u64)pins<<32).

What happens after:  the EC/IOM re-muxes the USB-C lanes to DP (the step that today never
happens because nothing issues it).  i915's TC-port DP-alt code is already present and the
ports read READY; the sink then appears over the normal DP hotplug path.  No i915 change is
needed to prove first light.

Files (solnix repo, src/):  one new driver dir (ucsi.c transport+core, ucsi.h constants,
a conf + a Makefile), modeled on acpi_drv.  Packaged as a solnix kernel module.

## (c) Honest effort estimate

Code:  ~700-1000 lines of new C.
  transport (port of ucsi_acpi.c)            ~250
  command core (slice of ucsi.c)             ~150
  attach/detach + _HID bind + notify wiring  ~200  (acpi_drv is the template)
  DP-alt enter sequence + status parsing     ~150
  ucsi.h constants/structs (copied subset)   ~150
No from-scratch PD: the firmware/EC owns PD.  That is why this is hundreds, not thousands.

Time:  2-4 focused weeks for one engineer to a first-light driver (connector-change ->
SET_NEW_CAM enter -> monitor lights), assuming supervised on-lixi test access.  The spread
is the risk list below; the happy path is small.

Risk areas, highest first:
  1. On-lixi iteration is mandatory and serialised through the maintainer.  The actual
     DP-alt entry is only provable on lixi's hardware + firmware; every real test is a
     supervised session on his daily driver.  This, not the code, sets the calendar.
  2. The _DSM/EC round-trip timing.  lixi's _DSM routes WRITE/READ through the EC
     (\_SB.PC00.LPCB.EC.HKEY.MHPF), not a pure memory mailbox.  Command completion and CCI
     semantics must be driven off the Notify(0x80), or polled with the right EC settle
     delay; getting the handshake wrong hangs or races.  Medium.
  3. Does i915 (drm-port) fire TC-port hotplug when the mux flips, or must the driver poke
     it?  If i915 needs a nudge (a hotplug-detect kick after SET_NEW_CAM), that is extra
     glue into the drm-port.  Unknown until tested; could add a few hundred lines.  Medium.
  4. Notify delivery wiring.  The EC query (QUERY_METHOD_UCSI) must actually reach
     AcpiInstallNotifyHandler on illumos.  illumos' ACPI EC + GPE path (acpi_drv/tzmon use
     it) should carry it, but confirm the GPE/EC query fires on illumos as on Linux.  Medium.
  5. AcpiEvaluateObject _DSM argument packing (a 4-element package: buffer-UUID, int rev,
     int func, package args) must be built exactly; a small amount of fiddly ACPICA code.  Low.
  6. No illumos typec class exists; a future multi-alt-mode or hotplug-GUI story would need
     one, but the first-light driver does not.  Out of scope, named.

## (d) What is needed from the maintainer

  - Supervised on-lixi test sessions (the ONLY way to prove SET_NEW_CAM actually enters
    DP-alt-mode and lights the monitor).  Everything up to loading the module is doable off
    lixi; the proof is not.  Expect several short sessions, not one.
  - Confirmation to load an unsigned/dev kernel module on lixi during bring-up.
  - A known-good USB-C -> DP/HDMI monitor/dongle on hand for those sessions (the earlier
    multiport dongle whose ethernet already works is a fine test article).

## Build it, or defer?

BUILD IT -- this is the tractable case.  The thing that made a USB-C PD driver look like a
multi-thousand-line from-scratch effort (negotiating the PD contract over the CC lines) is
done by lixi's firmware and EC.  lixi exposes the standard UCSI-over-ACPI interface with the
exact _DSM and mailbox Linux's ucsi_acpi uses, and every illumos primitive the port needs
exists.  The deliverable is a few hundred lines of C modeled on an existing illumos ACPI
driver, plus the one UCSI command (SET_NEW_CAM enter) that today nothing issues.

Caveat the maintainer should weigh: the calendar is set by supervised on-lixi testing and by
whether i915 needs a hotplug nudge after the mux flip, not by the code volume.  If on-lixi
time is scarce, the native-HDMI-via-dGPU path (the nvpr3 _PR3 cold-attach, a direct dGPU
output needing no USB-C PD) remains the lower-risk route to a second monitor, because it
needs no new PD/alt-mode driver at all.  The two are independent; UCSI is the one that makes
*USB-C* monitors work, dGPU-HDMI is the one that works today's native port.

Recommendation: build the UCSI driver if USB-C external displays specifically are wanted
(docking, single-cable); it is a bounded port.  Keep dGPU-HDMI as the answer for "I just
need a second screen now".
