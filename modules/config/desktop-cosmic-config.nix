# desktop-cosmic-config.nix: the config half of services.desktopManager.cosmic (desktop-cosmic.nix).
{ config, lib, pkgs, cfg, s, mesa, greeterUid }:
let
  inherit (lib) mkIf;
  # COSMIC_DRM_ALLOW_DEVICES (cfg.drmAllowDevices), for the greeter's compositor and the session's alike.
  allowEnv = lib.optionalString (cfg.drmAllowDevices != [ ]) " COSMIC_DRM_ALLOW_DEVICES=${lib.concatStringsSep "," cfg.drmAllowDevices}";
  # hardware.graphics.nvidia.extendDesktop (nvidia-drm, CPU copy) or .extendDesktopNouveau (nouveau, card1
  # renders its own head): the session may open card1 too; the greeter keeps allowEnv.
  # An empty list already allows every card.
  sessionAllow = if (config.hardware.graphics.nvidia.extendDesktop || config.hardware.graphics.nvidia.extendDesktopNouveau) && cfg.drmAllowDevices != [ ]
    then lib.unique (cfg.drmAllowDevices ++ [ "card1" ]) else cfg.drmAllowDevices;
  greeter = s.cosmic-greeter;

  # fprintd holds a device claim in process memory and releases it only on an explicit Release or when the
  # claiming D-Bus connection drops.  cosmic-greeter loads pam_fprintd for the whole greeter session, so its
  # claim survives a cancelled or failed verify until the greeter exits, and the next login attempt is refused
  # "Device was already claimed" and falls back to the password (seen on the X1 Extreme Gen 5: the same fprintd
  # process denied the greeter's Claim on two attempts 28 minutes apart).  Restarting fprintd clears the stale
  # claim, so greetd's start method restarts it first and waits (bounded) for it to come back online, giving
  # every greeter cycle a freshly unclaimed reader.  Guarded on services.fprintd.enable: with no fprintd there
  # is no claim to clear and no svc:/site/fprintd to restart.  The paired `requires` dependency below makes
  # fprintd online before greetd's method runs, so this restart always acts on a running daemon.
  fprintdEnabled = config.services.fprintd.enable;
  fprintdReset = lib.optionalString fprintdEnabled
    "svcadm restart svc:/site/fprintd:default; i=0; while [ $i -lt 50 ]; do [ \"$(svcs -Ho state svc:/site/fprintd:default 2>/dev/null)\" = online ] && break; sleep 0.2; i=$((i+1)); done; ";

  # greetd.toml (NixOS services.greetd.settings): cosmic-greeter-start as the cosmic-greeter user.
  # PATH explicitly: a greetd session gets only the PAM environment (measured: no PATH).
  greetdToml = ''
    [terminal]
    vt = ${toString cfg.vt}
    [general]
    service = "greetd"
    [default_session]
    user = "cosmic-greeter"
    command = "/usr/bin/env PATH=/run/current-system/sw/bin:/usr/bin:/usr/sbin XCURSOR_THEME=Pop${allowEnv} COSMIC_COMP=${s.cosmic-comp}/bin/cosmic-comp ${greeter}/bin/cosmic-greeter-start"
  '';
  start = cmd: "/usr/bin/bash -c ${lib.escapeShellArg cmd}";
  # NixOS xdg.icons.fallbackCursorThemes (the cosmic module: [ "Cosmic" ]): the "default" theme cosmic-comp loads
  # when XCURSOR_THEME is unset; Cosmic inherits Pop, whose cursors/ it finds. Without it comp drew its built-in cursor.
  fallbackCursorTheme = pkgs.writeTextFile {
    name = "fallback-cursor-theme";
    text = "[Icon Theme]\nInherits=Cosmic\n";
    destination = "/share/icons/default/index.theme";
  };
  # cosmic-term's default monospace font (its config font_name, libcosmic default "Noto Sans Mono").  btm and
  # htop plot their graphs in Braille Patterns (U+2800-28FF), and cosmic-term has no built-in glyph drawing for
  # that block, so it draws braille from whatever font its text stack (cosmic-text 0.19 / fontdb 0.23) resolves
  # the cell to.  No terminal font the maintainer likes carries braille, so cosmic-text fell back to a
  # proportional font (DejaVu Sans, 0.732 em in a 0.600 em cell) and every graph row ran blocky and double-wide.
  # wezterm stays crisp because it draws braille itself (its custom_block_glyphs), bypassing the font.
  #
  # The fix teaches cosmic-term to do the same: the cosmic-term-braille-fixup.py prep hook (below) patches the
  # vendored iced_tiny_skia text renderer (the backend solnix runs cosmic-term with, ICED_BACKEND=tiny-skia) to
  # rasterize U+2800-28FF as a cell-filled 2x4 dot grid rather than taking the font glyph.  That is
  # font-agnostic, so the terminal keeps the maintainer's preferred
  # face.  FiraCode Nerd Font Mono is that face (the mono it uses in wezterm, GNOME, VS Code and kmscon); its
  # monospaced variant is named here so cosmic-text treats it as the mono primary.  cosmic-config reads this as
  # the system default for the key when the user has set no override (libcosmic cosmic-config get ->
  # get_system_default, which reads <XDG_DATA_DIR>/cosmic/<app-id>/v<version>/<key>); the value is a RON string.
  # A user who prefers another terminal font sets it in cosmic-term Settings, and that override wins.
  cosmicTermFontDefault = pkgs.writeTextFile {
    name = "cosmic-term-font-default";
    text = ''"FiraCode Nerd Font Mono"'';
    destination = "/share/cosmic/com.system76.CosmicTerm/v1/font_name";
  };
