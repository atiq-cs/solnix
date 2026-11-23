{ config, lib, pkgs, ... }:
# modules/config/solnix-apps.nix -- app identity for sandboxed desktop apps (docs/xdg-desktop-portal-illumos.md).
#
# solnix-app-launch (pkgs.solnix.solnix-sandbox) starts an app in a process contract whose service FMRI is
# "app:/<app-id>", and xdg-desktop-portal reads the caller's app id from there, as it reads /.flatpak-info on Linux.
# Setting a contract's FMRI needs the contract_identity privilege, so this module grants it to the launcher alone,
# for every user, through an RBAC entry in the "Basic Solaris User" profile (policy.conf's PROFS_GRANTED): run as
# `pfexec solnix-app-launch <app-id> <program>`.  The launcher drops the privilege before it execs the app, and the
# kernel refuses an app's own pfexec of the launcher, since the grant would exceed the app's limit set.
#
# pfexecd reads /etc/security/exec_attr itself and not exec_attr.d/ (measured), so the generation owns that file
# whenever any module adds a line to solnix.execAttr (solnix-document-portal.nix does too): the gate's stock one
# (./exec_attr.stock, sha256 c68c66b4..., the same file as exec_attr.d/SUNWcs) plus those lines.
let
  cfg = config.solnix.apps;
  launcher = "${cfg.package}/bin/solnix-app-launch";
in
{
  options.solnix.execAttr = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    internal = true;
    default = [ ];
    description = ''
      exec_attr(5) lines appended to the stock /etc/security/exec_attr.  Every module that grants a program a
      privilege through pfexec adds its line here, since only one module can own the file.
    '';
  };

  options.solnix.apps = {
    enable = lib.mkEnableOption "app identity for sandboxed apps: pfexec solnix-app-launch <app-id> <program>";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.solnix.solnix-sandbox;
      defaultText = "pkgs.solnix.solnix-sandbox";
      description = "The package that provides solnix-app-launch and solnix-app-id.";
    };
  };

  config = lib.mkMerge [
    (lib.mkIf cfg.enable {
      environment.systemPackages = [ cfg.package ];
      solnix.execAttr = [ "Basic Solaris User:suser:cmd:::${launcher}:privs=contract_identity" ];
    })
    (lib.mkIf (config.solnix.execAttr != [ ]) {
      environment.generatedEtc."security/exec_attr" = builtins.readFile ./exec_attr.stock
        + lib.concatMapStrings (l: l + "\n") config.solnix.execAttr;
    })
  ];
}
