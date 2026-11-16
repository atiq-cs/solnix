# docker.nix -- virtualisation.docker (NixOS's option names): the docker CLI plus solnix-dockerd, a Docker Engine API subset over
# illumos zones (floki DOCKER-PLAN.md, P1). NixOS runs moby's dockerd on containerd + runc; neither runs on illumos, so the engine
# here is solnix-dockerd (src/solnix-dockerd, MIT): each container is a solnix-brand zone in zones.nix's shared-store shape (the
# GZ's /nix/store lofs read-only, /usr /lib /sbin the GZ's link farms, the same install hook), its process run by zlogin.
# Images are store paths plus a default command (virtualisation.docker.images), so creating a container copies nothing.
# P1 limits (DOCKER-PLAN.md): no network (no VNIC), no -t/-i, no pull/build/volumes/ports; anything else answers a Docker error.
{ config, lib, pkgs, ... }:
let
  cfg = config.virtualisation.docker;
  t = lib.types;
  # read by the brand's install hook (community/zone-install.sh, ZONE_MODE=shared): a container zone's init only waits (no
  # services, no network); its process comes through zlogin
  init = pkgs.writeTextFile { name = "solnix-docker-zone-init"; executable = true;
    text = "#!/sbin/sh\nexec < /dev/null > /dev/null 2>&1\nwhile :; do sleep 3600; done\n"; };
  resolv = pkgs.writeText "solnix-docker-resolv.conf" "";
  hosts = pkgs.writeText "solnix-docker-hosts" "127.0.0.1 localhost\n";
  installEnv = pkgs.writeText "solnix-docker-install.env" ''
    ZONE_MODE=shared ZONE_TOP=/run/current-system ZONE_SW=${config.system.path} ZONE_INIT=${init}
    ZONE_RESOLV=${resolv} ZONE_HOSTS=${hosts}
  '';
  images = pkgs.runCommand "solnix-docker-images" { } (''
    mkdir $out
  '' + lib.concatStrings (lib.mapAttrsToList (n: im: ''
    cp ${pkgs.writeText "${n}.json" (builtins.toJSON { name = n; path = "${im.path}"; inherit (im) cmd env workingDir; })} $out/${n}.json
  '') cfg.images));
in
{
  options.virtualisation.docker = {
    enable = lib.mkOption { type = t.bool; default = false;
      description = "The docker CLI and solnix-dockerd (a Docker Engine API subset over zones) on /var/run/docker.sock."; };
    package = lib.mkOption { type = t.package; default = pkgs.solnix.docker; defaultText = "pkgs.solnix.docker";
      description = "The docker CLI."; };
    engine = lib.mkOption { type = t.package; default = pkgs.solnix.solnix-dockerd; defaultText = "pkgs.solnix.solnix-dockerd";
      description = "The engine."; };
    extraPackages = lib.mkOption { type = t.listOf t.package; default = [ ];
      example = lib.literalExpression "[ pkgs.solnix.docker-compose ]"; description = "CLI plugins (libexec/docker/cli-plugins) and tools."; };
    images = lib.mkOption {
      type = t.attrsOf (t.submodule { options = {
        path = lib.mkOption { type = t.package; description = "The image: a store path; its bin/ goes first on PATH in the container."; };
        cmd = lib.mkOption { type = t.listOf t.str; default = [ ]; description = "Default command (Docker's Cmd)."; };
        env = lib.mkOption { type = t.listOf t.str; default = [ ]; description = "Environment (KEY=value)."; };
        workingDir = lib.mkOption { type = t.str; default = ""; description = "Working directory."; };
      }; });
      default = { };
      example = lib.literalExpression ''{ jq = { path = pkgs.solnix.jq; cmd = [ "jq" "--version" ]; }; }'';
      description = "Native illumos images by name (`docker run <name>`): store paths plus a default config (DOCKER-PLAN.md).";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [ { assertion = config.solnix.enableZones;
      message = "virtualisation.docker needs solnix.enableZones (the solnix zone brand)."; } ];
    environment.systemPackages = [ cfg.package ] ++ cfg.extraPackages;
    # the CLI looks for plugins in /usr/libexec/docker/cli-plugins and ~/.docker; point it at the profile's
    environment.variables.DOCKER_CLI_PLUGIN_EXTRA_DIRS = "/run/current-system/sw/libexec/docker/cli-plugins";
    environment.pathsToLink = [ "/libexec/docker" ];
    # NixOS: members of `docker` may use the socket (root-equivalent, as on Linux)
    users.groups.docker.gid = 30082;
    smf.services.solnix-dockerd = {
      enable = true;
      category = "site";
      description = "solnix-dockerd: a Docker Engine API subset over zones (virtualisation.docker)";
      model = "contract";
      requires = [ "svc:/system/zones:default" "svc:/system/filesystem/local:default" ];
      environment.DOCKER_GID = "30082";
      start.exec = lib.escapeShellArgs [ "${cfg.engine}/bin/solnix-dockerd" "-install-env" "${installEnv}"
        "-images" "${images}" "-state" "/var/lib/solnix/docker" "-socket" "/var/run/docker.sock" ] + " &";
      stop.exec = ":kill";
    };
  };
}
