{ config, lib, ... }:
# modules/config/nix-gc.nix: nix.gc.{automatic,dates,options}, automatic garbage collection of the
# store, NixOS's services/misc/nix-gc.nix on SMF.
#
# NixOS runs `nix-collect-garbage <options>` from a systemd timer.  illumos has no timers and SMF has
# no periodic service model, so svc:/system/nix-gc is a contract loop (./nix-gc.sh) that wakes once a
# minute and collects when one of `dates` came due.  It is always "persistent" (NixOS's default): a
# run missed while the machine was off happens at the next start.
#
# The one departure from NixOS: around the collection the service calls reap-be
# (modules/system/activation/reap-be.sh).  A deleted generation's boot entry costs NixOS nothing; a
# deleted generation's boot environment holds disk space, so it is destroyed here, and a boot
# environment that stays keeps its store closure.
#
# `dates` takes a subset of systemd.time(7), because nothing here parses calendar events:
#   "hourly" "daily" "weekly" "monthly" "HH:MM" "Mon HH:MM" (Mon Tue Wed Thu Fri Sat Sun)
# Anything else fails the build (an assertion), rather than be scheduled as something it is not.
let
  cfg = config.nix.gc;
  dates = lib.toList cfg.dates;
  days = { Mon = 1; Tue = 2; Wed = 3; Thu = 4; Fri = 5; Sat = 6; Sun = 7; };

  # one `dates` entry -> the spec nix-gc.sh reads (see its header), or null when it is not in the subset
  specOf = s:
    let
      hm = builtins.match "(([A-Z][a-z][a-z]) )?([0-9][0-9]):([0-9][0-9])" s;
      day = builtins.elemAt hm 1;
      h = lib.toIntBase10 (builtins.elemAt hm 2);
      m = lib.toIntBase10 (builtins.elemAt hm 3);
      secs = toString (h * 3600 + m * 60);
    in
    if s == "hourly" then "h"
    else if s == "daily" then "d:0"
    else if s == "weekly" then "w:1:0"
    else if s == "monthly" then "m"
    else if hm == null || h > 23 || m > 59 || (day != null && !(days ? ${day})) then null
    else if day == null then "d:${secs}"
    else "w:${toString days.${day}}:${secs}";
  bad = builtins.filter (s: specOf s == null) dates;

in
{
  options.nix.gc = {
    automatic = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Automatically run the garbage collector at the times in nix.gc.dates.";
    };
    dates = lib.mkOption {
      type = with lib.types; either singleLineStr (listOf str);
      default = [ "03:15" ];
      example = [ "weekly" "Sat 04:30" ];
      description = ''
        When to collect, in local time.  One or more of: "hourly", "daily", "weekly" (Monday
        00:00), "monthly" (the first, 00:00), "HH:MM" (every day), "Mon HH:MM" (that weekday;
        Mon Tue Wed Thu Fri Sat Sun).  This is a subset of the systemd.time(7) calendar events
        NixOS accepts; any other form fails the build.  A run missed while the machine was off
        happens when it next starts.
      '';
    };
    options = lib.mkOption {
      type = lib.types.singleLineStr;
      default = "";
      example = "--delete-older-than 30d";
      description = ''
        Options given to nix-collect-garbage when it runs automatically.  With none it removes
        only what no generation refers to.  "--delete-older-than 30d" also deletes the
        generations of every profile that are older than that (never the current one), and
        with them their boot environments; see docs/store-and-be-retention.md.
      '';
    };
  };

  config = lib.mkIf cfg.automatic {
    assertions = [
      { assertion = config.nix.enable;
        message = "nix.gc.automatic requires nix.enable"; }
      { assertion = bad == [ ] && dates != [ ];
        message = "nix.gc.dates: cannot schedule ${if dates == [ ] then "an empty list" else lib.concatMapStringsSep ", " (s: "\"${s}\"") bad}."
          + "  solnix has no systemd timers; it accepts \"hourly\", \"daily\", \"weekly\", \"monthly\","
          + " \"HH:MM\" and \"Mon HH:MM\" (Mon Tue Wed Thu Fri Sat Sun)."; }
    ];

    smf.services.nix-gc = {
      enable = true;
      category = "system";
      description = "Nix garbage collector (nix.gc)";
      model = "contract";
      requires = [ "svc:/system/filesystem/local:default" ];
      environment = {
        NIX_GC_DATES = lib.concatStringsSep " " (map (s: toString (specOf s)) dates);
        # Shell text, run with sh -c: the options are interpolated as NixOS interpolates them into its
        # unit's script (its example computes --max-freed with shell arithmetic).
        NIX_GC_COLLECT = "${config.nix.package}/bin/nix-collect-garbage ${cfg.options}";
      };
      start.exec = "/sbin/sh ${./nix-gc.sh} &";
      stop.exec = ":kill";
    };
  };
}
