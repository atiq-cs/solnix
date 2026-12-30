#!/usr/bin/env bash
# test-kernel-build-id.sh [<kernel-nd out>] -- the kernel's `uname -v` names its build identity (pkgs/illumos/kernel-nd.nix
# kernelVersion): solnix-<gate rev, 12 hex>-<patch set, 8 hex>.  At eval time (no illumos needed; run on floki):
#  - kernelNd's string has that shape, its patch part is the sha256 of the patch files in apply order (recomputed here
#    with sha256sum), and kernelNdSof's (one more patch, 0018) differs;
#  - the patch part follows the patches only: another gate proto gives the same string, another patch list does not.
# Negative control: at main 768cd502 kernelNd has no kernelVersion, and its build prints solnix-4a5822399e3f whatever
# its patches.  Given a built kernel-nd out (on illumos), its unix must carry the string in utsname, genunix in .comment.
set -u
F=$(cd "$(dirname "$0")/.." && pwd); bad=0
ev() { nix eval --raw --impure --expr "let f = builtins.getFlake \"git+file://$F\"; p = f.packages.x86_64-solaris;
  k = args: import $F/pkgs/illumos/kernel-nd.nix ({ inherit (p.kernelNd) gate world bash perl python3; gcc10 = p.kernelNd.gcc;
    tools = p.kernelNd.PATH; nativeAdjunct = [ ]; trousersSrc = p.kernelNd.trousersSrc; } // args); in $1" 2>&1 | tail -1; }
ok() { echo "ok: $1"; }
no() { echo "FAIL: $1"; bad=1; }
nd=$(ev 'p.kernelNd.kernelVersion')
if echo "$nd" | grep -qE '^solnix-[0-9a-f]{12}-[0-9a-f]{8}$'; then ok "kernelNd: $nd"
else no "kernelNd: got $nd"; fi
# The patch part, recomputed outside Nix from the drv's own patch list (store paths, in apply order).
sum=$(for p in $(ev 'p.kernelNd.patches'); do cat "$p"; done | sha256sum | cut -c1-8)
if [ "${nd##*-}" = "$sum" ]; then ok "patch part = sha256 of the patch files ($sum)"
else no "patch part ${nd##*-}, sha256sum $sum"; fi
sof=$(ev 'p.kernelNdSof.kernelVersion')
if [ "$sof" != "$nd" ] && [ "${sof%-*}" = "${nd%-*}" ]; then ok "kernelNdSof (0018 on top): $sof"
else no "kernelNdSof: $sof"; fi
other=$(ev '(k { gate = "/nix/store/00000000000000000000000000000000-other"; }).kernelVersion')
if [ "$other" = "$nd" ] && [ "${nd#solnix-}" != "$nd" ]; then ok "another gate proto: the same string"
else no "another gate proto: $other"; fi
one=$(ev "(k { patches = [ $F/scripts/patches/0001-tscc_pit-default-pit_is_broken.patch ]; }).kernelVersion")
if [ "$one" != "$nd" ] && [ "${one%-*}" = "${nd%-*}" ]; then ok "another patch list: $one"; else no "another patch list gave $one"; fi
if [ -n "${1:-}" ]; then
  # utsname (what uname(2) returns) is defined in unix; every module's .comment names the string too.
  U=$1/platform/i86pc/kernel/amd64/unix; G=$1/kernel/amd64/genunix
  if strings -a "$U" | grep -qx "$nd"; then ok "$U utsname carries $nd"; else no "$U has no utsname $nd"; fi
  if mcs -p "$G" | grep -q "@(#)illumos $nd "; then ok "$G .comment names $nd"; else no "$G .comment lacks $nd"; fi
fi
if [ $bad = 0 ]; then echo PASS; else echo FAIL; exit 1; fi
