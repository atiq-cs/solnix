{ config, lib, pkgs, ... }:
# modules/config/tmp-age.nix: age out /var/tmp, as NixOS does.
#
# NixOS ships systemd's tmpfiles.d/tmp.conf unchanged (`q /var/tmp 1777 root root 30d`) and runs
# systemd-tmpfiles --clean 15 minutes after boot and then every 24 hours
# (systemd-tmpfiles-clean.timer: OnBootSec=15min, OnUnitActiveSec=1d).  illumos has nothing of the
# kind, so /var/tmp only grows: nix-build logs, editor swap files, and build trees stay for good.
# svc:/site/solnix-tmp-age is a contract loop (./tmp-age.pl) on the same schedule with the same
# rules; the script's header and docs/var-tmp-aging.md list them and the three departures.
#
# NixOS has no option for this age (one overrides the tmpfiles rule), so the option is solnix's
# own, shaped like solnix.coreadm.prune.  /tmp needs nothing: it is swap-backed and empty at boot.
let
  cfg = config.solnix.varTmp.prune;
in
{
  options.solnix.varTmp.prune = {
    enable = lib.mkOption { type = lib.types.bool; default = true;
      description = "Remove old files from /var/tmp (solnix-tmp-age), as systemd-tmpfiles does on NixOS."; };
    maxAgeDays = lib.mkOption { type = lib.types.ints.positive; default = 30;
      description = ''
        Remove a file from /var/tmp when it was last read, written, and changed more than this many
        days ago, and a directory when it is also empty (NixOS: 30 days).
      ''; };
  };

  config.smf.services.solnix-tmp-age = lib.mkIf cfg.enable {
    enable = true;
    category = "site";
    description = "solnix /var/tmp aging (files unused for ${toString cfg.maxAgeDays} days)";
    model = "contract";
    requires = [ "svc:/system/filesystem/local:default" ];
    start.exec = "${pkgs.solnix.perl}/bin/perl ${./tmp-age.pl} --delay 900 --every 86400 /var/tmp ${toString (cfg.maxAgeDays * 86400)} &";
    stop.exec = ":kill";
  };
}
