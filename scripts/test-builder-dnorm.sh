#!/usr/bin/env bash
# test-builder-dnorm.sh [solnix-builder.sh]: the builder's dnorm filter makes nix 2.34's `nix derivation show` JSON read
# the same as nix 2.24's.  One fixed-output drv and one drv that takes it, in both shapes (as the two versions print them),
# through each jq query the builder runs on that JSON: the answers must be the same for both shapes, and the 2.24 JSON
# must pass through unchanged.  NEG: the 2.34 JSON without dnorm answers differently.  Needs jq.  Last line: RESULT: PASS|FAIL.
set -euo pipefail
B=${1:-$(dirname "$0")/../modules/config/community/solnix-builder.sh}
DNORM=$(awk "/^DNORM='/ { on = 1; sub(/^DNORM='/, \"\") } on { if (sub(/'\$/, \"\")) { print; exit } print }" "$B")
[ -n "$DNORM" ] || { echo "no DNORM in $B"; echo "RESULT: FAIL"; exit 1; }
S=/nix/store F=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa-src.tar.gz.drv P=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb-pkg-1.0.drv
O=cccccccccccccccccccccccccccccccc-pkg-1.0 D=dddddddddddddddddddddddddddddddd-pkg-1.0-debug T=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee-src.tar.gz
old='{"'$S/$F'":{"builder":"builtin:fetchurl","env":{},"inputDrvs":{},"outputs":{"out":{"hash":"00","hashAlgo":"sha256","method":"flat","path":"'$S/$T'"}}},
 "'$S/$P'":{"builder":"/usr/bin/bash","env":{"buildKey":"k"},"inputDrvs":{"'$S/$F'":{"dynamicOutputs":{},"outputs":["out"]}},
 "outputs":{"debug":{"path":"'$S/$D'"},"out":{"path":"'$S/$O'"}}}}'
new='{"version":4,"derivations":{"'$F'":{"builder":"builtin:fetchurl","env":{},"inputs":{"drvs":{},"srcs":[]},"outputs":{"out":{"hash":"sha256-AA==","method":"flat"}}},
 "'$P'":{"builder":"/usr/bin/bash","env":{"buildKey":"k"},"inputs":{"drvs":{"'$F'":{"dynamicOutputs":{},"outputs":["out"]}},"srcs":[]},
 "outputs":{"debug":{"path":"'$D'"},"out":{"path":"'$O'"}}}}}'
# the builder's queries on that JSON, in its order: inputs, fixed-or-unpack, outs with a path, buildKey, the output named by a path
ans() { local j=$1 f; for f in 1 2 3 4 5; do printf '%s\n' "$j" | q_one $f; done; }
q_one() { case $1 in
	1) jq -r '.[].inputDrvs | to_entries[] | .key + "^" + ((if (.value|type) == "array" then .value else .value.outputs end) | join(","))' ;;
	2) jq -c '[.[] | ([.outputs[] | has("hash") or has("hashAlgo")] | all) or (.builder == "builtin:unpack-channel" and (.inputDrvs | length) <= 1)]' ;;
	3) jq -r '.[] | .outputs | to_entries[] | select(.value.path) | .value.path + " " + .key' | grep -v -- "$T" ;;
	4) jq -r '.[].env.buildKey // empty' ;;
	5) jq -r --arg p "$S/$O" '.[].outputs | to_entries[] | select(.value.path == $p) | .key' ;;
	esac 2>&1 || true; }
rc=0
check() { if [ "$1" = "$2" ]; then echo "PASS $3"; else echo "FAIL $3"; rc=1; fi; }
a=$(ans "$old"); b=$(ans "$(printf '%s' "$new" | jq -c "$DNORM")"); n=$(ans "$new")
check "$a" "$b" "2.34 shape reads as 2.24 through dnorm"
check "$(printf '%s' "$old" | jq -S -c .)" "$(printf '%s' "$old" | jq -c "$DNORM" | jq -S -c .)" "2.24 shape unchanged"
if [ "$a" != "$n" ]; then echo "PASS NEG: 2.34 shape without dnorm reads differently"; else echo "FAIL NEG: no difference"; rc=1; fi
if [ $rc = 0 ]; then echo "RESULT: PASS"; else echo "RESULT: FAIL"; fi
exit $rc
