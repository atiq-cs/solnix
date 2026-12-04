{ config, lib, ... }:
# modules/config/project.nix -- /etc/project, the project(5) database, generated for every system.
#
# Every SMF method that runs as a user other than root starts in that user's default project: librestart's
# get_projid() calls getdefaultproj(3PROJECT), and the method fails when it finds nothing ("Missing passwd or
# project entry for ":default"").  pam_unix_cred's pam_setcred() makes the same lookup for a login.  So without the
# stock default and group.staff entries, site/solnix-census (daemon), network/netcfg (netcfg) and a greetd login
# (cosmic-greeter) all fail.
#
# The file is generated, as pam.nix generates pam.conf: the gate's stock file (./project.stock, sha256 0b4ce25c...,
# the same bytes as illumos-stock-etc-var's etc/project) plus solnix.projects.  It cannot be left to the stock
# tree, since install-be lays that only into a fresh BE: in a BE cloned from a generation that owned /etc/project,
# install-be removes the stale link and nothing puts the stock file back.
#
# projadd(8) and projmod(8) write a new file and rename it over the link, so their changes last until the next
# generation, as with any generated /etc file on NixOS.
{
  options.solnix.projects = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "user.postgres:100::postgres::project.max-shm-memory=(privileged,8589934592,deny)" ];
    description = ''
      project(5) entries appended to the stock /etc/project (system, user.root, noproject, default and
      group.staff), one line each, without the newline.  The queue builder adds its solnix-builder project here.
    '';
  };

  options.solnix.staffProjectAttributes = lib.mkOption {
    type = lib.types.listOf lib.types.str;
    default = [ ];
    example = [ "project.max-shm-ids=(privileged,4096,deny)" "project.max-sem-ids=(privileged,4096,deny)" ];
    description = ''
      resource_controls(7) attributes for the stock group.staff project, where every staff login runs.  They go
      on its line in place, joined with ";": a second group.staff line would be shadowed by the first.  With the
      list empty, /etc/project is the stock file byte for byte.  prctl(1) changes last only until the next boot.
    '';
  };

  config.environment.generatedEtc.project =
    let
      attrs = lib.concatStringsSep ";" config.solnix.staffProjectAttributes;
      stock = builtins.readFile ./project.stock;
      staffLine = "group.staff:10::::\n";
    in
    # The replace is a no-op if the stock line ever changes, so fail loudly instead of dropping the settings.
    assert attrs == "" || lib.hasInfix staffLine stock
      || throw "solnix.staffProjectAttributes: project.stock has no '${lib.removeSuffix "\n" staffLine}' line";
    (if attrs == "" then stock else builtins.replaceStrings [ staffLine ] [ "group.staff:10::::${attrs}\n" ] stock)
    + lib.concatMapStrings (l: l + "\n") config.solnix.projects;
}
