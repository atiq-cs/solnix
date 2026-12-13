# Linux UCSI -> illumos mapping (ucsi1, 2026-12-13)

Linux upstream files (v6.12, fetched to linux-ref/):
  ucsi_acpi.c  330 lines  -- the ACPI transport (port ~1:1)
  ucsi.c      2045 lines  -- the core; only the command-submit path (~100-150 lines) is needed
  ucsi.h       518 lines  -- commands + struct layouts (copy the constants we use)
  displayport.c 340 lines -- DP-alt handler; only the SET_NEW_CAM enter path is needed

## Primitive mapping (all exist in illumos ACPICA + DDI)
  Linux                               illumos
  --------------------------------    ----------------------------------------
  acpi_evaluate_dsm(h,guid,1,func)    AcpiEvaluateObject(h,"_DSM",args{guid,rev,func,pkg})
  devm_memremap(res->start,len,WB)    AcpiOsMapMemory(UBCB_phys, 0x1000)  (base from _CRS/UBCB)
  readl/writel on ua->base            direct loads/stores on the mapped kva (or AcpiOsRead/WriteMemory)
  acpi_install_notify_handler(...)    AcpiInstallNotifyHandler(h, ACPI_DEVICE_NOTIFY, cb, ctx)
  platform_driver + _HID match        a cb_ops/dev_ops driver bound by _HID "USBC000"
                                        (model: uts/i86pc/io/acpi_drv/acpi_drv.c, 2116 lines;
                                         namespace-walk + _HID table, installs notify handlers)
  typec class + partner/altmode objs  NOT NEEDED for the modest goal (skip entirely)
  completion/wait_for_completion      cv_wait_sig / timeout, or just poll CCI (ECRD is synchronous via EC)

## The modest goal command sequence (unblocks lixi's USB-C DP)
  init:   UCSI_GET_CAPABILITY (0x06)           -> connector count
  on Notify(0x80) per connector:
          UCSI_GET_CONNECTOR_STATUS (0x12)     -> partner present? change flags?
          UCSI_GET_ALTERNATE_MODES (0x0c)      -> partner alt modes (find DP SVID 0xFF01)
          UCSI_GET_CAM_SUPPORTED (0x0d)        -> the CAM offset for DP
          UCSI_SET_NEW_CAM (0x0f) enter=1 pins -> ENTER DP-alt-mode  <<< the one that matters
          UCSI_ACK_CC_CI (0x04)                -> ack the change
  Command submit (ucsi_run_command): write CONTROL to mailbox, _DSM(WRITE),
    wait CCI COMMAND_COMPLETE, read MESSAGE_IN, _DSM?, ACK_CC_CI.

  SET_NEW_CAM encoding (displayport.c):
    cmd = 0x0f | (con_num<<16) | (enter<<23) | (cam_offset<<24) | ((u64)am<<32)
    where enter=1, am = DP pin assignment bits.

## After SET_NEW_CAM enter: the IOM mux switches the USB-C lanes to DP.
  i915 (drm-port) already READY per ORCH's register read; the sink appears via the
  normal DP hotplug path. No i915 change needed for the first light; the open question
  is whether i915's TC-port hotplug fires on the mux switch without an explicit poke
  (verifiable only on lixi).
