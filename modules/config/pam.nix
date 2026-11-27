{ config, lib, pkgs, ... }:
# modules/config/pam.nix -- security.pam.services (NixOS's option, nixos/modules/security/pam.nix) and the
# /etc/pam.conf it lands in. Only enableGnomeKeyring is modelled.
#
# illumos libpam reads one file, /etc/pam.conf (pam_impl.h PAM_CONFIG): there is no pam.d. A service with no lines
# of its own uses the "other" stack, and a service that has lines for one module type (auth, account, session,
# password) no longer sees "other" for that type, but still does for the rest (pam_framework.c read_pam_conf). So a
# service that adds a module to a type it has no stock lines for gets "other"'s lines for that type, renamed, first.
#
# /etc/pam.conf is generated for every system, as NixOS generates /etc/pam.d: the gate's stock file
# (./pam.conf.stock, a copy of usr/src/lib/libpam/pam.conf, sha256 654a7ff7...) plus those lines. So local edits to
# it don't survive a new generation, as on NixOS. install-be lays it as a copy (etc_copy).
#
# enableGnomeKeyring adds pam_gnome_keyring.so, as NixOS does: "auth optional" (the module keeps the password), then
# "session optional ... auto_start" (it starts gnome-keyring-daemon --login, which unlocks the login keyring with it,
# or creates the keyring). How this departs from NixOS, and why:
#   * The module is 64-bit (every solnix library is), and libpam fails a stack whose module it cannot load, optional
#     or not (pam_framework.c load_modules): a 32-bit client failed pam_authenticate with "Dlopen failure". The gate's
#     own PAM programs are 32-bit, so the services they use are refused, "other" included. NixOS's default, login, is
#     one of them, so the display manager's own service (greetd) gets the lines.
#   * No password line, through which NixOS's passwd(1) changes the keyring's password too: there is no 64-bit
#     passwd. After a password change the daemon asks for the old keyring password once.
#   * A BE booted from an older generation, whose install-be predates this module, keeps this pam.conf copy, and with
#     it this generation's module path. Once a garbage collection removes that path, greetd's auth stack cannot load
#     the module and fails; ssh and the console use other services and still work.
let
  inherit (lib) mkOption types filterAttrs attrNames concatMapStrings;
  cfg = config.security.pam.services;
  stock = builtins.readFile ./pam.conf.stock;
  module = "${pkgs.solnix.gnome-keyring}/lib/amd64/security/pam_gnome_keyring.so";
  # Every service a 32-bit program opens: the pam_start() names in the gate's usr/src/cmd, checked with file(1) on
  # solnix-4a5822399e3f, and "other", which every service without lines of its own uses.
  refused = [ "other" "login" "su" "embedded_su" "passwd" "cron" "rlogin" "krlogin" "rsh" "krsh" "rexec" "telnet"
              "ktelnet" "init" "sac" "ttymon" "sys-suspend" "uucp" "vtdaemon" ];

  # libpam matches service names without regard to case (strcasecmp), so these checks fold it too.
  stockLines = lib.splitString "\n" stock;
  linesOf = svc: type:
    let re = "${lib.escapeRegex (lib.toLower svc)}[ \t]+${type}[ \t].*"; in
    builtins.filter (l: builtins.match re (lib.toLower l) != null) stockLines;
  # The stack a service's new line for <type> joins: its own stock lines, which libpam runs first (it appends a
  # service's lines in file order), or, with none, "other"'s lines renamed, which the new line would otherwise hide.
  baseLines = svc: type:
    if linesOf svc type != [ ] then ""
    else concatMapStrings (l: "${svc}${lib.removePrefix "other" l}\n") (linesOf "other" type);

  # The lines one service adds: auth and session stacks with the keyring module last in each.
  serviceLines = svc: ''
    #
    # security.pam.services.${svc}.enableGnomeKeyring (modules/config/pam.nix)
    #
  '' + baseLines svc "auth" + "${svc}\tauth optional\t\t${module}\n"
    + baseLines svc "session" + "${svc}\tsession optional\t${module} auto_start\n";

  keyringServices = attrNames (filterAttrs (_: s: s.enableGnomeKeyring) cfg);
in
{
  options.security.pam.services = mkOption {
    type = types.attrsOf (types.submodule {
      options.enableGnomeKeyring = mkOption {
        type = types.bool;
        default = false;
        description = ''
          If enabled, pam_gnome_keyring will attempt to automatically unlock the user's default Gnome keyring upon
          login. If the user login password does not match their keyring password, Gnome Keyring will prompt
          separately after login. Only for a service whose program is 64-bit.
        '';
      };
    });
    default = { };
    description = "PAM services with lines of their own in /etc/pam.conf; the rest use its \"other\" stack.";
  };

  config = {
    assertions = lib.concatMap (svc: [
      {
        assertion = builtins.match "[A-Za-z0-9_.-]+" svc != null;
        message = "security.pam.services.\"${svc}\": a pam.conf(5) service name is one word of [A-Za-z0-9_.-].";
      }
      {
        assertion = !(builtins.elem (lib.toLower svc) refused);
        message = ''
          security.pam.services.${svc}.enableGnomeKeyring: 32-bit programs authenticate through the ${svc}
          service on illumos, and pam_gnome_keyring.so is 64-bit, so libpam would fail them. Set it on the
          display manager's service instead (greetd, which services.desktopManager.cosmic uses).
        '';
      }
    ]) keyringServices;

    environment.generatedEtc."pam.conf" = stock + concatMapStrings serviceLines keyringServices;
  };
}
