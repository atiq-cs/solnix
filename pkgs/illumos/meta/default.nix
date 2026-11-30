# pkgs/illumos/meta: package metadata for the solnix package set, as nixpkgs' meta attribute:
# description, homepage, license (lib.licenses values) and mainProgram, looked up by pname.
#
# Every solnix package is a bare builtins.derivation (mk-src-pkg, cargoPkg, goPkg, the illumos
# components), and none of the builders takes a meta argument, so `nix search`, `nix-env -qa
# --description` and `nix run` (which runs bin/<meta.mainProgram or pname>) had nothing to read.
# withMeta adds meta the way nixpkgs' lib.addMetaAttrs does, outside the derivation:
#
#   withMeta drv = drv // { meta = <table entry> // drv.meta; }
#
# so meta never reaches a builder's environment and no drvPath or outPath moves.  A package's own
# meta wins, as in nixpkgs.  NB: callers apply it to the set they hand to users (lib/host-pkgs.nix,
# the flake's packages.*); a recipe that references another recipe sees the plain derivation.
#
# packages.json is generated (scripts/gen-pkg-meta.py: nixpkgs' meta for the pnames that have a
# verified nixpkgs counterpart, the recipe comments for the rest, mainProgram from real bin/
# listings); licenses.json is nixpkgs' lib.licenses at the flake's pin, so a license here equals
# lib.licenses.<name> there.  hand.nix holds the entries written by hand, and overrides the
# generated ones field by field.
let
  generated = builtins.fromJSON (builtins.readFile ./packages.json);
  licenses = builtins.fromJSON (builtins.readFile ./licenses.json);
  hand = import ./hand.nix { inherit licenses; };

  # The generated table names a license by its lib.licenses attribute; a list is a multi-licence
  # package.  An attrset, or a string that names no lib.licenses entry (hscolour's "LGPL"), is the
  # counterpart's meta.license as nixpkgs spells it, and stays as it is.
  license = l:
    if builtins.isList l then map license l
    else if builtins.isString l then licenses.${l} or l
    else l;

  fromTable = pname:
    let e = generated.${pname} or { }; in
    e // (if e ? license then { license = license e.license; } else { });

  # metaFor: the meta attrset for a pname, or { } for a pname with no entry.
  metaFor = pname: fromTable pname // (hand.${pname} or { });

  # withMeta: a derivation with meta added, or the value unchanged if it is not a derivation or
  # has no entry.  A derivation without a pname (many of the aarch64 set's) is looked up by its
  # name less the version, as nix-env names it (gcc-14.3.0 -> gcc).
  withMeta = v:
    let
      isDrv = builtins.isAttrs v && (v.type or null) == "derivation";
      key = v.pname or (builtins.parseDrvName v.name).name;
      m = if isDrv then metaFor key else { };
    in
    if m == { } then v else v // { meta = m // (v.meta or { }); };
in
{
  inherit metaFor withMeta licenses;

  # withMetaSet: withMeta on every attribute of a package set, lazily (an attribute that throws
  # still throws only when it is forced).
  withMetaSet = builtins.mapAttrs (_: withMeta);
}
