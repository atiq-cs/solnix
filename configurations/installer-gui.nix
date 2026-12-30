# configurations/installer-gui.nix -- the media store side of the graphical installer media: the full installer plus the
# COSMIC session and cosmonaut-installer (configurations/installer-gui-packages.nix). They go in the media STORE, never
# the ramdisk (its 700 MiB cap). The live counterpart is installer-live-gui.nix. No i915.attachAtBoot: the media binds
# no GPU at boot (hardware.graphics.onMedia); the attach is solnix-gui-start's, at run time, EXPERIMENTAL.
{ pkgs, ... }:
let gui = import ./installer-gui-packages.nix { inherit pkgs; }; in
{
  imports = [ ./installer.nix ];
  environment.systemPackages = gui.paths;
  inherit (gui) fonts;
}
