# lixi UCSI ACPI evidence (ucsi1, 2026-12-13)

Host: lixi, SunOS 5.11 solnix, ThinkPad X1 Extreme Gen5 (LENOVO TP-N3J, Alder Lake AdlP).
Dump: sudo acpidump -b on lixi (reads firmware memory via /dev/xsvc; touches no GPU/hardware regs).

## VERDICT: lixi has a usable, PORTABLE UCSI-over-ACPI interface. CONFIRMED.

SSDT "UsbCTabl" (ssdt12.dat) defines Device (\_SB.UBTC):
  _HID = EisaId("USBC000")   <- the ACPI USB Type-C / UCSI device
  _CID = EisaId("PNP0CA0")
  _UID = 0 ; _DDN = "USB Type C"

### Mailbox (portable case): SystemMemory operation region
  OperationRegion (USBC, SystemMemory, UBCB, 0x38)   ; UBCB = runtime base addr
  Field layout (ByteAcc) matches the UCSI spec struct exactly:
    VER1,VER2        (2 bytes) = VERSION
    RSV1,RSV2        (2 bytes) = reserved
    CCI0..CCI3       (4 bytes) = CCI  (Command Completion Indication)
    CTL0..CTL7       (8 bytes) = CONTROL (command)
    MGI0..MGIF       (16 bytes) = MESSAGE_IN
    MGO0..MGOF       (16 bytes) = MESSAGE_OUT
  _CRS also exposes the region as Memory32Fixed len 0x1000 base=UBCB.

### Transport: the classic UCSI ACPI _DSM
  Method (_DSM) with UUID 6f8398c2-7ca4-11e4-ad36-631042b5008f  (== Linux UCSI_DSM_UUID)
    Func 0 -> returns 0x1F  (funcs 1..4 supported)
    Func 1 (WRITE) -> ECWR(): pushes CTL*/MGO* bytes to EC via \_SB.PC00.LPCB.EC.HKEY.MHPF
    Func 2 (READ)  -> ECRD(): pulls MGI*/CCI* bytes back from EC
    Func 3 -> XDCE ; Func 4 -> UDRS
  So: OS writes CONTROL+MESSAGE_OUT into the SystemMemory mailbox, invokes _DSM(func 1),
  firmware+EC run the PD/CC negotiation, OS invokes _DSM(func 2) and reads MESSAGE_IN+CCI.

### Notification: ACPI Notify 0x80
  Method (NTFY): ECRD() ; Notify(\_SB.UBTC, 0x80)  "Status Change"
  DSDT references \_SB.UBTC "UBTCNTFY" and "QUERY_METHOD_UCSI" (EC query event drives NTFY).
  => connector-change arrives as a standard ACPI Notify(0x80) on the UBTC device.

## Why this is the GOOD (bounded) case
The platform firmware (via the EC) does ALL the PD/CC-line work. The OS driver is a small
UCSI mailbox client: read VERSION, write CONTROL via _DSM func1, poll CCI, read MESSAGE_IN
via _DSM func2, handle Notify(0x80). This is exactly what Linux drivers/usb/typec/ucsi/
ucsi_acpi.c does (~350 lines) + the ucsi.c core state machine.
