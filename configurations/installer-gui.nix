# configurations/installer-gui.nix -- the media store side of the graphical installer media: the full installer plus the
# COSMIC session and cosmonaut-installer (configurations/installer-gui-packages.nix). They go in the media STORE, never
# the ramdisk (its 700 MiB cap). The live counterpart is installer-live-gui.nix.
{ config, lib, pkgs, ... }:
let
  gui = import ./installer-gui-packages.nix { inherit pkgs; };
  # What the installer adds to base.nix on a machine that runs its desktop (solnix-engine's configuration_nix()).
  # Keep the two alike, or the install builds COSMIC from source where the cache does not serve it.
  # Its whole toplevel, not only its profile: the desktop's services run packages that no profile names. With the
  # media's own channel, registry and NIX_PATH settings: each default brings a copy of the source tree, which the media
  # must not carry (installer.nix). An install makes that copy itself.
  desktop = (import ../lib/eval-config.nix { inherit lib; } {
    inherit pkgs;
    modules = [ ./base.nix {
      nix = { inherit (config.nix) registry nixPath; channel.enable = config.nix.channel.enable; };
      hardware.graphics.i915.attachAtBoot = true;
      services.desktopManager.cosmic.enable = true;
      environment.systemPackages = [ pkgs.solnix.cosmic-initial-setup ];
    } ];
  }).config.system.build.toplevel;
in
{
  imports = [ ./installer.nix ];
  environment.systemPackages = gui.paths;
  inherit (gui) fonts;
  system.extraDependencies = [ desktop ];
}
