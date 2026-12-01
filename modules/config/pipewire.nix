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
#   * loudness (solnix's own; NixOS has none): a loudness leveller and true-peak limiter as a filter-chain sink, from
#     solnix's own LADSPA plugin (pkgs/illumos/audio/solnix-loudness.nix). A second pipewire process runs the chain,
#     as upstream's filter-chain.service does (`pipewire -c filter-chain.conf`). docs/loudness.md is the how-to.
#   * speakerTuning (solnix's own; NixOS has none): a laptop's Dolby DAX3 speaker tuning as a filter-chain sink. The tuning is
#     the vendor's proprietary data, so the option takes the path of the user's own copy, never the file: at login the
#     converter (pkgs/illumos/audio/speaker-tuning.nix) writes the chain into $XDG_RUNTIME_DIR, and a second pipewire process
#     runs it, as upstream's filter-chain.service does (`pipewire -c filter-chain.conf`). Nothing derived from it reaches the
#     store or /etc. docs/speaker-tuning-dax3.md is the how-to.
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
  # The filter chain from the user's DAX3 XML (see the header), started once the daemon's socket is up. Its sink feeds
  # WirePlumber's OSS sink (monitors/oss.lua names it after /dev/dsp). A missing or unreadable file leaves the session as it was:
  # the converter fails, says why, and nothing starts.
  # With loudness on as well, the converter ends this chain with the leveller (EQ first, so the leveller makes up the
  # tuning's pregain and the limiter is last), the loudness entry isn't added, and a tuning that can't be read falls back
  # to the loudness chain alone.
  tuning = cfg.speakerTuning;
  tuningDir = "$XDG_RUNTIME_DIR/solnix-speaker-tuning";
  tuningLoudness = lib.optionalString loud.enable (" --loudness ${loudnessPlugin}"
    + lib.concatMapStrings (c: " --loudness-control ${c.name}=${num c.value}") loudnessControls);
  tuningStart = pkgs.writeScript "solnix-speaker-tuning" ''
    #!/usr/bin/sh
    /usr/bin/mkdir -p "${tuningDir}/filter-chain.conf.d" || exit 1
    /usr/bin/ln -sf ${cfg.package}/share/pipewire/filter-chain.conf "${tuningDir}/filter-chain.conf" || exit 1
    ${s.dax2pipewire}/bin/dax2pipewire ${lib.escapeShellArg tuning.dax3Xml} --profile ${lib.escapeShellArg tuning.profile} \
      --sink oss_output._dev_dsp --description "Built-in Audio (speaker tuning)"${tuningLoudness} \
      -o "${tuningDir}/filter-chain.conf.d/60-dax3.conf" || ${if loud.enable then "exec ${loudnessCmd}" else "exit 1"}
    PIPEWIRE_CONFIG_DIR="${tuningDir}" exec ${cfg.package}/bin/pipewire -c filter-chain.conf
  '';
  outputLevels = pkgs.writeScript "solnix-audio-levels" ''
    #!/usr/bin/sh
    /usr/bin/audioctl list-devices 2>/dev/null | while read -r dev rest; do
      for c in volume speaker headphones front line-out; do
        /usr/bin/audioctl set-control -d "$dev" $c 100 2>/dev/null && echo "$dev: $c 100"
      done
    done
    exit 0
  '';
  # The loudness sink (see the header): one filter-chain whose only node is solnix_loudness, started once the daemon's
  # socket is up. Its sink feeds WirePlumber's OSS sink (monitors/oss.lua names it after /dev/dsp), and at priority 2000
  # it outranks that sink's 1000, so it is the default output unless the user picked one. Its config is a store file:
  # the chain holds only the option's numbers.
  loud = cfg.loudness;
  num = v: builtins.toJSON v;
  loudnessPlugin = "${s.solnix-loudness}/lib/ladspa/solnix_loudness.so";
  # The plugin's controls as the converter takes them; loudnessConf below sets the same ones.
  loudnessControls = [
    { name = "target"; value = loud.target; } { name = "maxBoost"; value = loud.maxBoost; }
    { name = "release"; value = loud.release; } { name = "ceiling"; value = loud.ceiling; } { name = "enable"; value = 1; }
  ];
  loudnessCmd = "${cfg.package}/bin/pipewire -c ${loudnessConf}";
  loudnessConf = pkgs.writeText "solnix-loudness-filter-chain.conf" ''
    context.properties = { log.level = 0 }
    context.spa-libs = {
      audio.convert.* = audioconvert/libspa-audioconvert
      support.*       = support/libspa-support
    }
    context.modules = [
      { name = libpipewire-module-rt args = { } flags = [ ifexists nofail ] }
      { name = libpipewire-module-protocol-native }
      { name = libpipewire-module-client-node }
      { name = libpipewire-module-adapter }
      { name = libpipewire-module-filter-chain
        args = {
          node.description = "Built-in Audio (loudness)"
          media.name       = "Built-in Audio (loudness)"
          filter.graph = {
            nodes = [
              { type = ladspa name = loudness plugin = "${s.solnix-loudness}/lib/ladspa/solnix_loudness.so"
                label = solnix_loudness
                control = { "target" = ${num loud.target} "maxBoost" = ${num loud.maxBoost}
                            "release" = ${num loud.release} "ceiling" = ${num loud.ceiling} "enable" = 1 } }
            ]
            inputs  = [ "loudness:In L" "loudness:In R" ]
            outputs = [ "loudness:Out L" "loudness:Out R" ]
          }
          capture.props = {
            node.name        = "solnix_loudness"
            media.class      = Audio/Sink
            priority.session = 2000
            audio.channels   = 2
            audio.position   = [ FL FR ]
          }
          playback.props = {
            node.name      = "solnix_loudness_out"
            node.passive   = true
            target.object  = "oss_output._dev_dsp"
            audio.channels = 2
            audio.position = [ FL FR ]
          }
        }
      }
    ]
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
    loudness = {
      enable = mkEnableOption ''
        a "Built-in Audio (loudness)" output that evens out loudness between and within programs (a leveller to the
        target, at most maxBoost up and 20 dB down) and keeps the true peak under the ceiling (a 6 ms look-ahead
        limiter). It becomes the default output unless one was chosen. docs/loudness.md has the details'';
      target = mkOption {
        type = types.numbers.between (-32) 0;
        default = -16;
        description = "The loudness the leveller aims for, in LUFS (momentary, ITU-R BS.1770).";
      };
      maxBoost = mkOption {
        type = types.numbers.between 0 24;
        default = 12;
        description = "The most the leveller raises quiet audio, in dB. Audio under -70 LUFS is never raised.";
      };
      release = mkOption {
        type = types.numbers.between 0.5 7.5;
        default = 4;
        description = "How long the leveller takes to raise the gain (10% to 90%), in seconds. Lowering takes 0.5 s.";
      };
      ceiling = mkOption {
        type = types.numbers.between (-4) 0;
        default = -1;
        description = "The highest true peak the limiter lets out, in dBTP.";
      };
    };
    speakerTuning = {
      dax3Xml = mkOption {
        type = types.nullOr (types.strMatching "/.+");
        default = null;
        example = "/home/alice/dolby/DEV_0287_SUBSYS_17AA22F9_PCI_SUBSYS_22F917AA.xml";
        description = ''
          The absolute path of a Dolby DAX3 tuning XML on this machine, read at each login. With it, the session gets a
          "Built-in Audio (speaker tuning)" output that applies the file's speaker EQ (the 20-band correction and voicing, and
          the speaker PEQ) with PipeWire's builtin filters, and it becomes the default output unless one was chosen. A string,
          not a Nix path: a path would copy the vendor's file into the world-readable store. docs/speaker-tuning-dax3.md
          says how to get the file from the vendor's driver download.
        '';
      };
      profile = mkOption {
        type = types.str;
        default = "music";
        description = "The DAX3 profile to use (the file's own: dynamic, movie, music, game, voice ...).";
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
    } // lib.optionalAttrs (loud.enable && tuning.dax3Xml == null) {
      "xdg/autostart/solnix-loudness.desktop" = autostart "PipeWire loudness" (waitFor "pipewire-0" "loudness" loudnessCmd);
    } // lib.optionalAttrs (tuning.dax3Xml != null) {
      "xdg/autostart/solnix-speaker-tuning.desktop" = autostart "PipeWire speaker tuning" (waitFor "pipewire-0" "speaker-tuning" "${tuningStart}");
    };
  };
}
