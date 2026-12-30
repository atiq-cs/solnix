#!/usr/bin/env bash
# test-default-packages-eval.sh [<flake dir>] -- environment.defaultPackages at EVAL time (run on floki or werk):
#  - base, cloud-ec2 and the full installer (the media store's system) carry perl in their system path, as NixOS's
#    defaultPackages puts perl on every system;
#  - the live installer ramdisk (installer-live) empties defaultPackages, as NixOS's profiles/minimal.nix does, so its
#    system path has no perl and the ramdisk fits make-installer-image.sh's cap (the 26caf006 regression: +58 MB);
#  - xz stays in every system path, the live ramdisk's too.
# NEG: drop the mkForce [ ] line from configurations/installer-live.nix and the installer-live check FAILs.  Exit 1 on FAIL.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; bad=0
# has <config> <pname>: true when <pname> is one of the system path's input packages (system.path's `paths`).
has() { nix eval --json "git+file://$F#solnixConfigurations.$1.config.system.path.paths" \
  --apply "ps: builtins.any (p: (p.pname or (builtins.parseDrvName p.name).name) == \"$2\") ps" 2>&1 | tail -1; }
chk() { if [ "$2" = "$3" ]; then echo "ok: $1"; else echo "FAIL: $1: got $2"; bad=1; fi; }
for c in base cloud-ec2 installer; do chk "$c: perl on the system path" "$(has $c perl)" true; done
chk "installer-live: no perl on the live ramdisk's system path" "$(has installer-live perl)" false
for c in base installer-live; do chk "$c: xz on the system path" "$(has $c xz)" true; done
[ $bad = 0 ] && echo "RESULT PASS" || echo "RESULT FAIL"
exit $bad
