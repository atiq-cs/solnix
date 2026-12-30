# hardware.bluetoothUbt -- the kernel half of Bluetooth phase 1
# (docs/bluetooth-phase1-plan.md 3, P10): misc/netbt (NetBSD's HCI core),
# socketmod/sockbt (PF_BLUETOOTH raw HCI sockets) and drv/ubt (the USBA
# transport) from pkgs.solnix.bluetooth-driver.
#
#   enable        lays the three modules into the BE kernel tree, gives ubt a
#                 major in the driver DB (no alias) and registers the socket
#                 family (/etc/sock2path.d/solnix-bluetooth: 33 4 1 sockbt,
#                 which inittab's soconfig loads at boot), and puts btconfig(8),
#                 the firmware loader (btintelfw) and hcitest on PATH. Nothing
#                 attaches: `update_drv -a -i '"usbif8087,33.config1.0"' ubt`
#                 binds the X1E's AX211 at run time.
#   attachAtBoot  also writes the driver_aliases line, so ubt attaches to the
#                 AX211's interface 0 at boot. Default false: new drivers ship
#                 unbound (plan 3), and ubt has not attached to hardware yet.
#   acceptFirmwareLicense
#                 adds Intel's redistributable-but-unfree ibt-0040 blobs to the
#                 system closure (pkgs.solnix.ibtFirmware). Default false.
#
# ubt binds interface 0 only, so usb_mid keeps the device and ugen stays for
# the firmware loader (btintelfw), which must run before `btconfig ubt0 up`:
# ubt refuses to bring up a controller still in its bootloader (ENODEV) rather
# than reset it (plan 0.3). The loader is userland over ugen; it reads the
# ibt-0040-<cnvr>.{sfi,ddc} pair from a directory given with -f, defaulting to
# /usr/share/firmware/intel (iwmbtfw/upstream/main.c:50). On solnix that default
# does not exist, so the loader is run as
# `btintelfw -d /dev/usb/8087.33/0 -l -f <ibtFirmware>/kernel/firmware/ibt`
# (docs/bluetooth-lixi-test-sheet.md). acceptFirmwareLicense keeps those blobs
# in the closure so the path resolves on the running system.
{ config, lib, pkgs, ... }:

let
  cfg = config.hardware.bluetoothUbt;
in
{
  options.hardware.bluetoothUbt = {
    enable = lib.mkEnableOption "the NetBSD netbt Bluetooth HCI stack (netbt, sockbt, ubt), unbound";
    attachAtBoot = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Bind ubt to the AX211's HCI interface (usbif8087,33.config1.0) at boot.
        Off by default: with it off the modules are in the kernel tree and ubt has
        a major, so a run-time update_drv binds it without a new generation.
      '';
    };
    acceptFirmwareLicense = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Accept Intel's LICENCE.ibt_firmware and keep the AX2xx Bluetooth firmware
        (pkgs.solnix.ibtFirmware) in the system closure. The AX211 does not answer
        HCI until btintelfw loads the firmware, and no free alternative exists.
        Off by default: the blobs are redistributable but not open. btintelfw and
        hcitest stay on PATH regardless; without this they need an explicit
        `-f <dir>` pointing at an ibt-firmware output accepted elsewhere.
      '';
    };
  };

  config = lib.mkIf cfg.enable {
    # btconfig(8) runs the unit; btintelfw loads the firmware over ugen before
    # the first `up`; hcitest exercises the userland core (plan tier T2). The
    # firmware blobs ride along only once the licence is accepted.
    environment.systemPackages = [
      pkgs.solnix.btconfig
      pkgs.solnix.btintelfw
      pkgs.solnix.hcitest
    ] ++ lib.optional cfg.acceptFirmwareLicense (pkgs.solnix.ibtFirmware cfg.acceptFirmwareLicense);

    environment.generatedEtc."sock2path.d/solnix-bluetooth" = ''
      # PF_BLUETOOTH (33) SOCK_RAW (4) BTPROTO_HCI (1): socketmod/sockbt (hardware.bluetoothUbt)
      33 4 1 sockbt
    '';
  };
}
