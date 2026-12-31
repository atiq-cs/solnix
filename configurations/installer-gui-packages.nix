# The COSMIC session the live media's graphical installer (scripts/live/solnix-gui-start) runs:
# services.desktopManager.cosmic's packages (modules/config/desktop-cosmic.nix) minus the greeter (the live session is
# root's, with no login), plus seatd, greetd, mesa, and the installer itself.
# fonts: the faces libcosmic asks for by name (Open Sans for the interface, Noto Sans Mono for monospace) and the
# rest of what NixOS's cosmic.nix lists that is small (fira, Noto Sans), as fonts.* settings. Both installer-gui.nix
# and installer-live-gui.nix set them, so both evaluate the same fontconfig conf tree: in the media store it comes with
# /etc/fonts, and the live session names it in FONTCONFIG_FILE. Fonts reach programs through fontconfig, never the
# system profile (sw links only bin, sbin and the docs), so they are not in paths.
{ pkgs }:
let s = pkgs.solnix; in {
  paths = with s; [ cosmic-comp cosmic-session cosmic-panel cosmic-applets cosmic-app-library cosmic-bg cosmic-files
    cosmic-launcher cosmic-notifications cosmic-osd cosmic-settings cosmic-settings-daemon cosmic-term cosmic-workspaces
    cosmic-idle cosmic-randr cosmic-icons pop-icon-theme hicolor-icon-theme pop-launcher seatd greetd mesa
    cosmonaut-installer ];
  fonts = {
    packages = with s; [ open-sans noto-sans noto-sans-mono fira ];
    fontconfig.defaultFonts = {
      sansSerif = [ "Open Sans" "Noto Sans" ];
      serif = [ "Noto Sans" ];
      monospace = [ "Noto Sans Mono" ];
    };
  };
}
