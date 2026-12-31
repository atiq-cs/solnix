# modules/config/installer-gui.nix -- solnix.installer.gui: the graphical installer (cosmonaut-installer with the solnix
# engine, pkgs/illumos/desktop/cosmonaut) and the system service it needs. DEFAULT OFF.
#
# NixOS's graphical installer (installation-cd-graphical-calamares.nix) runs Calamares in the live session and
# `pkexec nixos-install` from it. Here the split is cosmonaut's own: the GUI runs as the session user and talks over the
# system bus to its daemon (dev.cosmonaut.Installer1), which runs solnix-generate-config, then solnix-install. How this
# departs from NixOS, and why:
#   * No polkit. The daemon runs as its own unprivileged user under SMF (no D-Bus activation here, dbus.nix), and the
#     two programs it needs as root, solnix-install and reboot(8), it runs through pfexec: the RBAC profile below grants
#     exactly those two paths uid 0 (uid, not euid: solnix-install is a shell script and checks the real uid). The
#     pattern is lx-apps.nix's (one profile, exact paths, held by one account).
#   * Who may drive it is the bus policy: only the users in `users` may call the daemon (on the live media, root, whose
#     session it is), as Calamares' pkexec rule is live-media-only on NixOS.
{ config, lib, pkgs, ... }:
let
  cfg = config.solnix.installer.gui;
  # On the live media the package comes from the media store at run time (scripts/live/solnix-gui-start): named as a
  # string, it stays out of the ramdisk closure, which has no room for it.
  pkg = if cfg.fromMediaStore then builtins.unsafeDiscardStringContext "${cfg.package}" else cfg.package;
  install = "${config.system.build.solnixInstall}";
  # pfexec looks the command up by its resolved path, and /usr/sbin is a link into the store: a grant for
  # /usr/sbin/reboot never matched, and the installer's restart button did nothing.
  reboot = "${pkgs.solnix.world}/usr/sbin/reboot";
  generateConfig = config.system.build.solnixGenerateConfig;
  profile = "solnix Installer";
  user = "cosmonaut";
  uid = 30082;
  # The daemon's bus policy, in place of upstream's (which lets anyone call it and leaves the check to polkit).
  busPolicy = pkgs.writeTextFile {
    name = "cosmonaut-installer-dbus-policy";
    destination = "/share/dbus-1/system.d/dev.cosmonaut.Installer1.conf";
    text = ''
      <!DOCTYPE busconfig PUBLIC "-//freedesktop//DTD D-BUS Bus Configuration 1.0//EN"
       "http://www.freedesktop.org/standards/dbus/1.0/busconfig.dtd">
      <busconfig>
        <policy user="${user}">
          <allow own="dev.cosmonaut.Installer1"/>
        </policy>
      ${lib.concatMapStrings (u: ''
        <policy user="${u}">
          <allow send_destination="dev.cosmonaut.Installer1"/>
        </policy>
      '') cfg.users}</busconfig>
    '';
  };
in
{
  options.solnix.installer.gui = {
    enable = lib.mkEnableOption "the graphical installer (cosmonaut-installer) and its daemon";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.solnix.cosmonaut-installer;
      defaultText = lib.literalExpression "pkgs.solnix.cosmonaut-installer";
      description = "The cosmonaut-installer build with the solnix engine.";
    };
    fromMediaStore = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Live media: leave the package out of the system closure and the daemon disabled at boot. solnix-gui-start
        realises the package from the media store and enables the daemon when it starts the session.
      '';
    };
    users = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "root" ];
      description = "Users who may run the installer (call its daemon on the system bus).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = lib.optional (!cfg.fromMediaStore) pkg;
    services.dbus = { enable = true; packages = [ busPolicy ]; };

    users.groups.${user}.gid = uid;
    users.users.${user} = {
      inherit uid; group = user; description = "solnix graphical installer daemon";
      home = "/var/lib/cosmonaut"; createHome = true; shell = "/usr/bin/false"; hashedPassword = null;
      profiles = [ profile ];
    };

    # pfexec reads /etc/security/exec_attr itself (solnix-apps.nix), so the two lines go there.
    solnix.execAttr = [
      "${profile}:solaris:cmd:::${install}:uid=0;gid=0"
      "${profile}:solaris:cmd:::${reboot}:uid=0;gid=0"
    ];

    smf.services = {
      # prof_attr(5) names the profile; i.rbac merges a fragment only when it is newer than the target, and store
      # files are dated 1970, so it is written at boot, as lx-apps.nix does.
      cosmonaut-installer-rbac = {
        enable = true;
        category = "site";
        description = "solnix graphical installer: the RBAC profile its daemon runs solnix-install with";
        model = "transient";
        requires = [ "svc:/system/rbac:default" ];
        start.exec = "/usr/bin/ksh93 -c ${lib.escapeShellArg ''
          printf '%s\n' ${lib.escapeShellArg "${profile}:::Install solnix from the graphical installer:"} > /etc/security/prof_attr.d/solnix-installer
          /usr/sbin/svcadm refresh svc:/system/rbac:default
        ''}";
        stop.exec = ":true";
      };
      cosmonaut-installer = {
        enable = !cfg.fromMediaStore;
        category = "application";
        description = "solnix graphical installer daemon (dev.cosmonaut.Installer1)";
        inherit user;
        group = user;
        # The install runs in the daemon's contract: a core or signal there (solnix-install's cleanup cored in
        # umount -f, measured in KVM) must not make svc.startd restart the daemon while it still owes a reply.
        ignoreError = [ "core" "signal" ];
        # svc.startd starts the method in the user's home, so the home must exist first.
        requires = [ "svc:/system/dbus:default" "svc:/site/cosmonaut-installer-rbac:default"
          "svc:/site/solnix-create-homes:default" ];
        # The engine finds its programs by these paths, the ones the profile names (pfexec matches the exact path).
        environment = {
          SOLNIX_ENGINE_INSTALL = install;
          SOLNIX_ENGINE_GENERATE_CONFIG = "${generateConfig}";
          SOLNIX_ENGINE_STAGE = "/var/tmp/cosmonaut/stage";
          PATH = "/run/current-system/sw/bin:/usr/bin:/usr/sbin";
          RUST_LOG = "info";
        };
        start.exec = "/usr/bin/bash -c ${lib.escapeShellArg
          "/usr/bin/mkdir -p -m 0700 /var/tmp/cosmonaut && exec ${pkg}/bin/cosmonaut-installer-daemon &"}";
      };
    };
  };
}
