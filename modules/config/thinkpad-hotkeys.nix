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
{ lib, ... }:
{
  options.hardware.thinkpad.hotkeys.enable = lib.mkEnableOption
    "the ThinkPad HKEY hotkeys (tphkey) as an evdev keyboard: mic-mute, brightness, display, airplane, F9-F12";
}
