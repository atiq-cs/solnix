# services.desktopManager.cosmic -- the COSMIC desktop on illumos, NixOS's
# option name (nixos/modules/services/desktop-managers/cosmic.nix). DEFAULT OFF.
#
# Like NixOS: the COSMIC packages go in the system closure (environment.systemPackages),
# with the fonts COSMIC defaults to (Fira, Noto, Open Sans) and its icon themes, and the
# greeter is cosmic-greeter under greetd (services.displayManager.cosmic-greeter). How
# this departs from NixOS, and why (illumos has no systemd or logind):
#   * SMF services instead of systemd units: greetd, cosmic-greeter-daemon, the
#     system bus is illumos's own dbus service, and a seatd daemon (NixOS without logind).
#   * PAM is illumos libpam: both services fall to the stock pam.conf "other" stack.
#   * /dev/dri as NixOS: renderD* 0666 for everyone (minor_perm, modules/config/wireless-iwx.nix drmPerms);
#     card* 0600 root, opened for the compositor by seatd (root) through libseat, as logind does on NixOS.
#   * no xdg-desktop-portal-cosmic (it needs GStreamer). Sound is PipeWire + WirePlumber + pipewire-pulse
#     (services.pipewire, ./pipewire.nix), on by default as NixOS's graphical-desktop.nix does, over the
#     illumos audio(4I) OSS backend; cosmic-settings-daemon's audio server is its client.
#   * the session does not start the cosmic-greeter screen locker (no logind Lock signal; cosmic-apps-src-fixup.py).
#   * cosmic-store only if flatpak were available (as NixOS); it is not, so it is off.
#
# It REFUSES to enable unless hardware.graphics.i915.attachAtBoot: a card0 opener
# before i915 stage B passes is what src/drm-port/i915/STAGED-ATTACH-PLAN.md forbids.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.desktopManager.cosmic;
  inherit (lib) mkOption mkEnableOption types mkIf;
  s = pkgs.solnix;
  mesa = s.mesa;
  greeterUid = 30080;   # NixOS: isSystemUser (dynamic); here a fixed system uid
in
{
  options.services.desktopManager.cosmic = {
    enable = mkEnableOption "the COSMIC desktop environment (needs i915 attached at boot)";
    packages = mkOption {
      type = types.listOf types.package;
      default = with s; [
        cosmic-comp cosmic-session cosmic-panel cosmic-applets cosmic-launcher cosmic-app-library
        cosmic-notifications cosmic-osd cosmic-settings-daemon cosmic-bg cosmic-workspaces cosmic-idle cosmic-randr
        cosmic-settings cosmic-files cosmic-edit cosmic-term cosmic-screenshot cosmic-greeter
        dbus cosmic-icons pop-icon-theme hicolor-icon-theme
      ];
      description = "The COSMIC packages installed (NixOS: the core list plus the optional apps).";
    };
    fonts = mkOption {
      type = types.listOf types.package;
      default = with s; [ fira noto-sans noto-sans-mono open-sans dejavu-fonts freefont-ttf gyre-fonts liberation-fonts
        noto-fonts-cjk-sans noto-fonts-cjk-serif noto-fonts-color-emoji ];
      # not yet: unifont (nixpkgs builds it from source) and all of noto-fonts (noto-sans + noto-sans-mono stand in)
      description = "Fonts on the fontconfig path (NixOS: fonts.packages = [ fira noto-fonts open-sans ] + fonts.enableDefaultPackages).";
    };
    xwayland.enable = mkOption {
      type = types.bool;
      default = true;
      description = "Xwayland support for the COSMIC compositor: X11 apps in the session (NixOS: the same option, default on).";
    };
    greeter = mkOption {
      type = types.bool;
      default = true;
      description = "Start cosmic-greeter under greetd at boot (NixOS: services.displayManager.cosmic-greeter).";
    };
    vt = mkOption {
      type = types.int;
      default = 7;
      description = "Virtual console greetd runs on (/dev/vt/N; vt(4I) keeps VT 1 for the system console).";
    };
    drmDevice = mkOption {
      type = types.str;
      default = "/dev/dri/card0";
      description = "DRM node the compositor drives (COSMIC_RENDER_DEVICE / smithay's DRM backend).";
    };
    drmAllowDevices = mkOption {
      type = types.listOf types.str;
      default = if config.hardware.graphics.nvidia.drm then [ "card0" ] else [ ];
      defaultText = lib.literalExpression ''if config.hardware.graphics.nvidia.drm then [ "card0" ] else [ ]'';
      example = [ "card0" "card1" ];
      description = ''
        COSMIC_DRM_ALLOW_DEVICES for the greeter's and the session's cosmic-comp: the /dev/dri
        nodes (bare names) the compositor may open; [ ] sets nothing, so it opens every card.
        With nvidia.drm it is card0 only, so nothing opens card1 and the dGPU stays off;
        hardware.graphics.nvidia.extendDesktop adds card1 for the session (not the greeter).
        cosmic-comp skips an unlisted card only if it resolves as a DRM node, which card1
        does with nvidia-drm's minor fix (nvidia_drm_minor.h, the same build).
      '';
    };
  };

  config = mkIf cfg.enable (import ./desktop-cosmic-config.nix { inherit config lib pkgs cfg s mesa greeterUid; });
}
