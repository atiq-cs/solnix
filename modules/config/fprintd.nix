# services.fprintd -- fingerprint readers: fprintd on the system bus and pam_fprintd, NixOS's option names
# (nixos/modules/services/security/fprintd.nix; security.pam.services.<name>.fprintAuth in ./pam.nix). DEFAULT OFF.
#
# Like NixOS: fprintd and its D-Bus policy go in the system closure (services.dbus.packages), and with it enabled
# security.pam.services.<name>.fprintAuth defaults on, so a PAM service that lists it tries the finger before the password.
#
# How this departs from NixOS, and why:
#   * No polkit (solnix has none): fprintd is built with -Dpolkit=false (pkgs/illumos/fprint), and authorizes by the caller's
#     uid. Root or a member of the seat group may verify and enroll their own prints (polkit's allow_active for an active
#     session; the desktop user is in seat); another user's prints are root's. So `fprintd-enroll` works for the desktop user.
#   * No D-Bus activation (./dbus.nix has no setuid launcher): fprintd runs as an SMF service, started with the bus.
#   * No udev: the reader is reached through ugen(4D), libusb's illumos backend. Readers whose interface usb_mid leaves
#     unbound (class 0xef, like the X1 Extreme Gen 5's Goodix 27c6:6594) already have ugen nodes and need nothing here.
#     usbIds binds ugen to a device by its USB id instead (a driver_aliases line, on the next boot of the BE): the fallback
#     for a reader that has no ugen nodes.
#   * fprintAuth is off unless set (NixOS: on for every service once fprintd is enabled). illumos PAM programs are 32-bit and
#     pam_fprintd is 64-bit (./pam.nix), so the stock services (login, su, passwd, other) can't load it, and there is no
#     `sudo` service: solnix's sudo is pfexec, which asks for no password. The one 64-bit PAM client is greetd (the COSMIC
#     greeter's login): security.pam.services.greetd.fprintAuth = true. The COSMIC screen locker is not started on solnix
#     (./desktop-cosmic.nix), so there is no lock screen to unlock with a finger yet.
#   * The driver DB line for usbIds is rendered with the other drivers' in ./wireless-iwx.nix.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.fprintd;
  inherit (lib) mkOption mkEnableOption types mkIf;
in
{
  options.services.fprintd = {
    enable = mkEnableOption "fprintd daemon and PAM module for fingerprint readers handling";
    package = mkOption {
      type = types.package;
      default = pkgs.solnix.fprintd;
      defaultText = lib.literalExpression "pkgs.solnix.fprintd";
      description = "fprintd package to use.";
    };
    usbIds = mkOption {
      type = types.listOf (types.strMatching "usb[0-9a-f]{1,4},[0-9a-f]{1,4}");
      default = [ ];
      example = [ "usb27c6,6594" ];
      description = ''
        USB ids (driver_aliases form, lower-case hex: "usb27c6,6594") of fingerprint readers to bind to ugen(4D) at boot, so
        libusb can open them. Only for a reader without ugen nodes under /dev/usb/<vid>.<pid>: a device usb_mid attaches to
        already has them (the X1 Extreme Gen 5's Goodix reader does), and needs no entry. Takes effect on the next boot of
        the BE.
      '';
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      { assertion = config.services.dbus.enable; message = "services.fprintd needs services.dbus.enable (the system bus)"; }
    ];
    environment.systemPackages = [ cfg.package ];
    # fprintd and its tools (fprintd-enroll, -verify, -list) are GLib programs, and GLib's compiled-in system bus is
    # /run/dbus/system_bus_socket; solnix's bus listens under /var/run (./dbus.nix).  pam_fprintd (basu) has /var/run built in.
    environment.variables.DBUS_SYSTEM_BUS_ADDRESS = "unix:path=/var/run/dbus/system_bus_socket";
    services.dbus.packages = [ cfg.package ];
    # fprintd's own data/fprintd.conf (the file storage backend); fprintd reads /etc/fprintd.conf (-Dsysconfdir).
    environment.generatedEtc."fprintd.conf" = "[storage]\ntype=file\n";
    smf.services.fprintd = {
      enable = true;
      category = "site";
      description = "fprintd: fingerprint readers on the system bus (libfprint)";
      model = "contract";
      requires = [ "svc:/system/dbus:default" ];
      environment.PATH = "/usr/sbin:/usr/bin:/sbin:/bin";
      environment.DBUS_SYSTEM_BUS_ADDRESS = "unix:path=/var/run/dbus/system_bus_socket";
      # --no-timeout: fprintd otherwise exits after 30 s idle, for D-Bus activation to start it again.
      start.exec = "/usr/bin/bash -c ${lib.escapeShellArg "mkdir -p -m 0700 /var/lib/fprint && exec ${cfg.package}/libexec/fprintd --no-timeout"} &";
      stop.exec = ":kill";
    };
  };
}
