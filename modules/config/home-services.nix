# modules/config/home-services.nix -- the solnix bridge for a user's background
# services, the illumos analog of NixOS's per-user systemd (`user@UID.service`
# supervising a home-manager `systemd.user` unit set).
#
# WHY THIS EXISTS: a solnix daily driver needs the same long-running user
# daemons a NixOS home runs (protonmail-bridge, unison watchers, ...). On NixOS
# those are home-manager `systemd.user.services`, started by the user's own
# systemd instance. illumos has no systemd and no per-user service repository,
# so the faithful analog is a SYSTEM SMF service that runs the daemon under a
# `method_credential user=<username>`. SMF already gives us contract-based
# restart, a method environment, and network dependencies, so this module is a
# thin fold of `solnix.homeServices.<user>.daemons.<name>` onto the existing
# `smf.services` option (modules/system/boot/init/smf.nix): no new activation
# path, and the manifest it emits passes the same build-time DTD gate.
#
# SCOPE (Phase 1 slice, lane hmsmf1): the DAEMON half only. A daemon is a
# long-running `Type=simple` systemd.user service (protonmail-bridge, unison
# watchers). The TIMER half (vdirsyncer, borgmatic, nix-index, hub-push, the
# unison ff-helper) maps to the illumos per-user crontab and is deliberately
# left for a follow-up: see docs/design-smf-init.md and the lane PLAN. The GUI
# daemons (vorta, keybase-gui) and FUSE (kbfs) do not map at all until the
# display stack / a FUSE port exists.
#
# WHAT DOES NOT CARRY OVER: every systemd sandbox key (Protect*, Restrict*,
# NoNewPrivileges, UMask, namespaces) has no per-unit illumos analog and is
# dropped. illumos confines a service with privileges(5) and zones, not a
# per-unit namespace, and none of the maintainer's daemons depends on the
# sandbox for correctness. `Restart=on-failure`/`always` both map to SMF's
# default contract restart; `RestartSec` has no direct knob and is dropped (SMF
# backs off on repeated failures on its own).

{ config, lib, ... }:

let
  inherit (lib)
    mkOption
    types
    mkIf
    concatMapAttrs
    ;

  cfg = config.solnix.homeServices;

  # The pure daemon -> smf.services mapping (unit-tested in lib/smf/tests.nix).
  homeMap = import ../../lib/smf/home-map.nix { inherit lib; };

  # A single user daemon. Only the fields that map cleanly onto SMF; the systemd
  # sandbox surface is intentionally absent (see the module header).
  daemonType = types.submodule {
    options = {
      execStart = mkOption {
        type = types.str;
        example = "\${pkgs.protonmail-bridge}/bin/protonmail-bridge --noninteractive";
        description = ''
          The command to run, an absolute store path plus flags. The systemd.user
          `Service.ExecStart`, verbatim. Runs under the user's method credential.
        '';
      };
      environment = mkOption {
        type = types.attrsOf types.str;
        default = { };
        example = { PATH = "/nix/store/.../bin"; };
        description = ''
          Environment for the method (SMF method_environment). The usual carry
          from a systemd.user unit's `Service.Environment`, e.g. a PATH the
          daemon needs for its helpers.
        '';
      };
      needsNetwork = mkOption {
        type = types.bool;
        default = false;
        description = ''
          The daemon needs the network (an address, a route, DNS) at start.
          Maps a systemd.user `After = [ "network-online.target" ]` onto
          solnix's network-online dependency group (config.smf.networkOnline).
        '';
      };
      workingDirectory = mkOption {
        type = types.nullOr types.str;
        default = null;
        description = "Working directory for the method (SMF method_context).";
      };
    };
  };

in
{
  options.solnix.homeServices = mkOption {
    default = { };
    description = ''
      Per-user background services, the solnix analog of a home-manager
      `systemd.user` unit set. Keyed by username; each user declares `daemons`
      (long-running services) that become system SMF services running under
      that user's credential. See the module header for the mapping and the
      deliberate limits (no sandbox keys, daemon half only).
    '';
    type = types.attrsOf (types.submodule {
      options.daemons = mkOption {
        type = types.attrsOf daemonType;
        default = { };
        description = "Long-running user daemons, each a systemd.user simple service.";
      };
    });
  };

  config = mkIf (cfg != { }) {
    # Fold every user's daemons into smf.services. concatMapAttrs merges the
    # per-user attrsets; the home-<user>-<name> keys keep them distinct.
    smf.services = concatMapAttrs
      (user: ucfg: homeMap.userDaemons user config.smf.networkOnline ucfg.daemons)
      cfg;

    # A declared daemon's user must be a declared user: an SMF method_credential
    # for a user absent from /etc/passwd fails the method at run time (svc.startd
    # SMF_EXIT_ERR_CONFIG), which is a boot-time surprise we catch at build.
    assertions = lib.mapAttrsToList
      (user: _: {
        assertion = config.users.users ? ${user};
        message =
          "solnix.homeServices.${user} names a user with no users.users.${user} "
          + "entry; its SMF method_credential would have no passwd line.";
      })
      cfg;
  };
}