in
{
  assertions = [{
    assertion = config.hardware.graphics.i915.attachAtBoot;
    message = ''
      services.desktopManager.cosmic opens the i915 DRM node, which runs the first
      inteldrm modeset. src/drm-port/i915/STAGED-ATTACH-PLAN.md allows that only
      after stage 1 passed; set hardware.graphics.i915.attachAtBoot first.
    '';
  }];

  solnix.roles = [ "cosmic-desktop" ];
  # xwayland: NixOS's cosmic module adds it to the core packages when xwayland.enable; cosmic-comp runs `Xwayland` from PATH
  environment.systemPackages = [ s.wayland s.libdrm mesa s.greetd ] ++ cfg.packages ++ [ fallbackCursorTheme cosmicTermFontDefault ]
    ++ lib.optional cfg.xwayland.enable s.xwayland
    # NixOS's cosmic module (adwaita-icon-theme, xdg-user-dirs; xdg.sounds: sound-theme-freedesktop) and graphical-desktop
    # (xdg-utils). Not in cfg.packages, as NixOS keeps them out of its COSMIC list.
    ++ (with s; [ adwaita-icon-theme xdg-user-dirs sound-theme-freedesktop xdg-utils ])
    # Help on the desktop (COSMIC has none): the Solnix Manual entry (NixOS's nixos-help), the man: URI handler
    # (xdg-open man:ls) and the launcher's "man <word>" search (pkgs/illumos/desktop/help.nix).
    ++ lib.optional config.documentation.man.enable s.solnix-help;
  # NixOS cosmic: services.avahi (mdnsd here); the gate's perl scripts (lp, lpstat, print-service) need /usr/perl5/bin.
  solnix.defaults.mdns = lib.mkDefault true;
  # NixOS graphical-desktop.nix: services.pipewire with pulse (alsa has no illumos arm: audio(4I) is the OSS backend)
  services.pipewire = { enable = lib.mkDefault true; pulse.enable = lib.mkDefault true; };
  # NixOS cosmic.nix: xdg.portal with the cosmic backend, and cosmic-portals.conf from configPackages prefers it.
  # Not xdg-desktop-portal-gtk (NixOS's second backend): solnix has no package for it.
  xdg.portal = {
    enable = true;
    extraPortals = [ s.xdg-desktop-portal-cosmic ];
    configPackages = lib.mkDefault [ s.xdg-desktop-portal-cosmic ];
  };
  # NixOS cosmic.nix: fira, noto-fonts, open-sans; graphical-desktop.nix: fonts.enableDefaultPackages. Plus the CJK
  # Noto pair (noto-fonts has no CJK), which this list carried before fonts.nix. fontdb (cosmic-text) reads
  # /etc/fonts/fonts.conf and its includes itself, so COSMIC and fontconfig programs see the same fonts.
  # nerd-fonts-fira-code is cosmic-term's default terminal face (see cosmicTermFontDefault above); braille there
  # comes from the iced_tiny_skia fixup, not the font, so the face needs no braille glyph.
  fonts.packages = with s; [ fira noto-fonts open-sans noto-fonts-cjk-sans noto-fonts-cjk-serif nerd-fonts-fira-code ];
  fonts.enableDefaultPackages = lib.mkDefault true;
  # NixOS graphical-desktop.nix: services.speechd (Firefox's Web Speech API, screen readers).
  services.speechd.enable = lib.mkDefault true;
  solnix.perl5Mediator.enable = lib.mkDefault true;

  # What the session finds through /run/current-system/sw/share, as NixOS links it: cosmic.nix (backgrounds,
  # cosmic*), xdg.icons (icons, pixmaps), xdg.menus (applications, desktop-directories), xdg.mime, dbus.nix,
  # displayManager's wayland-sessions (the greeter's session list) and metainfo (app-library, store).
  environment.pathsToLink = [
    "/share/applications" "/share/desktop-directories" "/share/icons" "/share/pixmaps" "/share/mime"
    "/share/metainfo" "/share/wayland-sessions" "/share/dbus-1" "/share/backgrounds"
    "/share/cosmic" "/share/cosmic-layouts" "/share/cosmic-themes"
    "/share/sounds" "/etc/xdg"   # NixOS xdg.sounds; xdg.autostart + programs/environment.nix (sw/etc/xdg)
  ];
  # NixOS programs/environment.nix + xdg/icons.nix: XDG_DATA_DIRS and XCURSOR_PATH per profile (system, the
  # user's ~/.nix-profile, default), so apps installed with home-manager or nix profile show up too.
  environment.profileRelativeSessionVariables = {
    XDG_DATA_DIRS = [ "/share" ];
    XCURSOR_PATH = [ "/share/icons" "/share/pixmaps" ];
    # NixOS programs/environment.nix: cosmic-session's autostart scan ($dir/autostart) and xdg-user-dirs read these.
    XDG_CONFIG_DIRS = [ "/etc/xdg" ];
  };
  environment.sessionVariables.XDG_CONFIG_DIRS = [ "/etc/xdg" ];   # ahead of the profile ones, as NixOS

  # libEGL/libgbm find iris/GBM in Mesa's own prefix (its compiled-in paths), so no
  # /run/opengl-driver indirection. The ICD file is for whichever Vulkan loader an app ships.
  environment.variables = {
    VK_DRIVER_FILES = "${mesa}/share/vulkan/icd.d/intel_icd.x86_64.json";
    XDG_SESSION_TYPE = "wayland";
    XDG_CURRENT_DESKTOP = "COSMIC";
    XCURSOR_PATH = [ "$HOME/.icons" "$HOME/.local/share/icons" ];   # ahead of the profile ones, as NixOS
    X11_BASE_RULES_XML = "${s.xkeyboard-config}/share/X11/xkb/rules/base.xml";
    X11_EXTRA_RULES_XML = "${s.xkeyboard-config}/share/X11/xkb/rules/base.extras.xml";
    COSMIC_RENDER_DEVICE = cfg.drmDevice;
    # shortcut: Mesa allocates no render-compressed (CCS) buffers. cosmic-comp scanned out Y_TILED_GEN12_RC_CCS_CC
    # buffers and the panel flashed on every pointer-motion commit (the X1E5, cosmic6); drop once that is understood.
    INTEL_DEBUG = "noccs";
  } // lib.optionalAttrs (sessionAllow != [ ]) {
    COSMIC_DRM_ALLOW_DEVICES = lib.concatStringsSep "," sessionAllow;
  };
  environment.generatedEtc = {
    # pop-launcher reads plugins from /etc/pop-launcher/plugins (its src/lib.rs SYSTEM_PLUGINS) as well as its own
    # store path, so the man plugin needs no launcher rebuild. bin is the plugin's absolute store path.
    "pop-launcher/plugins/man/plugin.ron" = lib.mkIf config.documentation.man.enable
      (builtins.replaceStrings [ "@out@" ] [ "${s.solnix-help}" ] (builtins.readFile ../../pkgs/illumos/desktop/help/plugin.ron));
    "greetd/config.toml" = greetdToml;
  };
  # PAM: greetd and cosmic-greeter use the stock "other" stack (pam_authtok_get, pam_unix_auth, ...;
  # /etc/pam.conf), the analog of NixOS's default security.pam.services entry, plus gnome-keyring's
  # lines for greetd when services.gnome.gnome-keyring is on (./pam.nix).

  # NixOS (services.seatd): a `seat` group may open the seat. The greeter is in it; desktop
  # users join it with extraGroups = [ "seat" ] (the X1E5: its desktop user), as on NixOS.
  users.groups.seat = { gid = greeterUid + 2; members = [ "cosmic-greeter" ]; };
  users.groups.cosmic-greeter.gid = greeterUid;
  users.users.cosmic-greeter = {
    uid = greeterUid; group = "cosmic-greeter"; description = "COSMIC login greeter user";
    home = "/var/lib/cosmic-greeter"; shell = "/usr/bin/false"; hashedPassword = null;
  };

  # The system bus (NixOS has it always on): cosmic-greeter-daemon and cosmic-comp use it.
  services.dbus = { enable = true; packages = [ greeter ]; };
  # NixOS's cosmic module turns on services.upower (and power-profiles via system76-power), services.accounts-daemon
  # and, by default, networking.networkmanager. Here their D-Bus stand-ins: the battery and power mode, who is an
  # administrator (Settings > Users), and the network applet. systemd gives NixOS timedated (Settings > Time zone).
  services.solnix-power.enable = lib.mkDefault true;
  services.solnix-accounts.enable = lib.mkDefault true;
  services.solnix-timedate.enable = lib.mkDefault true;
  services.solnix-nm.enable = lib.mkDefault true;

  smf.services = mkIf cfg.greeter {
    # NixOS services.seatd (no logind): cosmic-comp's libseat talks to it over /var/run/seatd.sock.
    seatd = {
      enable = true;
      category = "system"; description = "seatd seat management daemon (libseat)";
      start.exec = start "${s.seatd}/bin/seatd -g seat &";
      requires = [ "svc:/system/filesystem/local:default" ];
      # As NixOS's seatd.nix: the compositor holds its seat through this daemon.
      restartIfChanged = false;
    };
    cosmic-greeter-daemon = {
      enable = true;
      category = "application"; description = "COSMIC greeter D-Bus daemon (com.system76.CosmicGreeter)";
      start.exec = start "${greeter}/bin/cosmic-greeter-daemon &";
      requires = [ "svc:/system/dbus:default" ];
    };
    greetd = {
      enable = true;
      category = "application"; description = "greetd login manager running cosmic-greeter";
      # /tmp/.X11-unix + .ICE-unix: where Xwayland's listen socket (smithay binds /tmp/.X11-unix/X<n>, it makes no dir) and libICE's
      # go. NixOS gets both from systemd-tmpfiles' x11.conf (D 1777 root root); /tmp is a tmpfs here, so they are made at every boot.
      start.exec = start "${fprintdReset}${lib.optionalString cfg.xwayland.enable "mkdir -p -m 1777 /tmp/.X11-unix /tmp/.ICE-unix && chmod 1777 /tmp/.X11-unix /tmp/.ICE-unix && "}mkdir -p -m 0755 /run/cosmic-greeter /var/lib/cosmic-greeter && chown cosmic-greeter /run/cosmic-greeter /var/lib/cosmic-greeter && ${s.greetd}/bin/greetd --config /etc/greetd/config.toml &";
      requires = [ "svc:/milestone/multi-user:default" "svc:/system/seatd:default" "svc:/application/cosmic-greeter-daemon:default" ]
        ++ lib.optional fprintdEnabled "svc:/site/fprintd:default";
      # The user's session lives in greetd's contract: at logout cosmic-session SIGKILLs the panel and its applets
      # abort with cores (measured on the X1 Extreme Gen 5), which svc.startd took as greetd failing and restarted it (as ssh.xml).
      ignoreError = [ "core" "signal" ];
      # NixOS greetd.nix: "Don't kill a user session when using nixos-rebuild".  The stop method kills the contract.
      restartIfChanged = false;
    };
  };
}
