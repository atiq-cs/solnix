# modules/config/ntp.nix -- services.ntp: the NTP daemon that disciplines the
# clock, the piece first-boot-defaults.nix's /etc/inet/ntp.conf was missing.
#
# illumos-gate dropped NTP from the core gate, so the proto-world ships no ntpd
# and no svc:/network/ntp manifest: solnix wrote the config but ran nothing, and
# the clock drifted free (lixi, 2026-12-17). This module packages OpenNTPD
# (pkgs/illumos/base-src.nix) and declares its own svc:/network/ntp, the native
# analog of NixOS's services.openntpd (which installs + runs + enables the
# daemon; solnix had only written the config).
#
# OpenNTPD runs privilege-separated: a root parent for the clock syscalls and an
# unprivileged `ntp` child chrooted to /var/empty for the network. It keeps drift
# at the compile-time /var/db/ntpd.drift (built with --localstatedir=/var); the
# start method makes both state dirs before launch.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.ntp;
  ntpd = pkgs.solnix.openntpd;
  uid = 30084;
in
{
  options.services.ntp = {
    enable = lib.mkEnableOption "the OpenNTPD time-sync daemon (svc:/network/ntp, reads /etc/inet/ntp.conf)";
  };

  config = lib.mkIf cfg.enable {
    # ntpctl for status checking, and so `which ntpd` works for an admin.
    environment.systemPackages = [ ntpd ];

    # The privsep account OpenNTPD drops to for its network child. uid == gid,
    # no login, home is the chroot. Follows the 30080+ system-user range
    # (dbus 30081, docker 30082, llama-cpp 30083).
    users.groups.ntp.gid = uid;
    users.users.ntp = {
      uid = uid; group = "ntp"; description = "OpenNTPD daemon user";
      home = "/var/empty"; shell = "/usr/bin/false"; hashedPassword = null;
    };

    smf.services.ntp = {
      enable = true;
      category = "network";
      description = "OpenNTPD network time daemon (disciplines the clock from /etc/inet/ntp.conf)";
      model = "contract";
      # ntpd -d runs in the foreground; the method backgrounds it (&) so the
      # contract tracks the daemon, as nix-daemon does. -f names solnix's
      # generated config (first-boot-defaults.nix). /var/empty is the privsep
      # chroot (0755 root-owned, the OpenNTPD requirement); /var/db holds the
      # drift file the parent writes.
      start.exec = "/usr/bin/bash -c ${lib.escapeShellArg
        "mkdir -p -m 0755 /var/empty && mkdir -p /var/db && ${ntpd}/sbin/ntpd -d -f /etc/inet/ntp.conf"} &";
      stop.exec = ":kill";
      # Needs an address, a route and DNS (pool.ntp.org resolves at start), plus
      # a writable /var for the drift file.
      requires = [ "svc:/milestone/name-services:default" "svc:/system/filesystem/local:default" ];
      dependencies = [ config.smf.networkOnline ];
    };
  };
}
