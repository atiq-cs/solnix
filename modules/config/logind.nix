# services.logind -- org.freedesktop.login1 for COSMIC: the panel's suspend, restart and shut-down buttons, cosmic-osd,
# inhibitor locks, PrepareForSleep, and the lid (src/solnix-login1, docs/solnix-login1.md). NixOS's option names; NixOS
# runs systemd-logind. illumos has no systemd and seatd already has the seat, so this is a small stand-in for the
# Manager calls COSMIC makes: Suspend is `uadmin 3 20` behind PrepareForSleep and the delay locks, PowerOff and Reboot
# are `init 5` and `init 6`, and only root or the console user may ask (no polkit).
#
# Off by default, unlike NixOS: suspend to RAM doesn't resume on illumos until the cpr fixes (the S3 kernel batch) are
# in the running kernel, and with the service on, a lid close on a machine with S3-support in power.conf would suspend
# it. Turn it on per machine once that kernel is in; desktop-cosmic will default it on when the batch lands. Without
# S3-support in /etc/power.conf, `uadmin 3 21` fails and Suspend answers SleepVerbNotSupported (CanSuspend "na"), so
# a machine that has the service but not S3 still powers off and reboots from the panel and never suspends.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.logind;
  login1 = pkgs.solnix.solnix-login1;
  conf = pkgs.writeText "logind.conf" ''
    [Login]
    HandleLidSwitch=${cfg.settings.Login.HandleLidSwitch}
    InhibitDelayMaxSec=${toString cfg.settings.Login.InhibitDelayMaxSec}
  '';
in
{
  options.services.logind = {
    enable = lib.mkEnableOption "solnix-login1, the org.freedesktop.login1 calls COSMIC makes (suspend, power off, reboot, inhibitor locks, the lid); systemd-logind's stand-in";
    # NixOS's settings.Login is freeform (every logind.conf key); solnix-login1 reads only these two and refuses others.
    settings.Login = {
      HandleLidSwitch = lib.mkOption {
        type = lib.types.enum [ "suspend" "ignore" ];
        default = "suspend";
        description = "What closing the lid does (logind.conf(5)). A handle-lid-switch block lock (cosmic-comp's, with an external display) overrides suspend.";
      };
      InhibitDelayMaxSec = lib.mkOption {
        type = lib.types.ints.unsigned;
        default = 5;
        description = "How long a suspend or shutdown waits for delay locks to be released (logind.conf(5)).";
      };
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{ assertion = config.services.dbus.enable; message = "services.logind needs services.dbus.enable (the system bus)"; }];
    services.dbus.packages = [ login1 ];
    # root: uadmin(2) and init need it, as systemd-logind runs as root
    smf.services.solnix-login1 = {
      enable = true;
      category = "site";
      description = "solnix-login1: org.freedesktop.login1 on the system bus (suspend through uadmin, the acpi_drv lid)";
      model = "contract";
      # milestone/devices: the acpi_drv lid node is opened on every read, but the first read comes a second after start
      requires = [ "svc:/system/dbus:default" "svc:/milestone/devices:default" ];
      environment.PATH = "/usr/sbin:/usr/bin:/sbin:/bin";
      start.exec = "${login1}/bin/solnix-login1 --config ${conf} &";
      stop.exec = ":kill";
    };
  };
}
