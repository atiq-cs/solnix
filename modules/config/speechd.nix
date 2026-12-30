# services.speechd -- the speech-dispatcher speech synthesis daemon, NixOS's option names
# (nixos/modules/services/accessibility/speechd.nix). DEFAULT OFF; services.desktopManager.cosmic sets it mkDefault on, as
# NixOS's graphical-desktop.nix does.
#
# Like NixOS: the package goes in the system closure and its configuration in /etc/speech-dispatcher, which the daemon reads
# (its sysconfdir). The client library libspeechd starts the daemon on a client's first connection (autospawn,
# libspeechd.c spawn_server), on a socket under $XDG_RUNTIME_DIR. That is how a session reaches it here, because illumos has
# no systemd user sockets (NixOS: systemd.user.sockets.speech-dispatcher).
#
# The package is GPL-2.0+ (the daemon; libspeechd is LGPL-2.1+), so it is only installed when this is on: never in the base.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.speechd;
  inherit (lib) mkOption mkEnableOption mkIf types;
in
{
  options.services.speechd = {
    enable = mkEnableOption "speech-dispatcher speech synthesizer daemon";
    package = mkOption {
      type = types.package;
      default = pkgs.solnix.speechd;
      defaultText = lib.literalExpression "pkgs.solnix.speechd";
      description = "The speech-dispatcher package.";
    };
  };

  config = mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];
    # speechd.conf with the one synthesizer the package has (Pico) as the default, and pulse (pipewire-pulse) as the output.
    # The package's stock file loads no module, and the daemon then autodetects every sd_* binary it finds, which works,
    # but naming them keeps the choice in the configuration, as a NixOS user's services.speechd.config would.
    environment.generatedEtc = {
      "speech-dispatcher/speechd.conf" = ''
        AudioOutputMethod "pulse"
        AddModule "pico" "sd_pico" "${cfg.package}/etc/speech-dispatcher/modules/pico.conf"
        DefaultModule pico
        LanguageDefaultModule "en" "pico"
        Include "${cfg.package}/etc/speech-dispatcher/clients/*.conf"
      '';
    };
  };
}
