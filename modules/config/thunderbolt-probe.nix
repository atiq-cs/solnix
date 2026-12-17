# Thunderbolt/USB4 NHI probe (phase 1) via the tbt_nhi leaf driver
# (pkgs.solnix.tbt-nhi-driver, src/thunderbolt).
#
# lixi's USB-C dongle's USB3 path (gigabit ethernet, DP-alt/HDMI) is tunneled
# over USB4 through the Intel Maple Ridge NHI (PCI 8086,1138).  illumos has no
# USB4 connection manager, so the tunnel is never built and the tunneled xHCI
# root port parks at SS.Inactive (docs/design-usb4-thunderbolt-port.md).  The
# full connection manager is a multi-week clean-room driver whose size depends
# ~10x on whether the platform runs a software CM (SW-CM, the OS would own the
# fabric) or a firmware CM (FW-CM, the controller firmware owns it), and nothing
# in the tree answers that for lixi.  This probe is the cheap, safe answer: it
# binds the NHI, maps BAR0 READ-ONLY, reads the firmware-CM presence, and logs
# SW-CM vs FW-CM in one line at attach.  It programs no rings, builds no
# tunnels, authorizes no devices, and does not run the ACPI _OSC "OS is the
# connection manager" handshake, so it cannot change fabric ownership: a
# probe-only attach is safe on a daily-driver laptop.  It does NOT make the
# dongle's ethernet or HDMI work; it only reports the CM mode that sizes the
# full port.
#
#   hardware.thunderbolt.probe.enable   bind tbt_nhi at boot to the Maple Ridge
#       NHI (pkgs.solnix.tbtNhiAliases, "pci8086,1138") with its forceattach
#       conf, and lay kernel/drv/amd64/tbt_nhi into the BE kernel tree.  At boot
#       the driver attaches and logs 'tbt_nhi0: NHI bound; connection manager
#       mode: ...' to /var/adm/messages (CE_NOTE).  The mode is the deliverable.
#       Default off: the driver is new and attaches a live TB controller, so a
#       fresh install does not auto-bind it.  Set it true per host (lixi) to run
#       the probe.  The firmware-CM register offset is a placeholder pending the
#       confirmed Maple Ridge NHI register doc, so a first run may report UNKNOWN;
#       that still proves the driver binds the NHI (NHI bound + a mode string).
#
# With the option off, nothing is laid in and no driver binds (the default-off
# promise).  The driver attaches only where an 8086,1138 NHI exists; elsewhere
# it never attaches.
{ config, lib, ... }:
{
  options.hardware.thunderbolt.probe = {
    enable = lib.mkEnableOption
      "the Thunderbolt/USB4 NHI probe (tbt_nhi): bind the Maple Ridge NHI and log SW-CM vs FW-CM at attach";
  };

  # The driver DB and kernel tree are composed in ./wireless-iwx.nix (the shared
  # system.build.{driversDb,kernelTree} block), which reads this option.  No
  # config here: the composition lives with the other hardware drivers so the
  # majors and aliases compose instead of overriding.
}
