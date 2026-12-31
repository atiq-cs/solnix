{ config, lib, pkgs, ... }:
# modules/config/nix-channel.nix -- what `<solnix>`, `nix-env -iA solnix.<pkg>`,
# `nix-shell -p <pkg>` and `nix profile install solnix#<pkg>` need on a fresh system:
# NIX_PATH, the root channel subscription, and the system flake registry. The solnix
# analog of NixOS's config/nix-channel.nix, misc/nixpkgs-flake.nix and the
# nix.registry half of config/nix-flakes.nix.
#
# Where solnix departs from NixOS, and why:
# - nixpkgs= names solnix's OWN package set. On NixOS <nixpkgs> is the nixpkgs the
#   system was built with. On x86_64-solaris nixpkgs' stdenv does not evaluate
#   (home-manager-pkgs.nix: misc/nixpkgs.nix re-imports pkgs.path and recurses) and
#   its bootstrap is in no cache, so `nix-shell -p htop` against it can never work.
#   The packages that DO build here are pkgs.solnix.*, so <nixpkgs> and <solnix>
#   both resolve to the expression that returns them, and `nix-shell -p htop`
#   finds solnix's htop. nix-shell -p also needs pkgs.runCommand and
#   bashInteractive; default.nix gives it minimal ones (no compiler, no phases).
# - The channel expression is IN the system closure (a store path, as NixOS's
#   flake-built systems pin nixpkgs.flake.source), not a downloaded tarball, so
#   NIX_PATH works with no network and matches the running generation. A root
#   subscription to the release channel is still written to /root/.nix-channels,
#   as NixOS does, so `nix-channel --update` moves to newer packages.
let
  inherit (lib) mkOption mkIf types concatStringsSep;
  cfg = config.nix;

  # The package-set expression: this tree's default.nix (import <solnix> {} =
  # pkgs.solnix) and its flake.nix (the registry's type = "path" entry is read as a
  # flake), copied with only what evaluating a package or a system reads.
  # scripts/test-channel-source.sh checks that every package evaluates from the copy.
  # builtins.path, so it is a content-addressed source like NixOS's pinned
  # nixpkgs.flake.source, not a build.
  root = ../..;
  # docs/: only the two registry tables pkgs/illumos reads (cached.nix, starter.nix);
  # the rest of docs/registry is audit output (tens of MB) nothing evaluates.
  # src/: all but the RISC-V port, which only flake.nix's Linux cross builds read.
  keepDocs = [ "registry" "registry/arch-manifest.tsv" "registry/real-derivations.tsv" ];
  dropSrc = [ "riscv" "riscv-port" ];
  # The install-root flake, on the git host, at the SUPPORTED EDITION branch. This
  # is the reference a human reads and `nix flake update` advances to, and the
  # fallback the registry uses when the generation's source copy is not known
  # (solnix.revision == null, e.g. a tree with no .git and no flake-supplied rev).
  solnixFlake = {
    type = "git";
    url = "https://git.solnix.io/solnix.git";
    ref = if config.solnix.release == "unstable" then "unstable" else config.solnix.release;
  };
  # The registry target that matches the RUNNING system: a store-path copy of the
  # tree this generation was built from (channelSrc, below), named exactly as NixOS
  # names nixpkgs.flake.source. `nix shell nixpkgs#x` and `nix-env -f '<nixpkgs>'`
  # then resolve to THIS generation's package set with no network fetch, so they
  # agree with the running system -- NixOS's nix.registry.nixpkgs.to = { type =
  # "path"; path = cfg.source; } (misc/nixpkgs-flake.nix). The branch head (solnixFlake)
  # cannot stand in: it advances only when a new image is cut, so it lags the image
  # by weeks, and the image's own revision is not even reachable from the edition
  # branch (the image is built from main), so a `rev` pin could not be fetched.
  solnixSource = { type = "path"; path = channelSrc; };
  channelSrc = builtins.path {
    name = "solnix-channel";
    path = root;
    filter = p: _t:
      let rel = lib.removePrefix (toString root + "/") (toString p);
          parts = lib.splitString "/" rel;
          top = builtins.head parts;
          rest = lib.concatStringsSep "/" (builtins.tail parts);
          tops = [ "default.nix" "flake.nix" "flake.lock" "lib" "pkgs" "modules" "configurations" "scripts" "src" "docs" ];
      in if builtins.length parts == 1 then builtins.elem top tops
         else if top == "docs" then builtins.elem rest keepDocs
         else if top == "src" then !(builtins.elem (builtins.elemAt parts 1) dropSrc)
         else true;
  };
  # the derivation nix-env installs into root's channels profile: one directory
  # per channel name, holding the expression (<profile>/<name>/default.nix).
  # `nixos` is the name NixOS gives its system channel, so the NixOS manual's
  # `nix-env -iA nixos.hello` works here too; `solnix` stays as the explicit name.
  channelTree = pkgs.runCommand "solnix-channel-tree" { src = channelSrc; } ''
    mkdir -p $out; ln -s $src $out/solnix; ln -s $src $out/nixos
  '';
