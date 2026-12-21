# services.gnome.gnome-keyring -- the Secret Service daemon for desktop sessions, NixOS's option name
# (nixos/modules/services/desktops/gnome/gnome-keyring.nix). DEFAULT OFF.
#
# Like NixOS: gnome-keyring and gcr go in the system closure, their share/dbus-1 is linked into
# /run/current-system/sw, so the session bus starts gnome-keyring-daemon on an app's first
# org.freedesktop.secrets call and gcr-prompter (org.gnome.keyring.SystemPrompter) when a keyring needs a
# password typed, and gnome-keyring is an xdg.portal backend (org.freedesktop.impl.portal.Secret).
#
# The login keyring is unlocked with the login password through pam_gnome_keyring, as on NixOS: greetd's
# session stack starts the daemon with it (./pam.nix), and cosmic-session's start-cosmic runs
# `gnome-keyring-daemon --start` to bring that daemon into the session.
#
# How this departs from NixOS, and why: NixOS sets security.pam.services.login.enableGnomeKeyring and
# greetd's stack includes login's; here it is greetd's own, since login is 32-bit (./pam.nix). There is no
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
    # libsecret ships secret-tool ($out/bin), the libsecret CLI for storing,
    # looking up and clearing Secret Service items.  It is the headless way to
    # test that the default collection is unlocked (docs/fingerprint-keyring-unlock.md's
    # maintainer test calls it) and to debug a keyring from a text login, so it
    # belongs on PATH wherever the Secret Service runs.
    environment.systemPackages = [ pkgs.solnix.gnome-keyring pkgs.solnix.gcr_3 pkgs.solnix.libsecret ];
    environment.pathsToLink = [ "/share/dbus-1" ];
    xdg.portal.extraPortals = [ pkgs.solnix.gnome-keyring ];
    security.pam.services.greetd.enableGnomeKeyring = lib.mkDefault true;
  };
}
