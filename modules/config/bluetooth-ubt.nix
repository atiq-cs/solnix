# hardware.bluetoothUbt -- the kernel half of Bluetooth phase 1
# (docs/bluetooth-phase1-plan.md 3, P10): misc/netbt (NetBSD's HCI core),
# socketmod/sockbt (PF_BLUETOOTH raw HCI sockets) and drv/ubt (the USBA
# transport) from pkgs.solnix.bluetooth-driver.
#
#   enable        lays the three modules into the BE kernel tree, gives ubt a
#                 major in the driver DB (no alias) and registers the socket
#                 family (/etc/sock2path.d/solnix-bluetooth: 33 4 1 sockbt,
#                 which inittab's soconfig loads at boot), and puts btconfig(8)
#                 (pkgs.solnix.btconfig) on PATH. Nothing attaches:
#                 `update_drv -a -i '"usbif8087,33.config1.0"' ubt` binds the
#                 X1E's AX211 at run time.
#   attachAtBoot  also writes the driver_aliases line, so ubt attaches to the
#                 AX211's interface 0 at boot. Default false: new drivers ship
#                 unbound (plan 3), and ubt has not attached to hardware yet.
#
# ubt binds interface 0 only, so usb_mid keeps the device and ugen stays for
# the firmware loader (pkgs.solnix.btintelfw), which must run before
# `btconfig ubt0 up`: ubt refuses to bring up a controller still in its
# bootloader (ENODEV) rather than reset it.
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
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.solnix.btconfig ];
    environment.generatedEtc."sock2path.d/solnix-bluetooth" = ''
      # PF_BLUETOOTH (33) SOCK_RAW (4) BTPROTO_HCI (1): socketmod/sockbt (hardware.bluetoothUbt)
      33 4 1 sockbt
    '';
  };
}
