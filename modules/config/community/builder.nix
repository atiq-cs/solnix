# modules/config/community/builder.nix -- solnix-builder, the idle-time solnix.io queue drainer (solnix-builder.sh).
# An SMF contract loop, root (it reads the 0600 bearer; root's nix builds in its own process tree, so the cap covers them),
# started in its own project `solnix-builder` with a CPU cap (project.cpu-cap, resource_controls(7)), every build under
# nice. Each tick it sizes itself from the CPUs other work leaves idle: up to parallelJobs jobs of coresPerJob cores
# (nix.settings.max-jobs/cores, per tick). It only claims a job it has already rebuilt identical to the served NAR.
# profile = "idle" (default): one job, four CPUs, nothing while 2 CPUs are busy, 10-30 min apart (as before qbuild4).
# profile = "opportunistic" (a machine someone uses): 2-core jobs in 2/3 of the CPUs other work leaves idle, a kernel cpu-cap at
#   2/3 of the machine (so running builds yield when the user gets busy), nice 19, 2-10 min apart while it has work.
# profile = "dedicated" (a build host): every idle CPU in 4-core jobs, no cap, back to back (10-30 s) while it has work,
#   2-5 min apart when the queue has nothing it can do.
# Without /var/lib/solnix/build-queue-bearer it never claims.
# publish (fleet3): a served row whose out is not on cache.solnix.io yet is built here and submitted with this host's own
# builder id and key (agentId; solnix.builder.identityKeyFile, root-only, never in the store), through the gates in
# scripts/ (pre-submit-check.sh --leaf, cache-submit.py). On by default for a dedicated, identified builder (a solnix host, the aarch64 host).
# evalAnchored (fleet4, protocol v2 (B); M3): a queue job whose pname and version are what packages.<system>.<attr> evaluates to
# at the head of main (or 26.11) is built and proposed with an `eval` anchor (pre-submit-check.sh --eval), a served row or not;
# the row is the fallback. Off by default; dry runs it up to the /begin.
#
# queueAuth (fleet6, infra R7/R8; 2026-12-17): an identified builder (solnix.builder.enable, isolation = "none") signs each
# queue request with its enrolled host key (sshsig), the default now that infra authorises any enrolled, non-revoked key on
# claim/heartbeat/complete (any tier, including a self-enrolled tier 0). No shared bearer is placed on such a host, and it
# also registers its egress address. The bearer path (queueAuth = "bearer") remains for a host that is not an enrolled
# builder: one shared X-Solnix-Build secret (infra 2026-10-28), sops solnix secrets/build-queue-bearer.yaml key
# `build-queue-bearer`, NEVER in the store, placed root-only by the operator (see docs/community-features.md). submit and
# publish keep their higher-tier gate, so sshsig alone claims and builds but cannot put bytes in the served cache.
{ config, lib, pkgs, solnixSystem, ... }:

