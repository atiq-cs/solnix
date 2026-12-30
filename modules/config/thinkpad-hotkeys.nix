# ThinkPad hotkeys that arrive as ACPI HKEY events rather than keyboard
# scancodes (pkgs.solnix.tphkey-driver, src/ports/tphkey): on the X1 Extreme
# Gen 5, F4 mic-mute (and its LED), F5/F6 brightness, F7 display, F8 airplane,
# F9-F12 and Fn+PrtSc. NixOS gets these from the kernel's thinkpad_acpi driver
# with no option; illumos has no such driver, so this lays one in.
#
#   hardware.thinkpad.hotkeys.enable   lay tphkey into the BE kernel tree with
#       its tphkey.conf (one pseudo instance, force-attached) and add it to the
#       driver DB with its evdev minor root-only and linked as
#       /dev/input/event<N>. The compositor's libinput reads it through seatd,
#       as it reads the touchpad. On a machine with no HKEY device tphkey fails
#       attach and does nothing. Default off.
#
# tphkey also serves what thinkpad_acpi puts in sysfs, when the firmware has
# it (src/ports/tphkey/tphkey_attr.h): the keyboard light as
# /dev/leds/tpacpi::kbd_backlight/{brightness,max_brightness} and the battery's
# charge thresholds as /dev/power_supply/BAT0/charge_control_{start,end}_threshold.
# With hotkeys on, thinkpad-kbd-light and thinkpad-charge-thresholds read and
# set them from a shell.
#
#   hardware.thinkpad.chargeThresholds   null (the default) leaves the
#       firmware's thresholds alone. { start; stop; } sets them at every boot
#       (the EC keeps them across reboots, but not across a battery pull), as
#       NixOS users do with TLP's START/STOP_CHARGE_THRESH_BAT0: charging
#       begins below start and stops at stop. Needs hotkeys.enable.
{ config, lib, pkgs, ... }:
let
  cfg = config.hardware.thinkpad;
  # The two CLIs, the shell scripts beside this file, as /bin commands.
  cli = name: pkgs.writeTextFile {
    inherit name;
    destination = "/bin/${name}";
    executable = true;
    text = builtins.readFile ./${name}.sh;
  };
  thresholds = cli "thinkpad-charge-thresholds";
  kbdLight = cli "thinkpad-kbd-light";
  pct = lo: hi: lib.types.ints.between lo hi;
in
{
  options.hardware.thinkpad = {
    hotkeys.enable = lib.mkEnableOption
      "the ThinkPad HKEY hotkeys (tphkey) as an evdev keyboard: mic-mute, brightness, display, airplane, F9-F12";

    chargeThresholds = lib.mkOption {
      type = lib.types.nullOr (lib.types.submodule {
        options = {
          start = lib.mkOption { type = pct 0 99;
            description = "Battery percentage below which charging starts (0-99, no higher than stop)."; };
          stop = lib.mkOption { type = pct 1 100;
            description = "Battery percentage at which charging stops (1-100; 100 is the firmware's default)."; };
        };
      });
      default = null;
      example = { start = 75; stop = 80; };
      description = ''
        The battery's charge thresholds (HKEY BCCS/BCSS, Linux's charge_control_start_threshold and
        charge_control_end_threshold), set at boot by svc:/site/thinkpad-charge-thresholds. null leaves the
        firmware's values alone.
      '';
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.hotkeys.enable {
      environment.systemPackages = [ thresholds kbdLight ];
    })
    (lib.mkIf (cfg.chargeThresholds != null) {
      assertions = [
        { assertion = cfg.hotkeys.enable;
          message = "hardware.thinkpad.chargeThresholds needs hardware.thinkpad.hotkeys.enable (tphkey serves the threshold nodes)"; }
        { assertion = cfg.chargeThresholds.start <= cfg.chargeThresholds.stop;
          message = "hardware.thinkpad.chargeThresholds: start (${toString cfg.chargeThresholds.start}) must not be above stop (${toString cfg.chargeThresholds.stop})"; }
      ];
      # Once per boot, after devfsadm has linked the nodes; the script reads both back and fails (maintenance)
      # when the firmware did not keep them.
      smf.services.thinkpad-charge-thresholds = {
        enable = true;
        category = "site";
        description = "ThinkPad battery charge thresholds (tphkey)";
        model = "transient";
        requires = [ "svc:/milestone/devices:default" ];
        start.exec = "${thresholds}/bin/thinkpad-charge-thresholds ${toString cfg.chargeThresholds.start} ${toString cfg.chargeThresholds.stop}";
        stop.exec = ":true";
      };
    })
  ];
}
