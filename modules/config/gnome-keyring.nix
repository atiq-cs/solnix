# services.gnome.gnome-keyring -- the Secret Service daemon for desktop sessions, NixOS's option name
# (nixos/modules/services/desktops/gnome/gnome-keyring.nix). DEFAULT OFF.
#
# Like NixOS: gnome-keyring and gcr go in the system closure, their share/dbus-1 is linked into
# /run/current-system/sw, so the session bus starts gnome-keyring-daemon on an app's first
# org.freedesktop.secrets call and gcr-prompter (org.gnome.keyring.SystemPrompter) to ask for the new
# login keyring's password, and gnome-keyring is an xdg.portal backend (org.freedesktop.impl.portal.Secret).
#
# How this departs from NixOS, and why: there is no PAM module for it here (NixOS sets
# security.pam.services.login.enableGnomeKeyring), so the login keyring is not unlocked by the login
# password: the prompter asks for its password on the session's first use. There is no
# security.wrappers capability wrapper (NixOS: cap_ipc_lock, so the daemon can mlock its secrets): the
# illumos analogue is the proc_lock_memory privilege, which a user session does not have; the daemon then
# keeps secrets in ordinary memory and says so in its log, as it does on NixOS without the wrapper.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.gnome.gnome-keyring;
in
{
  options.services.gnome.gnome-keyring.enable = lib.mkEnableOption ''
    GNOME Keyring daemon, a service designed to take care of the user's security credentials,
    such as user names and passwords
  '';

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ pkgs.solnix.gnome-keyring pkgs.solnix.gcr_3 ];
    environment.pathsToLink = [ "/share/dbus-1" ];
    xdg.portal.extraPortals = [ pkgs.solnix.gnome-keyring ];
  };
}
