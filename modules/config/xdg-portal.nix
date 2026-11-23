# xdg.portal -- the XDG desktop portal, NixOS's option names (nixos/modules/config/xdg/portal.nix). DEFAULT OFF.
#
# Like NixOS: the frontend (xdg-desktop-portal) and every package in extraPortals go in the system closure,
# their share/xdg-desktop-portal and share/dbus-1 are linked into /run/current-system/sw, the frontend finds the
# backends' *.portal files through NIX_XDG_DESKTOP_PORTAL_DIR (nixpkgs' nix-pkgdatadir-env.patch, which the
# solnix package carries too), and xdg.portal.config writes /etc/xdg/xdg-desktop-portal/<desktop>-portals.conf.
# The session bus activates the frontend and the backends from sw/share/dbus-1/services, which it finds on
# XDG_DATA_DIRS (dbus's standard session service dirs).
#
# How this departs from NixOS, and why: there is no systemd, so no systemd.packages (the user units the
# packages ship are not installed); the session bus starts each portal on its first call instead, which is
# what NixOS does too for D-Bus activation without systemd's user manager. xdgOpenUsePortal is not offered:
# solnix has no xdg-open wrapper that reads it.
{ config, lib, pkgs, ... }:
let
  cfg = config.xdg.portal;
  inherit (lib) mkOption mkEnableOption mkIf types;
  packages = [ cfg.package ] ++ cfg.extraPortals;
in
{
  options.xdg.portal = {
    enable = mkEnableOption "the XDG desktop portal (xdg-desktop-portal)";
    package = mkOption {
      type = types.package;
      default = pkgs.solnix.xdg-desktop-portal;
      defaultText = lib.literalExpression "pkgs.solnix.xdg-desktop-portal";
      description = "The portal frontend (NixOS: pkgs.xdg-desktop-portal).";
    };
    extraPortals = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Portal backends (packages with share/xdg-desktop-portal/portals/*.portal), e.g. xdg-desktop-portal-cosmic.";
    };
    config = mkOption {
      # NixOS's associationOptions: a list becomes the ;-separated value portals.conf reads
      type = types.attrsOf (types.attrsOf (types.coercedTo (types.either (types.listOf types.str) types.str)
        (x: lib.concatStringsSep ";" (lib.toList x)) types.str));
      default = { };
      example = { common.default = [ "cosmic" ]; };
      description = ''
        Sets which backend serves which portal interface, per desktop: each attribute becomes
        /etc/xdg/xdg-desktop-portal/<desktop>-portals.conf (common: portals.conf) with a [preferred] section.
      '';
    };
    configPackages = mkOption {
      type = types.listOf types.package;
      default = [ ];
      description = "Packages whose share/xdg-desktop-portal/<desktop>-portals.conf the frontend reads (e.g. the desktop's own).";
    };
  };

  config = mkIf cfg.enable {
    assertions = [ {
      assertion = cfg.extraPortals != [ ];
      message = "xdg.portal.enable needs a portal implementation in xdg.portal.extraPortals, such as xdg-desktop-portal-cosmic.";
    } ];
    environment.systemPackages = packages ++ cfg.configPackages;
    environment.pathsToLink = [ "/share/xdg-desktop-portal" "/share/applications" "/share/dbus-1" ];
    environment.sessionVariables.NIX_XDG_DESKTOP_PORTAL_DIR = "/run/current-system/sw/share/xdg-desktop-portal/portals";
    environment.generatedEtc = lib.concatMapAttrs (desktop: conf: lib.optionalAttrs (conf != { }) {
      "xdg/xdg-desktop-portal/${lib.optionalString (desktop != "common") "${desktop}-"}portals.conf" =
        lib.generators.toINI { } { preferred = conf; };
    }) cfg.config;
  };
}
