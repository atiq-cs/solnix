# modules/config/llama-cpp.nix -- services.llama-cpp, NixOS's llama.cpp HTTP server module
# (nixos/modules/services/misc/llama-cpp.nix, nixpkgs f4a03c0) as an SMF contract daemon.
#
# The shape is NixOS's: `settings` becomes llama-server's command line through lib.cli.toCommandLine,
# with host 127.0.0.1 and port 8080 by default, `openFirewall` off, and a state directory
# (/var/lib/llama-cpp) plus a cache directory (/var/cache/llama-cpp, LLAMA_CACHE).  It departs from
# NixOS in four places, each for an illumos or solnix reason:
#   - a fixed system user, llama-cpp (uid 30083), where NixOS uses DynamicUser: SMF has none;
#   - `--offline` always: llama-server never fetches a model (-hf, -mu) on its own.  The model is a
#     file the operator places and names in settings.model or settings.models-dir;
#   - `vulkanDrivers`: the Vulkan ICD files the server may use (VK_DRIVER_FILES).  NixOS finds them in
#     /run/opengl-driver; solnix has no such directory, so the loader gets the ICD paths directly, as
#     desktop-cosmic-config.nix does for anv.  Empty means the loader's default search;
#   - none of systemd's sandboxing: SMF has no equivalent of ProtectSystem and friends.  The server runs
#     unprivileged, with no setuid and no extra privileges.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.llama-cpp;
  t = lib.types;
  uid = 30083;
  # NixOS's rendering: a one-letter key is "-k", a longer one "--key", true is a bare flag.
  args = lib.cli.toCommandLine (n: {
    option = if lib.hasPrefix "-" n then n else if builtins.stringLength n > 1 then "--${n}" else "-${n}";
    sep = null;
    explicitBool = false;
    formatArg = lib.generators.mkValueStringDefault { };
  }) (cfg.settings // { offline = true; });
in
{
  options.services.llama-cpp = {
    enable = lib.mkEnableOption "the llama.cpp HTTP server (llama-server)";
    package = lib.mkOption {
      type = t.package;
      default = pkgs.solnix.llama-cpp-vulkan;
      defaultText = lib.literalExpression "pkgs.solnix.llama-cpp-vulkan";
      description = "The llama.cpp package whose bin/llama-server runs.";
    };
    settings = lib.mkOption {
      type = t.submodule {
        freeformType = t.attrs;
        options = {
          host = lib.mkOption {
            type = t.str; default = "127.0.0.1"; example = "0.0.0.0";
            description = "Address llama-server listens on.  The default reaches this host only.";
          };
          port = lib.mkOption { type = t.port; default = 8080; description = "Port llama-server listens on."; };
        };
      };
      default = { };
      example = { model = "/var/lib/llama-cpp/models/Qwen3-8B-Q4_K_M.gguf"; n-gpu-layers = 99; ctx-size = 8192; flash-attn = "on"; };
      description = ''
        llama-server's command-line arguments, as NixOS's module takes them: an attribute name is the
        option (one letter: -x, longer: --name), a value its argument, true a bare flag.  Name the model
        with `model` (a GGUF file) or `models-dir`; nothing is downloaded (the server runs --offline).
      '';
    };
    vulkanDrivers = lib.mkOption {
      type = t.listOf t.str;
      default = [ ];
      example = lib.literalExpression ''[ "''${pkgs.solnix.mesa-nvk}/share/vulkan/icd.d/nouveau_icd.x86_64.json" ]'';
      description = "Vulkan ICD JSON files for the server (VK_DRIVER_FILES).  Empty: the Vulkan loader's default search.";
    };
    environment = lib.mkOption {
      type = t.attrsOf t.str;
      default = { };
      example = { GGML_VK_DISABLE_HOST_VISIBLE_VIDMEM = "1"; };
      description = "Extra environment for llama-server (ggml's GGML_VK_* switches, for example).";
    };
    openFirewall = lib.mkOption {
      type = t.bool; default = false;
      description = "Open settings.port in the firewall.  Only useful when settings.host is not a loopback address.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = cfg.settings ? model || cfg.settings ? models-dir;
      message = "services.llama-cpp: name a model file (settings.model) or directory (settings.models-dir); llama-server runs --offline and downloads nothing.";
    }];
    users.groups.llama-cpp.gid = uid;
    users.users.llama-cpp = {
      inherit uid; group = "llama-cpp"; description = "llama.cpp HTTP server";
      home = "/var/lib/llama-cpp"; shell = "/usr/bin/false"; hashedPassword = null;
    };
    solnix.firewall.allowedTCPPorts = lib.mkIf cfg.openFirewall [ cfg.settings.port ];
    environment.systemPackages = [ cfg.package ];
    # The directories, made and owned by the service user before it starts (NixOS: StateDirectory,
    # CacheDirectory).  A transient as root, because the server itself runs as llama-cpp.
    smf.services.llama-cpp-dirs = {
      enable = true; category = "site"; description = "llama.cpp server state and cache directories"; model = "transient";
      requires = [ "svc:/system/filesystem/local:default" ];
      start.exec = "mkdir -p -m 0750 /var/lib/llama-cpp /var/cache/llama-cpp && chown llama-cpp:llama-cpp /var/lib/llama-cpp /var/cache/llama-cpp";
      stop.exec = ":true";
    };
    smf.services.llama-cpp = {
      enable = true; category = "site"; description = "llama.cpp HTTP server"; model = "contract";
      user = "llama-cpp"; group = "llama-cpp"; workingDirectory = "/var/lib/llama-cpp";
      requires = [ "svc:/milestone/network:default" "svc:/site/llama-cpp-dirs:default" ];
      environment = { HOME = "/var/lib/llama-cpp"; LLAMA_CACHE = "/var/cache/llama-cpp"; }
        // lib.optionalAttrs (cfg.vulkanDrivers != [ ]) { VK_DRIVER_FILES = lib.concatStringsSep ":" cfg.vulkanDrivers; }
        // cfg.environment;
      # Backgrounded: a contract service's start method returns, and svc.startd watches the contract.
      start.exec = lib.escapeShellArgs ([ "${cfg.package}/bin/llama-server" ] ++ args) + " &";
      stop.exec = ":kill";
    };
  };
}
