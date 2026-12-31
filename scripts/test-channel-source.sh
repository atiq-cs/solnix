#!/usr/bin/env bash
# test-channel-source.sh [<tree>] -- evaluation only. An installed system resolves nixpkgs#<pkg>, <nixpkgs> and `nix-shell -p`
# from a filtered copy of this tree (modules/config/nix-channel.nix). Every package must be the same derivation from the copy as
# from the tree, on both architectures: a source directory missing from the copy fails only the packages that read it.
set -euo pipefail
tree=$(cd "${1:-$(dirname "$0")/..}" && pwd)
bad=0; fail() { echo "FAIL: $*"; bad=1; }
copy=$(nix eval --raw "path:$tree#solnixConfigurations.base.config.system.build.solnixChannel")
echo "copy: $copy, $(du -sm "$copy" | cut -f1) MB"
drvs() { nix eval --json "path:$1#packages.$2" --apply 'builtins.mapAttrs (_: p: p.drvPath)'; }
for s in x86_64-solaris aarch64-solaris; do
  want=$(drvs "$tree" "$s"); n=$(jq length <<< "$want")
  if have=$(drvs "$copy" "$s" 2> /dev/null) && [ "$have" = "$want" ] && [ "$n" -gt 100 ]; then echo "ok: $s: $n packages, the same derivations"
  else fail "$s: the copy does not give the tree's $n packages"; fi
  # <nixpkgs>, what nix-shell -p uses
  got=$(nix-instantiate --eval --expr "(import $copy { system = \"$s\"; }).jq.drvPath" | tr -d '"')
  if [ "$got" = "$(jq -r .jq <<< "$want")" ]; then echo "ok: $s: import <nixpkgs> gives this architecture's jq"
  else fail "$s: import <nixpkgs> gives $got"; fi
done
exit $bad
