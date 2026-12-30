# lib/smf/home-map.nix -- the pure mapping from a user daemon definition to the
# `smf.services.<name>` value that supervises it.
#
# design-smf-init.md's home bridge (lane hmsmf1). Factored out of
# modules/config/home-services.nix so the mapping is a pure function of its
# inputs (no `config`, no `pkgs`) and can be unit-tested against the real SMF
# renderer with the same stand-in writers lib/smf/tests.nix uses. The module is
# then thin glue: it supplies `networkOnline` (the solnix network-online
# dependency group) and merges the per-user results into `smf.services`.

{ lib }:

let
  inherit (lib) mapAttrs' nameValuePair optional;
in
rec {
  # daemonToService: one user daemon -> the smf.services value that runs it as a
  # contract service under the user's method credential.
  #
  #   user          the username whose credential the method runs under.
  #   networkOnline the solnix network-online dependency group (config.smf.
  #                 networkOnline), injected so this stays pkgs/config-free.
  #   name          the daemon's attr name (used only for the description).
  #   d             the daemon submodule value (execStart, environment,
  #                 needsNetwork, workingDirectory).
  daemonToService = user: networkOnline: name: d: {
    enable = true;
    category = "application";
    description = "${name} (user daemon for ${user})";
    # contract: a long-running supervised daemon, restarted by svc.startd on
    # failure -- the SMF equivalent of systemd Restart=on-failure/always.
    model = "contract";
    user = user;
    start.exec = d.execStart;
    # :kill lets svc.startd tear the contract down; a simple daemon needs no
    # bespoke stop method (the default the system services use).
    stop.exec = ":kill";
    environment = d.environment;
    workingDirectory = d.workingDirectory;
    dependencies = optional d.needsNetwork networkOnline;
  };

  # userDaemons: a user's whole daemon set -> the smf.services fragment for it.
  # Service names are home-<user>-<name> so two users' same-named daemons never
  # collide in the flat smf.services namespace.
  userDaemons = user: networkOnline: daemons:
    mapAttrs'
      (name: d: nameValuePair "home-${user}-${name}"
        (daemonToService user networkOnline name d))
      daemons;
}
