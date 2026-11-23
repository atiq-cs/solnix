# The COSMIC session the live media's graphical installer (scripts/live/solnix-gui-start) runs:
# services.desktopManager.cosmic's packages (modules/config/desktop-cosmic.nix) minus the greeter (the live session is
# root's, started from the console), plus seatd, mesa, fonts, the terminal, and the installer itself.
{ pkgs }:
let s = pkgs.solnix; in {
  paths = with s; [ cosmic-comp cosmic-session cosmic-panel cosmic-applets cosmic-app-library cosmic-bg cosmic-files
    cosmic-launcher cosmic-notifications cosmic-osd cosmic-settings cosmic-settings-daemon cosmic-term cosmic-workspaces
    cosmic-idle cosmic-randr pop-launcher seatd mesa fira noto-sans noto-sans-mono cosmonaut-installer ];
}