let
  a = config.solnix.community.active;
  cfg = config.solnix.cache.build;
  st = "/var/lib/solnix/builder";
  s = pkgs.solnix;
  # git: nix 2.24 runs the git CLI to fetch the builder's git+https flake (BUILDER_FLAKE, solnix main)
  # openssl: cache-submit.py signs with `openssl pkeyutl`
  path = "${s.jq}/bin:${s.nixChain.curl}/bin:${config.nix.package}/bin:${s.git}/bin:${s.openssl}/bin:/usr/bin:/usr/sbin";
  # the publish gates and the submitter, as committed (scripts/ + the bootstrap exemption list gate-checks.py reads)
  gates = builtins.path { name = "solnix-publish-gates"; path = ../../..; filter = p: t:
    let r = lib.removePrefix (toString ../../.. + "/") (toString p); in
    lib.elem r [ "scripts" "pkgs" "pkgs/illumos" "pkgs/illumos/bootstrap-exempt.tsv" ] || lib.elem r (map (f: "scripts/" + f)
      [ "cache-submit.py" "pre-submit-check.sh" "drv-gate.sh" "publish-gate.sh" "gate-checks.py" "not-for-cache.tsv" "gate2-exemptions.tsv" "linux-package-hints.tsv" ]); };
  pub = cfg.publish != "off" || cfg.evalAnchored != "off";
  # an identified builder whose service can read the identity key (the zone's untrusted user cannot): it signs and registers
  idk = a.builder && config.solnix.builder.isolation == "none";
  ded = cfg.profile == "dedicated";
  opp = cfg.profile == "opportunistic";
  str = v: if v == null then "auto" else toString v;
  # The kernel batch: the illumos kernel, and the modules built against its patched source tree or with solnix-kmod-dev. Their
  # rows come only from the orchestrator's kernel batch on the OI build host. illumos-kernel-nd runs onbld's bldenv and dmake
  # from /opt/onbld with a host PATH (kernel-nd.nix), so drv-gate --closure FAILs A1-path on it and on every module whose
  # closure holds it. A served row does not help either: the drivers' build inputs illumos-src-patched and solnix-kmod-dev
  # are build-only and never rowed, so no builder can ever substitute them. A builder that plans these jobs declines all of
  # them on every tick (lxb1, 2026-11-30: nvidia-oss-modules, nvidia-oss-cuda-modules and nvidia-drm-driver, on the laptop, x1
  # and x2). i915, nouveau and iwx need only kernel-nd, so a builder can vote on them once kernel-nd is served: not here.
  kernelBatch = [ "illumos-kernel" "illumos-kernel-nd" "illumos-src-patched" "nvidia-oss-modules" "nvidia-oss-cuda-modules"
    "nvidia-drm-driver" "dgputemp" "touchpad-driver" "tphkey-driver" ];
  # the script's settings (builder-zone.nix exports the same)
  env = {
    BUILDER_AGENT = cfg.agentId;
    BUILDER_LOAD_MAX = str cfg.loadMax;
    BUILDER_JOBS = str cfg.parallelJobs;
    BUILDER_CORES = toString cfg.coresPerJob;
    BUILDER_NICE = toString cfg.nice;
    BUILDER_SHARE = toString cfg.share;
    BUILDER_CAP_SHARE = lib.optionalString (opp && cfg.cpuCap == null) (toString cfg.share);
    BUILDER_TICK_MIN = toString cfg.tickMin; BUILDER_TICK_MAX = toString cfg.tickMax;
    BUILDER_SKIP = lib.concatStringsSep " " cfg.skipPnames;   # plan() SKIPs these pnames (fleet9: the seed rows)
    BUILDER_MEMORY_HEAVY = lib.concatStringsSep " " (lib.mapAttrsToList (n: g: "${n}=${toString g}") cfg.memoryHeavy);   # vs prtconf -m
    BUILDER_BUSY_TICK_MIN = toString cfg.busyTickMin; BUILDER_BUSY_TICK_MAX = toString cfg.busyTickMax;
    BUILDER_WSWEEP = "${./solnix-wsweep.ksh}";   # stale fixed build dirs of killed builds (wave4), and one drv's right before its pre-submit --check (fleet8)
    BUILDER_PUBLISH = { off = "0"; on = "1"; dry = "dry"; }.${cfg.publish};
    BUILDER_EVAL = { off = "0"; on = "1"; dry = "dry"; }.${cfg.evalAnchored};
    BUILDER_EVAL_BRANCHES = lib.concatStringsSep " " cfg.evalBranches;   # the branches whose heads (B) evaluates (wave6: opt-in, fleet7)
    BUILDER_QUEUE_AUTH = cfg.queueAuth; BUILDER_SSH_KEYGEN = "${s.openssh}/bin/ssh-keygen";
    BUILDER_EGRESS = if idk then "1" else "0";   # register the egress address (identified builders only)
    BUILDER_PUBLISH_KEY = config.solnix.builder.identityKeyFile; BUILDER_PUBLISH_ID = cfg.agentId;   # publish, sshsig, egress
    # The builder runs python as root (gate-checks.py, cache-submit.py), and the store is root-writable on illumos, so a missing
    # or stale .pyc became a __pycache__ written into the interpreter's store path (an aarch64 builder's gate python, 2026-11-22).
    PYTHONDONTWRITEBYTECODE = "1";
  } // lib.optionalAttrs (cfg.flake != null) {
    BUILDER_FLAKE = cfg.flake;   # null: the script's default (git.solnix.io main), so no host's env moves unless it sets this
  } // lib.optionalAttrs pub {
    BUILDER_GATES = "${gates}"; BUILDER_PYTHON = "${s.python3}/bin/python3";
    BUILDER_PUBLISH_SLOTS = toString cfg.publishSlots;   # submissions in flight at once (subpoll); hosts set it by hand before
    GATE_GREP_DIR = "${s.gnugrep}/bin";   # publish-gate.sh needs GNU grep (-a -b -o); /usr/bin/grep comes first on its PATH
  };
  cap = lib.optionalString (cfg.cpuCap != null) "project.cpu-cap=(privileged,${toString cfg.cpuCap},deny)";
