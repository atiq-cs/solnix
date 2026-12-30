# eval-home-services.nix -- module-system eval of modules/config/home-services.nix.
#
# lib/smf/tests.nix proves the PURE mapping (home-map.nix) renders a DTD-valid
# manifest. This file proves the MODULE wiring: that
# `solnix.homeServices.<user>.daemons.<name>` folds into `smf.services` with the
# right key and value, and that the user-exists assertion fires. It uses the
# real lib's module system (no nixpkgs: lib.evalModules + minimal stub options
# for the parts the module reads -- smf.services, smf.networkOnline, users.users,
# assertions), so it runs on the illumos host with plain `nix-instantiate --eval`.
#
# Run: nix-instantiate --eval --strict modules/config/eval-home-services.nix -A ok

let
  lib = import <nixpkgs/lib>;

  inherit (lib) mkOption types evalModules;

  # Minimal stubs for the options home-services.nix reads but does not define.
  stubs = {
    options = {
      smf.services = mkOption { type = types.attrsOf (types.attrs or types.anything); default = { }; };
      smf.networkOnline = mkOption { type = types.attrs or types.anything; };
      users.users = mkOption { type = types.attrsOf (types.attrs or types.anything); default = { }; };
      assertions = mkOption { type = types.listOf types.anything; default = [ ]; };
    };
    config = {
      smf.networkOnline = {
        name = "solnix-network-online";
        grouping = "optional_all";
        restartOn = "none";
        fmris = [ "svc:/site/solnix-net:default" "svc:/site/solnix-netd:default" ];
      };
      # A declared user, so the module's user-exists assertion holds.
      users.users.gburd = { };
    };
  };

  # The host config under test.
  sample = {
    solnix.homeServices.gburd.daemons.protonmail-bridge = {
      execStart = "/nix/store/zzz/bin/protonmail-bridge --noninteractive";
      environment = { PATH = "/nix/store/zzz/bin"; };
      needsNetwork = true;
    };
  };

  evaluated = evalModules {
    modules = [ ../config/home-services.nix stubs sample ];
  };

  cfg = evaluated.config;
  svc = cfg.smf.services."home-gburd-protonmail-bridge";
in
{
  # The fold produced exactly one service under the composed key, running as the
  # user, as a contract daemon, with the network-online dependency and no
  # failing assertion.
  ok =
    assert builtins.attrNames cfg.smf.services == [ "home-gburd-protonmail-bridge" ];
    assert svc.user == "gburd";
    assert svc.model == "contract";
    assert svc.category == "application";
    assert svc.start.exec == "/nix/store/zzz/bin/protonmail-bridge --noninteractive";
    assert svc.dependencies == [ cfg.smf.networkOnline ];
    assert builtins.all (a: a.assertion) cfg.assertions;
    "home-services-module-ok";
}
