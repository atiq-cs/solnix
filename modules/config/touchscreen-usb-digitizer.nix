# The X1 Extreme Gen 5's touchscreen and pen: a Wacom "Pen and multitouch
# sensor" on USB (056a:52a3), driven by usbdigi (pkgs.solnix.touchpad-driver,
# src/ports/touchpad/usbdigi.c). NixOS gets these from the kernel's
# hid-multitouch and wacom drivers with no option; illumos's hid(4D) has no
# evdev path for a digitizer, so this lays one in.
#
#   hardware.touchscreen.usbDigitizer.enable   lay usbdigi and usbdigi.conf
#       into the BE kernel tree and bind it to pkgs.solnix.usbDigitizerAliases
#       (the sensor's exact USB id, so hid keeps every other HID device). Its
#       two evdev minors (the touchscreen on the USB node, the pen on
#       /pseudo/usbdigi@255) are root-only and linked as /dev/input/event<N>;
#       the compositor's libinput reads them through seatd, as it reads the
#       touchpad. Without the sensor the pen node attaches alone and opens
#       fail. Default off.
{ lib, ... }:
{
  options.hardware.touchscreen.usbDigitizer.enable = lib.mkEnableOption
    "the USB HID touchscreen and pen (usbdigi) as evdev devices: multitouch and a stylus with pressure";
}
