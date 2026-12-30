# modules/config/openssh.nix -- services.openssh, a subset of NixOS's
# (nixos/modules/services/networking/ssh/sshd.nix): a settings attrset that
# renders /etc/ssh/sshd_config, so a config can set one key (PasswordAuthentication,
# PermitRootLogin, ...) without replacing the whole file.
#
# Before this, base.nix wrote sshd_config as one fixed string in
# environment.generatedEtc, so disabling password logins meant replacing the
# entire file with lib.mkForce and copying the other lines, which drifts when
# base.nix changes.  Now base.nix sets the defaults through services.openssh.settings
# (each with mkDefault), and a config overrides a single key.
#
# The sshd SMF service itself stays in base.nix; this module owns only the
# generated config.  settings follows NixOS's shape: a bool renders yes/no, a
# list renders space-joined on one line (sshd's multi-value form, e.g.
# AuthorizedKeysFile), a string or int renders verbatim.  null drops the key.
{ config, lib, pkgs, ... }:

let
  cfg = config.services.openssh;
  t = lib.types;

  # renderValue V : the sshd_config token(s) for a settings value.  bool -> yes/no
  # (sshd's spelling), list -> space-joined (one directive, several arguments),
  # int/str -> as written.
  renderValue = v:
    if lib.isBool v then (if v then "yes" else "no")
    else if lib.isList v then lib.concatStringsSep " " (map toString v)
    else toString v;

  # renderLine KEY VALUE : "Key Value", or "" for a null value (the key is omitted).
  renderLine = k: v: if v == null then "" else "${k} ${renderValue v}";

  # the config file: every non-null setting, one per line, in a stable (sorted) order.
  sshdConfig = lib.concatStringsSep "\n"
    (lib.filter (s: s != "")
      (lib.mapAttrsToList renderLine cfg.settings))
    + "\n" + cfg.extraConfig;
in
{
  options.services.openssh = {
    enable = lib.mkOption {
      type = t.bool; default = true;
      description = "Generate /etc/ssh/sshd_config from services.openssh.settings.  The sshd service is defined in base.nix.";
    };

    settings = lib.mkOption {
      type = t.attrsOf (t.nullOr (t.oneOf [ t.bool t.int t.str (t.listOf t.str) ]));
      default = { };
      example = { PasswordAuthentication = false; PermitRootLogin = "no"; };
      description = ''
        sshd_config keywords, as in NixOS's services.openssh.settings.  Each key is a
        sshd_config directive; a bool renders yes/no, a list renders its elements
        space-joined on one line, a string or int renders verbatim, and null drops the
        key.  base.nix sets the solnix defaults (UsePAM, PasswordAuthentication,
        PermitRootLogin, ...) with mkDefault, so a config overrides one without
        restating the rest.
      '';
    };

    extraConfig = lib.mkOption {
      type = t.lines; default = "";
      description = "Extra verbatim lines appended to sshd_config, for directives the settings attrset cannot express (Match blocks).";
    };
  };

  config = lib.mkIf cfg.enable {
    environment.generatedEtc."ssh/sshd_config" = sshdConfig;
  };
}
