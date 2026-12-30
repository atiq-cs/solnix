# pkg-meta-probe.nix: one TSV line per attribute of a package set, for scripts/gen-pkg-meta.py --solnix:
#   attr  pname  version  src url  cargo bins
# Run it over each packages.<system> of the flake:
#   nix eval --raw .#packages.x86_64-solaris --apply "import ./scripts/pkg-meta-probe.nix"
# An attribute that throws gives "<attr> ERR".  "-" marks a missing field.
set:
let
  # The first source URL found in a derivation's attributes: mk-src-pkg keeps it in srcTar (a
  # builtin:fetchurl FOD), cargoPkg and goPkg in src (an unpack of srcTar), fetchurl in url/urls.
  urlOf = depth: v:
    if depth > 3 || !(builtins.isAttrs v) then null
    else
      let
        d = v.drvAttrs or v;
        inner = builtins.filter (x: x != null)
          (map (k: if d ? ${k} then urlOf (depth + 1) d.${k} else null) [ "srcTar" "src" "srcs" "source" ]);
      in
      if d ? urls then builtins.head d.urls
      else if d ? url && builtins.isString d.url then d.url
      else if inner == [ ] then null
      else builtins.head inner;
  field = f: let r = builtins.tryEval f; in if r.success && r.value != null && r.value != "" then toString r.value else "-";
  # The pname, or for a derivation without one the name less its version, as pkgs/illumos/meta looks it
  # up.  mk-src-pkg keeps no version attribute: its name is "<pname>-<version>".
  pnameOf = v: v.pname or (builtins.parseDrvName v.name).name;
  versionOf = v:
    let p = pnameOf v; n = v.name or ""; l = builtins.stringLength p + 1; in
    v.version or (if builtins.substring 0 l n == p + "-" then builtins.substring l 999 n else null);
  line = n:
    let
      v = set.${n};
      r = builtins.tryEval (builtins.concatStringsSep "\t" [
        n
        (field (pnameOf v))
        (field (versionOf v))
        (field (urlOf 0 v))
        (field (v.drvAttrs.bins or null))
      ]);
    in
    if r.success then r.value else n + "\tERR";
in
builtins.concatStringsSep "\n" (map line (builtins.attrNames set)) + "\n"
