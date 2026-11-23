{ config, lib, pkgs, ... }:
# modules/config/solnix-document-portal.nix -- the mount privilege xdg-document-portal needs on illumos
# (docs/xdg-desktop-portal-illumos.md, "Document portal").
#
# xdg-document-portal serves its per-app file view as a FUSE file system.  illumos has no FUSE kernel module, so
# libfuse-solnix (pkgs.solnix.libfuse-solnix) serves the same API over a loopback NFSv3 server and mounts it with
# solnix-fuse-mount, run through pfexec.  That helper needs sys_mount and net_privaddr, so this module grants exactly
# those two to it, for every user, through the "Basic Solaris User" profile; it is solnix's stand-in for NixOS's
# setuid fusermount3 wrapper (programs.fuse), and the helper allows only the caller's own server on the caller's own
# $XDG_RUNTIME_DIR/doc (src/libfuse-solnix/fuse-mount.c).
let
  cfg = config.solnix.sandbox.documentPortal;
in
{
  options.solnix.sandbox.documentPortal = {
    enable = lib.mkEnableOption "the document portal's FUSE mounts (libfuse-solnix's solnix-fuse-mount, via pfexec)";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.solnix.libfuse-solnix;
      defaultText = "pkgs.solnix.libfuse-solnix";
      description = "The libfuse-solnix package whose solnix-fuse-mount gets the mount privileges.";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.systemPackages = [ cfg.package ];
    solnix.execAttr =
      [ "Basic Solaris User:suser:cmd:::${cfg.package}/bin/solnix-fuse-mount:privs=sys_mount,net_privaddr" ];
  };
}
