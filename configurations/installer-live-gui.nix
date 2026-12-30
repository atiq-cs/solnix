# configurations/installer-live-gui.nix -- the live ramdisk of the graphical installer media: installer-live plus
# solnix-gui-start (an EXPERIMENTAL runtime i915 attach, then a root COSMIC session with the installer started in it)
# and the installer's daemon, disabled until then. The COSMIC and installer paths are named as STRINGS
# (unsafeDiscardStringContext): they come from the media store at run time, so the ramdisk closure gains only the script.
# NixOS's graphical ISO autologins its live user into the desktop at boot; here the desktop needs the GPU attach first,
# which is not safe to run unasked, so the session starts when the operator runs solnix-gui-start (the console says so).
{ config, lib, pkgs, ... }:
let
  s = pkgs.solnix;
  gui = import ./installer-gui-packages.nix { inherit pkgs; };
  str = p: builtins.unsafeDiscardStringContext "${p}";
  # The same fonts.* settings as installer-gui.nix give the same conf tree, which is in the media store's closure.
  fontsConf = config.system.build.fontconfigConf;
  start = pkgs.writeScript "solnix-gui-start" (builtins.replaceStrings
    [ "@guiPaths@" "@fontsConf@" "@startCosmic@" "@seatd@" "@installer@" "@aliases@" ]
    [ (lib.concatMapStringsSep " " str (gui.paths ++ [ fontsConf ])) "${str fontsConf}/etc/fonts/fonts.conf"
      "${str s.cosmic-session}/bin/start-cosmic" "${str s.seatd}/bin/seatd"
      (str s.cosmonaut-installer) (lib.concatStringsSep " " s.i915Aliases) ]
    (builtins.readFile ../scripts/live/solnix-gui-start));
in
{
  imports = [ ./installer-live.nix ];
  solnix.installer.gui = { enable = true; fromMediaStore = true; };
  environment.systemPackages = [ (pkgs.runCommand "solnix-gui-start-bin" { } "mkdir -p $out/bin; ln -s ${start} $out/bin/solnix-gui-start") ];
  # fontconfig and the fonts stay out of the ramdisk; the session gets them from the media store.
  fonts = gui.fonts // { fontconfig = gui.fonts.fontconfig // { enable = false; }; };
}
