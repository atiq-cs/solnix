#!/usr/bin/env bash
# test-pkg-meta.sh: package metadata at evaluation time (no illumos needed; runs on any flake-capable Nix):
#  - meta reaches the packages users see: packages.<system>, legacyPackages and the channel default.nix
#    (nix search reads description, nix run mainProgram, nix-env -qa --description the same);
#  - every pkgs/illumos/meta entry forces (each licence name is a lib.licenses attribute);
#  - a package's own meta wins over the table, and a pname with no entry gets no meta;
#  - meta is not part of any derivation: the drvPath of each package equals its drvPath with meta removed.
# Usage: test-pkg-meta.sh [repo]
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
ev() { nix eval --raw --impure --expr "let f = builtins.getFlake \"path:$F\"; in $1" 2>&1 | tail -1; }
want() { # want <name> <expected> <expr>
  out=$(ev "$3")
  if [ "$out" = "$2" ]; then echo "ok: $1"; else echo "FAIL: $1: got: $out (want $2)"; bad=1; fi; }
x='f.packages.x86_64-solaris'
want "nix run bottom runs btm" btm "$x.bottom.meta.mainProgram"
want "nix run ripgrep runs rg" rg "$x.ripgrep.meta.mainProgram"
want "nix run du-dust runs dust" dust "$x.du-dust.meta.mainProgram"
want "licence is lib.licenses.mit" MIT "$x.bottom.meta.license.spdxId"
want "a dual licence is a list" "Unlicense MIT" "toString (map (l: l.spdxId) $x.ripgrep.meta.license)"
want "description from nixpkgs" "Command to produce a depth indented directory listing" "$x.tree.meta.description"
want "description by hand" "The illumos C library" "$x.libc.meta.description"
want "a package's own meta wins" "libdb, the community Berkeley DB fork (LTS): embedded key/value database, C and C++ APIs" \
  "$x.libdb.meta.description"
want "aarch64: by name when there is no pname" "GNU Compiler Collection" \
  "f.packages.aarch64-solaris.gcc.meta.description"
want "sparcv9 set" "Small, user-friendly console text editor" "f.packages.sparcv9-solaris.nano.meta.description"
want "legacyPackages" "rg" "f.legacyPackages.x86_64-solaris.ripgrep.meta.mainProgram"
want "channel default.nix" "rg" "(import $F/default.nix { }).ripgrep.meta.mainProgram"
want "no entry, no meta" "{}" \
  "let m = import $F/pkgs/illumos/meta; in builtins.toJSON (m.withMeta (derivation { name = \"zz-0\"; system = \"x\"; builder = \"x\"; })).meta or { }"
want "every entry forces" ok \
  "let m = import $F/pkgs/illumos/meta; t = builtins.fromJSON (builtins.readFile $F/pkgs/illumos/meta/packages.json);
       h = import $F/pkgs/illumos/meta/hand.nix { inherit (m) licenses; };
   in builtins.deepSeq (map m.metaFor (builtins.attrNames t ++ builtins.attrNames h)) \"ok\""
# meta must stay out of the derivations: drvPath with and without the table agree for every package.
for s in x86_64-solaris aarch64-solaris sparcv9-solaris; do
  want "$s: no drv carries meta" 0 "let p = f.packages.$s; n = builtins.attrNames p;
    moved = builtins.filter (a: (p.\${a}.meta or { }) != { } && p.\${a}.drvPath != (builtins.removeAttrs p.\${a} [ \"meta\" ]).drvPath
      || builtins.elem \"meta\" (builtins.attrNames (p.\${a}.drvAttrs or { }))) n;
    in toString (builtins.length moved)"
done
[ $bad = 0 ] && echo "ALL OK" || echo "FAILURES"
exit $bad