in
{
  options = {
    nix.channel.enable = mkOption {
      type = types.bool;
      default = true;
      description = ''
        Whether the nix-channel state is set up (NixOS nix.channel.enable): the root
        channel subscription in /root/.nix-channels, and NIX_PATH entries naming
        the channels profile.
      '';
    };
    nix.nixPath = mkOption {
      type = types.listOf types.str;
      default = [
        "solnix=${channelSrc}"
        "nixpkgs=${channelSrc}"
      ] ++ lib.optional cfg.channel.enable "/nix/var/nix/profiles/per-user/root/channels";
      defaultText = lib.literalExpression ''
        [ "solnix=<this generation's package set>" "nixpkgs=<the same>" ]
        ++ optional nix.channel.enable "/nix/var/nix/profiles/per-user/root/channels"'';
      description = "The default Nix search path (NIX_PATH), as NixOS's nix.nixPath.";
    };
    nix.registry = mkOption {
      type = types.attrsOf (types.attrsOf types.anything);
      default = { };
      example = lib.literalExpression ''{ solnix.to = { type = "git"; url = "git+https://git.solnix.io/solnix.git"; }; }'';
      description = ''
        The system flake registry, written to /etc/nix/registry.json (NixOS
        nix.registry). Each entry is <name>.to = <flake reference attrs>.
      '';
    };
    system.defaultChannel = mkOption {
      internal = true;
      type = types.str;
      default = "https://codeberg.org/solnix/solnix/archive/${
        if config.solnix.release == "unstable" then "unstable" else config.solnix.release}.tar.gz";
      description = ''
        The channel root is subscribed to (NixOS system.defaultChannel). "unstable"
        follows main, a dated release its release-YY.MM branch.
      '';
    };
    system.build.solnixChannel = mkOption {
      internal = true;
      type = types.unspecified;
      description = "The package-set expression NIX_PATH names (solnix= and nixpkgs=).";
    };
  };

  config = mkIf cfg.enable {
    system.build.solnixChannel = channelSrc;

    # The `solnix` and `nixpkgs` indirect flake refs. `nix ... solnix#<name>` and
    # `nix shell nixpkgs#<name>` resolve to the install-root flake (pkgs.solnix.<name>).
    # Both point at a store-path copy of the tree THIS generation was built from
    # (solnixSource), so they agree with the running system and need no network --
    # NixOS's nix.registry.nixpkgs.to = nixpkgs.flake.source. When the build revision
    # is unknown (solnix.revision == null: a flake with no rev, or a .git-less tree),
    # there is no source to pin to, so the entries fall back to the edition branch on
    # the git host (solnixFlake), anonymous-read HTTPS; that may lag the running system.
    #
    # `nixpkgs` on solnix is solnix's package set, as NixOS points it at the system's
    # own nixpkgs. The solnix flake is a superset of nixpkgs' outputs (lib,
    # legacyPackages for every system), so a third-party flake whose nixpkgs input
    # resolves here still finds nixpkgs.lib and, on Linux/macOS, plain nixpkgs packages.
    nix.registry.solnix.to = lib.mkDefault (if config.solnix.revision != null then solnixSource else solnixFlake);
    nix.registry.nixpkgs.to = lib.mkDefault (if config.solnix.revision != null then solnixSource else solnixFlake);

    # NixOS: environment.sessionVariables.NIX_PATH = nix.nixPath, plus the
    # per-user channels first when the user has any.
    environment.sessionVariables.NIX_PATH = cfg.nixPath;
    environment.extraInit = mkIf cfg.channel.enable ''
      if [ -e "$HOME/.nix-defexpr/channels" ]; then
        NIX_PATH="$HOME/.nix-defexpr/channels''${NIX_PATH:+:$NIX_PATH}"; export NIX_PATH
      fi
    '';

    nix.generatedEtc."nix/registry.json" = builtins.toJSON {
      version = 2;
      flakes = lib.mapAttrsToList (n: v: { from = { type = "indirect"; id = n; }; inherit (v) to; }) cfg.registry;
    };

    # NixOS writes /root/.nix-channels with a tmpfiles `f` rule (create if
    # absent, never overwrite). install-be does the same from this file. Both
    # names channelTree installs are subscribed: nix-channel --update replaces
    # the whole channels profile with the subscribed channels, so a name left
    # out here (the NixOS manual's `nixos`) vanishes at the first update.
    environment.generatedEtc."solnix/root-nix-channels" =
      mkIf cfg.channel.enable "${config.system.defaultChannel} nixos\n${config.system.defaultChannel} solnix\n";

    # nix-env -iA reads ~/.nix-defexpr, not NIX_PATH: its top-level attributes are
    # the channels in root's channels profile (~/.nix-defexpr/channels_root, which
    # nix creates for every user). NixOS puts the system's own nixpkgs there
    # (installer/cd-dvd/channel.nix's nix-channel-init, nixos-install's channel
    # copy), so `nix-env -iA nixos.hello` works before any nix-channel --update.
    # The same here: install the channel expression into root's channels profile as
    # `nixos` and `solnix`, so `nix-env -iA nixos.htop` works for root and every user.
    # Unlike NixOS's downloaded channel, this one is the generation's own source copy,
    # so it follows the generation: each start re-installs it while the profile still
    # holds only a tree this service put there (the stamp marks the first install).
    # nix-channel --update names its elements after the channels, so once an admin
    # runs it, the service leaves the profile alone.
    smf.services.solnix-channel-init = mkIf cfg.channel.enable {
      enable = true;
      category = "system";
      description = "solnix: root's channels profile gets this system's package set (nix-channel-init)";
      model = "transient";
      requires = [ "svc:/system/filesystem/local:default" ];
      start.exec = "${pkgs.writeScript "solnix-channel-init" ''
        #!/sbin/sh
        . /lib/svc/share/smf_include.sh
        stamp=/var/lib/solnix/did-channel-init
        P=/nix/var/nix/profiles/per-user/root
        NE=${cfg.package}/bin/nix-env
        if [ -e "$stamp" ]; then
          [ "$($NE -p "$P/channels" -q 2>/dev/null)" = solnix-channel-tree ] || exit $SMF_EXIT_OK
          [ "$($NE -p "$P/channels" -q --out-path --no-name 2>/dev/null)" = ${channelTree} ] && exit $SMF_EXIT_OK
        fi
        mkdir -p "$P" /var/lib/solnix || exit $SMF_EXIT_ERR_FATAL
        # a channel is a directory named for the channel holding the expression
        # (nix-channel --update unpacks the same shape).
        $NE -p "$P/channels" -i ${channelTree} --quiet \
          --option build-use-substitutes false 2>&1 || exit $SMF_EXIT_ERR_FATAL
        mkdir -p /root/.nix-defexpr && chmod 0700 /root/.nix-defexpr
        [ -h /root/.nix-defexpr/channels ] || ln -s "$P/channels" /root/.nix-defexpr/channels
        touch "$stamp"
        exit $SMF_EXIT_OK
      ''}";
      start.timeoutSeconds = 300;
      stop.exec = ":true";
    };
  };
}
