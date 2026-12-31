# configurations/installer-live-gui.nix -- the live ramdisk of the graphical installer media: installer-live plus
# solnix-gui-start (a root COSMIC session with the installer started in it), the service that runs it at boot, and the
# installer's daemon, disabled until then. The COSMIC and installer paths are named as STRINGS
# (unsafeDiscardStringContext): they come from the media store at run time, so the ramdisk closure gains only the script.
# As NixOS's graphical ISO, the media boots into the desktop. i915 is bound at boot, as on an installed desktop
# (hardware.graphics.i915.attachAtBoot); a machine without a supported GPU, or one booted with the menu's text item
# (scripts/make-iso-usb.sh, NixOS's nomodeset entry), stays on the text console and says why.
{ config, lib, pkgs, ... }:
let
  s = pkgs.solnix;
  gui = import ./installer-gui-packages.nix { inherit pkgs; };
  str = p: builtins.unsafeDiscardStringContext "${p}";
  # The same fonts.* settings as installer-gui.nix give the same conf tree, which is in the media store's closure.
  fontsConf = config.system.build.fontconfigConf;
  start = pkgs.writeScript "solnix-gui-start" (builtins.replaceStrings
    [ "@guiPaths@" "@fontsConf@" "@startCosmic@" "@seatd@" "@greetd@" "@chvt@" "@installer@" ]
    [ (lib.concatMapStringsSep " " str (gui.paths ++ [ fontsConf ])) "${str fontsConf}/etc/fonts/fonts.conf"
      "${str s.cosmic-session}/bin/start-cosmic" "${str s.seatd}/bin/seatd"
      "${str s.greetd}/bin/greetd" "${s.solnix-chvt}/bin/solnix-chvt" (str s.cosmonaut-installer) ]
    (builtins.readFile ../scripts/live/solnix-gui-start));
in
{
  imports = [ ./installer-live.nix ];
  solnix.installer.gui = { enable = true; fromMediaStore = true; };
  hardware.graphics.i915.attachAtBoot = true;
  environment.systemPackages = [ (pkgs.runCommand "solnix-gui-start-bin" { } "mkdir -p $out/bin; ln -s ${start} $out/bin/solnix-gui-start") ];
  # fontconfig and the fonts stay out of the ramdisk; the session gets them from the media store.
  fonts = gui.fonts // { fontconfig = gui.fonts.fontconfig // { enable = false; }; };

  # Transient, in the background: the session may run for hours, and its end is not a failure to restart.
  smf.services.solnix-gui = {
    enable = true;
    category = "site";
    description = "solnix graphical installer session";
    model = "transient";
    requires = [ "svc:/site/solnix-live:default" "svc:/system/dbus:default" ];
    start.exec = "/usr/bin/bash -c ${lib.escapeShellArg "${start} --service &"}";
    stop.exec = ":true";
  };
}
