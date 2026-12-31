#!/bin/sh
# test-nix-escape.sh: can a build, an archive or an expression make nix write where it should not?
# Regression check for pkgs/illumos/nix-illumos-patches/224/0018 (CVE-2026-39860, a fixed-output build),
# 0019 (CVE-2026-110449, genList) and 0020 (GHSA-gr92-w2r5-qw5p, a tar with absolute member names).
# Runs the nix in $NIX_BIN (default: the one on PATH) on a private store under /var/tmp, and removes it.
#
#   sh scripts/test-nix-escape.sh        # exits 0 on pass, 1 on any FAIL
# A nix without one of the patches FAILs that patch's case.
# shellcheck disable=SC2015 # `a && ok || no` reports either way
set -u
[ -z "${NIX_BIN:-}" ] || PATH=$NIX_BIN:$PATH
command -v nix-build > /dev/null || { echo "FAIL: no nix-build (set NIX_BIN)"; exit 1; }
T=$(mktemp -d /var/tmp/test-escape.XXXXXX) || exit 1
trap 'chmod -R u+w "$T/store"; rm -r "$T"' EXIT
bad=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }
export HOME="$T" NIX_REMOTE=local NIX_STORE_DIR="$T/store" NIX_STATE_DIR="$T/var" NIX_LOG_DIR="$T/log" NIX_CONF_DIR="$T"
printf 'build-users-group =\nsubstituters =\nsandbox = false\n' > "$T/nix.conf"
echo "nix-build: $(command -v nix-build) $(nix-build --version)"

# fod <name> <script>: build a fixed output whose content must be "payload"; print its store path.
fod() {
	nix-build --no-out-link -E "derivation { name = \"$1\"; system = builtins.currentSystem; builder = \"/bin/sh\";
	  args = [ \"-c\" ''PATH=/usr/bin:/bin; $2'' ]; outputHashAlgo = \"sha256\"; outputHashMode = \"flat\";
	  outputHash = builtins.hashString \"sha256\" \"payload\\n\"; }" 2> "$T/err"
}
# The build creates $out.tmp first, as a symlink to a file outside the store.
echo untouched > "$T/target"
P=$(fod attack "echo payload > \$out; ln -s $T/target \$out.tmp")
[ "$(cat "$T/target")" = untouched ] && ok "a file outside the store is unchanged" \
	|| no "a build overwrote a file outside the store: $(cat "$T/target")"
[ -f "$P" ] && [ ! -h "$P" ] && [ "$(cat "$P")" = payload ] && ok "its output is registered as a plain file" \
	|| no "its output is not a plain file: $(tail -1 "$T/err")"
P=$(fod plain "echo payload > \$out") && [ "$(cat "$P")" = payload ] && ok "an ordinary fixed output builds" \
	|| no "an ordinary fixed output failed: $(tail -1 "$T/err")"
fod wrong "echo other > \$out" > /dev/null; grep "hash mismatch" "$T/err" > /dev/null && ok "NEG a wrong hash is refused" \
	|| no "a wrong hash was not refused"

# An archive member named by an absolute path, beside two ordinary ones (nix drops a lone top directory).
mkdir "$T/pkg" && echo inside > "$T/pkg/file" && echo inside > "$T/top" && echo outside > "$T/member"
(cd "$T" && tar cPf "$T/abs.tar" pkg top "$T/member") && rm "$T/member"
tar tPf "$T/abs.tar" | grep "^$T/member" > /dev/null || no "the test archive has no absolute member: the next case proves nothing"
nix-prefetch-url --unpack --name abs "file://$T/abs.tar" > "$T/err" 2>&1; rc=$?
[ ! -e "$T/member" ] && ok "an absolute archive member stays inside" || no "an archive wrote outside its unpack directory"
[ $rc -eq 0 ] && ls "$T"/store/*-abs/pkg/file > /dev/null 2>&1 && ok "NEG the archive unpacks" \
	|| no "the archive did not unpack: $(tail -1 "$T/err")"

# 2^61 pointers are 2^64 bytes, which is 0.
out=$(nix-instantiate --eval -E 'builtins.length (builtins.genList (x: x) 2305843009213693952)' 2>&1)
echo "$out" | grep "out of memory" > /dev/null && ok "genList refuses a length that overflows" || no "genList 2^61 gave: $out"
[ "$(nix-instantiate --eval -E 'builtins.length (builtins.genList (x: x) 100000)')" = 100000 ] \
	&& ok "NEG genList makes an ordinary list" || no "genList 100000 failed"
[ $bad -eq 0 ] && echo "PASS test-nix-escape" || echo "FAILED test-nix-escape"
exit $bad
