# services.pipewire -- PipeWire + WirePlumber + pipewire-pulse for the desktop session, NixOS's option names
# (nixos/modules/services/desktops/pipewire/pipewire.nix; graphical-desktop.nix turns it on with pulse for COSMIC).
# DEFAULT OFF; services.desktopManager.cosmic sets it mkDefault on, as NixOS's graphical-desktop does.
#
# How this departs from NixOS, and why:
#   * NixOS starts pipewire, wireplumber and pipewire-pulse as systemd --user units (socket-activated). illumos has
#     no user service manager, so they are XDG autostart entries in /etc/xdg/autostart, which cosmic-session's
#     autostart scan runs for the logged-in user (cosmic-apps-src-fixup.py: it runs the scan without systemd).
#     pipewire-pulse is pipewire with the pulse config; it and wireplumber wait for the pipewire socket.
#   * No ALSA/udev: audio is illumos audio(4I) through the OSS sink/source (pkgs/illumos/audio, spa/plugins/oss)
#     that WirePlumber's monitors/oss.lua creates on /dev/dsp. So no alsa.enable, jack, or udev rules.
#   * Device access: NixOS gives the seat user /dev/snd/* through logind ACLs. illumos does it with
#     logindevperm(5) (/etc/logindevperm lists /dev/sound/* for /dev/vt/console_user), which login(1) and OI's
#     lightdm apply through di_devperm_login(3DEVINFO); greetd does the same at session open (greetd-illumos.py),
#     so this module needs no audio group (NixOS has none for PipeWire either).
#   * No rtkit (no polkit/rtkit on solnix): PipeWire runs at normal priority and says so in its log.
#   * Level: the illumos audio framework puts its own software gain on every client stream, the "volume"
#     control, created at 75 (audio_ctrl.c audio_dev_add_soft_volume), which its dB table maps to -12.5 dB
#     (audio_client.c). PipeWire's node volume is already the software stage, so at 100 % the stream reached the
#     codec 12.5 dB down, and audiohd starts its codec output controls (speaker, headphones) at 75 % of their
#     steps, about 16 dB more (the test laptop: quiet speakers). On Linux, PipeWire at 100 % drives the codec at 0 dB (the
#     ALSA mixer follows the sink volume) with nothing in between. A boot service does the same here: the
#     framework gain and every output control to 100, so PipeWire's volume is the only one that moves.
{ config, lib, pkgs, ... }:
let
  cfg = config.services.pipewire;
  inherit (lib) mkOption mkEnableOption mkIf types;
  s = pkgs.solnix;
  # An XDG autostart entry (freedesktop Desktop Application Autostart Specification).
  autostart = name: exec: ''
    [Desktop Entry]
    Type=Application
    Name=${name}
    Exec=${exec}
    NoDisplay=true
    X-solnix-Generated=services.pipewire
  '';
  # wireplumber and pipewire-pulse need the daemon's socket: wait for it (cosmic-session starts entries together).
  # A store script, so the .desktop Exec is a bare path (cosmic-session shell-splits Exec; no quoting to get wrong).
  waitFor = sock: name: cmd: "${pkgs.writeScript "solnix-${name}-start" ''
    #!/usr/bin/sh
    # wait up to 10 s for the PipeWire socket, then start ${name}
    i=0
    while [ ! -S "$XDG_RUNTIME_DIR/${sock}" ] && [ $i -lt 100 ]; do /usr/bin/sleep 0.1; i=$((i + 1)); done
    exec ${cmd}
  ''}";
  # Every audio device's framework gain and output controls to 100 (see the header). audioctl prints one device
  # per line, "<name> (<description>)" or "<name>"; a control the device lacks is skipped. A stereo control takes
  # one value for both channels.
  outputLevels = pkgs.writeScript "solnix-audio-levels" ''
    #!/usr/bin/sh
    /usr/bin/audioctl list-devices 2>/dev/null | while read -r dev rest; do
      for c in volume speaker headphones front line-out; do
        /usr/bin/audioctl set-control -d "$dev" $c 100 2>/dev/null && echo "$dev: $c 100"
      done
    done
    exit 0
  '';
in
{
  options.services.pipewire = {
    enable = mkEnableOption "the PipeWire sound server for the desktop session";
    package = mkOption {
      type = types.package;
      default = s.pipewire;
      defaultText = lib.literalExpression "pkgs.solnix.pipewire";
      description = "The PipeWire package.";
    };
    pulse.enable = mkEnableOption "PulseAudio server emulation (pipewire-pulse)";
    wireplumber = {
      enable = mkOption {
        type = types.bool;
        default = cfg.enable;
        defaultText = lib.literalExpression "config.services.pipewire.enable";
        description = "Run WirePlumber, the session manager (it creates the OSS sink and source and sets the defaults).";
      };
      package = mkOption {
        type = types.package;
        default = s.wireplumber;
        defaultText = lib.literalExpression "pkgs.solnix.wireplumber";
        description = "The WirePlumber package.";
      };
    };
  };

  config = mkIf cfg.enable {
    smf.services.solnix-audio-levels = {
      enable = true;
      category = "site";
      description = "solnix: audio framework gain and codec outputs to 100, so PipeWire's volume is the only one";
      model = "transient";
      start = { exec = "${outputLevels}"; timeoutSeconds = 60; };
      stop.exec = ":true";
      requires = [ "svc:/system/device/audio:default" ];
    };
    environment.systemPackages = [ cfg.package ] ++ lib.optional cfg.wireplumber.enable cfg.wireplumber.package;
    environment.generatedEtc = {
      "xdg/autostart/pipewire.desktop" = autostart "PipeWire" "${cfg.package}/bin/pipewire";
    } // lib.optionalAttrs cfg.wireplumber.enable {
      "xdg/autostart/wireplumber.desktop" = autostart "WirePlumber" (waitFor "pipewire-0" "wireplumber" "${cfg.wireplumber.package}/bin/wireplumber");
    } // lib.optionalAttrs cfg.pulse.enable {
      "xdg/autostart/pipewire-pulse.desktop" = autostart "PipeWire PulseAudio" (waitFor "pipewire-0" "pipewire-pulse" "${cfg.package}/bin/pipewire-pulse");
    };
  };
}