in
{
  options.solnix.cache.build = {
    profile = lib.mkOption { type = lib.types.enum [ "idle" "opportunistic" "dedicated" ]; default = "idle";
      description = ''
        idle: one job in the host's spare time (the default for a community host).
        opportunistic: a machine someone uses: builds only while it is quiet, in up to 2/3 of the CPUs other work leaves idle,
          re-measured every tick, at nice 19 (a desktop stays responsive).
        dedicated: a build host: every idle CPU, back to back while the queue has work, short sleeps when it has none.
      ''; };
    share = lib.mkOption { type = lib.types.ints.between 1 100; default = if opp then 66 else 100;
      description = "Percent of the CPUs other work leaves idle that the builder may use (dedicated 100, opportunistic 66)."; };
    parallelJobs = lib.mkOption { type = lib.types.nullOr lib.types.ints.positive; default = if ded || opp then null else 1;
      description = "Jobs at once (null: as many as the idle CPUs fit, re-measured each tick)."; };
    coresPerJob = lib.mkOption { type = lib.types.ints.unsigned; default = if ded then 4 else if opp then 2 else 0;
      description = "nix `cores` per job (0: the CPUs divided by parallelJobs)."; };
    cpuCap = lib.mkOption { type = lib.types.nullOr (lib.types.ints.between 10 10000);
      # opportunistic: a kernel cap at share% of the machine, so builds already running when the user gets busy stay within it
      # (the per-tick sample only decides what STARTS). The script sets it from the CPU count once it runs in the project.
      default = if opp then null else if cfg.parallelJobs == null then null
        else cfg.parallelJobs * (if cfg.coresPerJob > 0 then cfg.coresPerJob else 4) * 100;
      description = "project.cpu-cap for the builder, in percent of one CPU (100 = one CPU); null: no fixed cap (opportunistic sets share% of the CPUs at start)."; };
    loadMax = lib.mkOption { type = lib.types.nullOr lib.types.ints.positive; default = if ded || opp then null else 2;
      description = "Start no job while this many CPUs are busy with other work (null: whenever a job's cores are idle)."; };
    nice = lib.mkOption { type = lib.types.ints.between 0 19; default = 19; description = "nice value of every build."; };
    skipPnames = lib.mkOption { type = lib.types.listOf (lib.types.strMatching "[][A-Za-z0-9._+*?-]+");
      default = [ "*-seed" "illumos-early" "illumos-userland" ] ++ kernelBatch;
      description = ''
        Queue pnames the builder never plans (ksh93 patterns: *-seed). Default: the seed rows, illumos-early and illumos-userland,
        which no solnix host builds (the seed builder publishes them); each tick spent its whole plan on 17 of them. Then the
        kernel batch (kernelBatch, in this file's let), which only the OI build host builds. A host that sets its own list adds these itself.
      ''; };
    memoryHeavy = lib.mkOption { type = lib.types.attrsOf lib.types.ints.positive; default = { "nodejs-24" = 100; };
      example = { "nodejs-24" = 100; "llvm-*" = 48; };
      description = ''
        GB of memory a build needs, by queue pname or <pname>-<version> prefix (ksh93 patterns: nodejs-24 is nodejs 24.x).
        A host with less physical memory (prtconf -m; swap does not count) never plans such a job, nor builds it as another
        job's input (BUILDER_MEMORY_HEAVY). nodejs 24 peaks near 100 GB in its link. A static table until builds record peak RSS.
      ''; };
    tickMin = lib.mkOption { type = lib.types.ints.positive; default = if ded then 120 else 600; description = "Seconds between ticks after one with nothing to do: at least ..."; };
    tickMax = lib.mkOption { type = lib.types.ints.positive; default = if ded then 300 else 1800; description = "... and at most (random, so a fleet doesn't poll solnix.io in step)."; };
    busyTickMin = lib.mkOption { type = lib.types.ints.positive; default = if ded then 10 else if opp then 120 else cfg.tickMin; description = "Seconds to the next tick after one that rebuilt or completed a job: at least ..."; };
    busyTickMax = lib.mkOption { type = lib.types.ints.positive; default = if ded then 30 else if opp then 600 else cfg.tickMax; description = "... and at most."; };
    publish = lib.mkOption { type = lib.types.enum [ "off" "on" "dry" ];
      default = if ded && config.solnix.community.active.builder then "on" else "off";
      description = ''
        First-publish a served row's out that cache.solnix.io does not serve yet: build it here, pass
        scripts/pre-submit-check.sh --leaf (a second build must be identical), submit it with this host's own builder id
        (agentId) and key (solnix.builder.identityKeyFile), wait for it to be promoted, check it as an 8UNr-only client,
        then complete the queue job. dry: everything but the signed /begin. Default: on for a dedicated, identified builder.
      ''; };
    publishSlots = lib.mkOption { type = lib.types.ints.positive; default = 4;
      description = ''
        First-publish submissions in flight at once (BUILDER_PUBLISH_SLOTS): submitted, not yet answered by the site's
        validation. One more waits for a later tick, built and gated already.
      ''; };
    evalAnchored = lib.mkOption { type = lib.types.enum [ "off" "on" "dry" ]; default = "off";
      description = ''
        Eval-anchored first publish (protocol v2 (B), the default path since M3): a queue job whose pname and target
        version are those of packages.<system>.<attr> at the head of main (else 26.11) is built here, passes
        scripts/pre-submit-check.sh --eval (drv-gate --closure, or --leaf when a served row names the out; every non-FOD input
        published first; never a bootstrap-exempt drv), and is submitted as a proposal carrying {attr, system, commit,
        branch, flake_nar_hash}, whether or not a served row has the job. A served row is the fallback: its path runs when
        the row's out is served already (a vote) or the eval path cannot take the job here. The job is completed only after
        it is promoted and an 8UNr-only client verified it. on needs publish on (the key and gates); dry: every step up
        to the signed /begin; off: served rows only (the rollback).
      ''; };
    flake = lib.mkOption { type = lib.types.nullOr (lib.types.strMatching "git\\+https://[^ ]+"); default = null;
      example = "git+https://codeberg.org/solnix/solnix?ref=main";
      description = ''
        The solnix flake the builder evaluates rows and eval candidates against (BUILDER_FLAKE). null: the script's default,
        git+https://git.solnix.io/solnix.git?ref=main. Codeberg is the push target and git.solnix.io its mirror, so a host can
        read Codeberg while the mirror lags (2026-11-08: synced by hand): a commit names the same tree on both, so no drv or
        out changes, only which commits the builder can fetch.
      ''; };
    evalBranches = lib.mkOption { type = lib.types.listOf (lib.types.enum [ "main" "26.11" "wave6" ]); default = [ "main" "26.11" ];
      description = "The branches whose heads evalAnchored evaluates, in order (BUILDER_EVAL_BRANCHES). wave6 is opt-in: its outs are new rows until it merges."; };
    queueAuth = lib.mkOption { type = lib.types.enum [ "bearer" "both" "sshsig" ]; default = if idk then "sshsig" else "bearer";
      description = ''
        How queue requests (claim, heartbeat, complete) authenticate to builders.solnix.io. bearer: the shared X-Solnix-Build
        secret (deprecated, infra R7). sshsig: an sshsig by this host's enrolled key (solnix.builder.identityKeyFile), made anew
        for every request and retry (infra R8: a resent signature is refused); no bearer needed. both: the two, for a host whose
        signed requests infra has not yet accepted. Anything but bearer sends the host's identity: it needs solnix.builder.enable,
        and isolation = "none" (the zone's untrusted user cannot read the key). Default: sshsig on such a host, else bearer.
        Infra authorises an enrolled, non-revoked key (any tier, including a freshly self-enrolled tier 0) on the claim,
        heartbeat and complete boundary (2026-12-17); submit/publish keeps its higher-tier gate, so a tier-0 key claims and
        builds but cannot put bytes in the cache. An identified builder needs no hand-placed bearer to drain the queue.
      ''; };
    agentId = lib.mkOption { type = lib.types.strMatching "[a-zA-Z0-9][a-zA-Z0-9._-]{0,127}"; default = config.networking.hostName;
      description = "agent_id sent to the queue (the host name)."; };
    # what builder-zone.nix runs in the zone: the same script and tools
    internal = lib.mkOption { internal = true; readOnly = true;
      default = { inherit path env; script = ./solnix-builder.sh; cacert = "${s.nixChain.cacert}/etc/ssl/certs/ca-bundle.crt"; }; };
  };
  config = lib.mkMerge [
  # on every builder host, the zone's too (builder-zone.nix runs the same script with the same env)
  (lib.mkIf a.build { assertions = [ { assertion = cfg.queueAuth == "bearer" || idk;
    message = "solnix.cache.build.queueAuth = ${cfg.queueAuth} signs with the host's identity key: it needs solnix.builder.enable (an enrolled builder) and isolation = \"none\"."; }
    { assertion = lib.all (n: builtins.match "[][A-Za-z0-9._+*?-]+" n != null) (lib.attrNames cfg.memoryHeavy);
      message = "solnix.cache.build.memoryHeavy: each name is a pname pattern ([][A-Za-z0-9._+*?-]+, no spaces or '=')."; } ]; })
  (lib.mkIf (a.build && config.solnix.builder.isolation == "none") {
    # a machine someone works on gets the memory guard (services.solnix-memguard), which the builder then requires
    services.solnix-memguard.enable = lib.mkDefault opp;
    assertions = [ { assertion = cfg.tickMin <= cfg.tickMax && cfg.busyTickMin <= cfg.busyTickMax;
      message = "solnix.cache.build: tickMin/busyTickMin must not exceed tickMax/busyTickMax."; }
      { assertion = cfg.evalAnchored != "on" || cfg.publish == "on";
        message = "solnix.cache.build.evalAnchored = on needs publish = on (the host's key and gates submit it)."; } ];
    solnix.projects = [ "solnix-builder:4242:solnix idle queue builder::root:${cap}" ];
    smf.services.solnix-builder = {
      enable = true;
      category = "site";
      description = "solnix idle-time build-queue drainer (builders.solnix.io)";
      model = "contract";
      # A build that dumps core or dies on a signal is in this service's contract. Without this, svc.startd counts it as the
      # builder failing and restarts it, killing every in-flight job; four in a row put the aarch64 host's builder in maintenance
      # (2026-11-05 00:53-00:59Z). The same reason as nix-daemon's in nix.nix (5ccd4fd).
      ignoreError = [ "core" "signal" ];
      requires = [ "svc:/milestone/network:default" "svc:/milestone/name-services:default" "svc:/system/filesystem/local:default" "svc:/system/nix-daemon:default" ];
      dependencies = [ config.smf.networkOnline ]   # the DHCP lease and resolv.conf (solnix-net), not only network/physical
        # no build without the memory guard: it starts after it, and stops when the guard is disabled or fails (restart_on)
        ++ lib.optional config.services.solnix-memguard.enable
          { name = "solnix-memguard"; grouping = "require_all"; restartOn = "restart"; fmris = [ "svc:/site/solnix-memguard:default" ]; };
      environment = env // {
        BUILDER_PATH = path;
        CURL_CA_BUNDLE = "${s.nixChain.cacert}/etc/ssl/certs/ca-bundle.crt";
        BUILDER_STATE = st;
        BUILDER_SYSTEM = solnixSystem;
        # Build in /var/tmp (ZFS), not the default /tmp.  On solnix /tmp is swap-backed tmpfs
        # (RAM): a C-heavy build (chromium blink, llvm, zstd-sys) writes large compiler temp
        # files there and overflows the few GB of tmpfs with "No space left on device", and
        # pressures memory.  nix-daemon already sets this (nix.nix); setting it on the builder
        # service too covers a build the drainer runs outside the daemon (an eval-anchored or
        # single-user build) and makes the requirement visible at the builder layer.
        TMPDIR = "/var/tmp";
      };
      start.exec = "mkdir -p -m 0700 ${st} && /usr/bin/newtask -p solnix-builder /usr/bin/ksh93 ${./solnix-builder.sh} &";
      stop.exec = ":kill";
    };
  }) ];
}
