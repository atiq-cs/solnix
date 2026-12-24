# USB-C DisplayPort alt mode via the UCSI ACPI driver
# (pkgs.solnix.ucsi-driver, src/ports/ucsi).
#
# A USB-C external monitor stays dark on illumos because nothing issues the
# USB-PD command that enters DisplayPort alt mode: the Type-C lanes never carry
# DP, so i915's (ready) DP-alt code sees no sink.  On laptops whose firmware
# exposes the standard UCSI-over-ACPI interface (lixi, a ThinkPad X1 Extreme
# Gen 5: the ACPI device \_SB.UBTC, _HID "USBC000", a SystemMemory mailbox and
# the UCSI _DSM), the firmware and EC own the PD negotiation and the OS only has
# to issue UCSI SET_NEW_CAM to flip the IOM mux.  This driver is that mailbox
# client.
#
#   hardware.usbc.dpAltMode.enable   bind the ucsi driver at boot (its ACPI
#       compatible name, pkgs.solnix.ucsiAliases) with a ucsi.conf that sets
#       ucsi-dp-alt-mode=1, and lay kernel/drv/amd64/ucsi into the BE kernel
#       tree.  On a connector-change Notify, or once at attach for a monitor
#       already plugged in at boot, if a DisplayPort-alt-mode partner is
#       present, the driver issues SET_NEW_CAM to enter DP alt mode; i915
#       then surfaces the sink over its normal DP hotplug path.  Default off:
#       the driver is new and the mux flip has to be proven on hardware
#       (docs/usbc-dp-altmode-test.md), so a fresh install does not auto-bind
#       it.  Set it true per host once the on-lixi test confirms the enter
#       sequence.
#
# With the option off, nothing is laid in and no driver binds (the default-off
# promise).  The driver itself, when bound but with ucsi-dp-alt-mode=0, attaches
# and reads capability but drives no mux; the enable option lays the conf that
# turns the mux flip on.
{ config, lib, ... }:
{
  options.hardware.usbc.dpAltMode = {
    enable = lib.mkEnableOption
      "USB-C DisplayPort alt mode via the UCSI ACPI driver (ucsi)";
  };

  # The driver DB and kernel tree are composed in ./wireless-iwx.nix (the shared
  # system.build.{driversDb,kernelTree} block), which reads this option.  No
  # config here: the composition lives with the other hardware drivers so the
  # majors and aliases compose instead of overriding.
}
