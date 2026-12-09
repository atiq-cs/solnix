# modules/config/community/options.nix -- the solnix.io community opt-in (infra handoff 2026-10-28 §1,
# docs/design-telemetry-client.md §1). Private by default: with solnix.community.enable = false (the default)
# nothing below installs a service, sends a record or joins a swarm. Effective rule, implemented once here:
#   active(feature) = community.enable && <group>.enable && <feature>.enable
# The services (census.nix, cache-proxy.nix, seed.nix, builder.nix) read solnix.community.active.*.
{ config, lib, ... }:

let
  inherit (lib) mkOption types;
  cfg = config.solnix;
  on = d: mkOption { type = types.bool; default = true; description = d + " Only with solnix.community.enable = true."; };

  # solnix.privacy.enable (default true, set false to join) was the inverted form of solnix.community.enable.
  # mkChangedOptionModule keeps the old name working, as NixOS does for a changed option: it declares the old name
  # hidden and defines community.enable = !privacy.enable, so a config that sets both ways fails with conflicting
  # definitions. Its stock warning says only that the option "has a different type", so this wrapper swaps in a
  # text that names the inversion and the line to write instead.
  privacyRenamed = { options, ... }@args:
    let
      changed = lib.mkChangedOptionModule [ "solnix" "privacy" "enable" ] [ "solnix" "community" "enable" ]
        (config: !config.solnix.privacy.enable) args;
      warning = "solnix.privacy.enable (set in ${lib.showFiles options.solnix.privacy.enable.files}) is deprecated:"
        + " the switch was inverted and is now solnix.community.enable, default false."
        + " Write solnix.community.enable = true instead of solnix.privacy.enable = false,"
        + " and drop solnix.privacy.enable = true (private is the default).";
    in
    changed // { config = changed.config // { warnings = map (_: warning) changed.config.warnings; }; };
in
{
  imports = [ privacyRenamed ];

  options.solnix = {
    community.enable = mkOption {
      type = types.bool;
      default = false;
      description = "Join the solnix.io community cache: the daily census, seeding, and queue building, each also behind its own switch below.";
    };
    telemetry.enable = on "Group switch for everything that reports to telemetry.solnix.io.";
    telemetry.census = {
      enable = on "The anonymous daily platform census (arch, flavour, host kind; the edge derives the country and drops the IP).";
      endpoint = mkOption {
        type = types.nullOr types.str;
        default = "https://telemetry.solnix.io/api/v1/census";
        description = "Census ingest URL. null = build the record but never send it.";
      };
      hostKind = mkOption {
        type = types.enum [ "server" "laptop" "workstation" ];
        default = "server";
        description = "The census :host-kind (a closed vocabulary, so it cannot fingerprint).";
      };
      location = mkOption {
        default = null;
        description = ''
          A location the operator chooses to volunteer (never derived on the host). Unset = none is sent and the
          edge derives the country. When set, the edge skips GeoIP and stores exactly this.
        '';
        type = types.nullOr (types.submodule {
          options.country = mkOption { type = types.str; example = "US"; description = "ISO 3166-1 alpha-2."; };
          options.region = mkOption { type = types.nullOr types.str; default = null; example = "MA"; description = "ISO 3166-2 subdivision code: the part after \"US-\"."; };
          options.locality = mkOption { type = types.nullOr types.str; default = null; description = "Free text, at most 64 printable ASCII characters, no \" or \\."; };
        });
      };
      advisories = mkOption {
        type = types.bool;
        default = false;
        description = ''
          Ask the census reply for solnix.io's CVE advisory feed (one more boolean in the record, "advisories": true). The
          host fetches the public feed when it changed, verifies its sha256, and matches it against its own store paths
          locally; nothing about the result is sent. Adds the solnix-advisories command and one census-log line a day.
          Only while the census itself is active.
        '';
      };
    };
    cache.seed.enable = on "Seed what this host fetched or built over BitTorrent (tracker.solnix.io; peers see this host's IP).";
    cache.build.enable = on "Build solnix.io's queued packages in idle time.";
    builder = {
      enable = mkOption { type = types.bool; default = false; description = "Identified builder: send this host's ssh-ed25519 identity (a separate, stronger opt-in)."; };
      contactEmail = mkOption { type = types.nullOr (types.strMatching "[^@[:space:]\"]+@[^@[:space:]\"]+"); default = null; description = "Optional contact address, sent only in the builder enrolment record."; };
      # bzone1 (2026-10-30): build as an unprivileged, isolated identity. "zone" = the queue builder AND its nix-daemon
      # in their own zone (builder-zone.nix): on illumos (sandbox = false) build code runs as the daemon's nixbld users
      # in the daemon's zone, so only a zone with its own daemon and store keeps a recipe from the host. "none" = the
      # global-zone service (builder.nix), root in a capped project.
      #
      # Default to "zone" for a host that drains the PUBLIC queue (cache.build.enable) and is not an enrolled identity
      # builder. illumos has no Linux build sandbox (nix.conf sandbox = false), so an untrusted recipe from the queue
      # otherwise runs as root-adjacent nixbld in the host's global zone with the whole filesystem and network in view;
      # a zone with its own daemon and store is the illumos sandbox (SOLNIX-TEAM-REPORT F5). An enrolled builder
      # (builder.enable) must stay "none": its service reads the host identity key to sign queue requests, which the
      # zone's untrusted user cannot (see builder.nix idk and queueAuth). A trusted private build host sets none by hand.
      isolation = mkOption { type = types.enum [ "none" "zone" ];
        default = if cfg.community.active.build && !cfg.community.active.builder then "zone" else "none";
        defaultText = lib.literalExpression ''if solnix.community.active.build && !solnix.community.active.builder then "zone" else "none"'';
        description = "Where the queue builder runs: none (global zone, root) or zone (its own zone, an untrusted user)."; };
      shortId = mkOption { type = types.nullOr (types.strMatching "[a-z0-9]{4,12}"); default = null;
        description = "The builder's short id (infra assigns one per enrolled builder key); the zone user is solnix-builder-<shortId>."; };
      identityKeyFile = mkOption { type = types.str; default = "/etc/ssh/ssh_host_ed25519_key"; description = "The builder identity: the host's own ssh-ed25519 key (kept in sops off the host)."; };
    };
    community.active = mkOption {
      readOnly = true;
      internal = true;
      default = let p = cfg.community.enable; in {
        census = p && cfg.telemetry.enable && cfg.telemetry.census.enable;
        seed = p && cfg.cache.seed.enable;
        build = p && cfg.cache.build.enable;
        builder = p && cfg.builder.enable;
      };
      description = "The effective feature switches (solnix.community.enable applied).";
    };
  };
}
