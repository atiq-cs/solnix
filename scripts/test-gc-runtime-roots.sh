#!/bin/sh
# test-gc-runtime-roots.sh: does nix's garbage collector see what running processes use?  Regression
# check for pkgs/illumos/nix-illumos-patches/224/0007 (executable, open file), 0016 (a store path named
# only in a process's environment: a `nix shell` or `nix develop` session) and 0017 (no lsof error).
# Runs ON illumos as root against the nix in $NIX_BIN (default: the one on PATH).  It adds a few small
# store paths and deletes them again with `nix-store --delete`; it never runs a whole collection.
#
#   sh scripts/test-gc-runtime-roots.sh        # exits 0 on pass, 1 on any FAIL
# A nix without 0016 FAILs the two env cases; one without 0017 FAILs the stderr case.
# shellcheck disable=SC2015,SC2217 # `a && ok || no` reports either way; sleep's stdin holds a file open
set -u
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
[ -z "${NIX_BIN:-}" ] || PATH=$NIX_BIN:$PATH
command -v nix-store > /dev/null || { echo "FAIL: no nix-store (set NIX_BIN)"; exit 1; }
T=$(mktemp -d /var/tmp/test-gcroots.XXXXXX) || exit 1
PIDS=; bad=0
trap 'for p in $PIDS; do kill "$p" 2> /dev/null; done; rm -r "$T"' EXIT
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }
echo "nix-store: $(command -v nix-store) $(nix-store --version)"

# mk <kind>: an unrooted store path holding a copy of sleep and a data file.
mk() {
	mkdir -p "$T/$1/bin" && cp /usr/bin/sleep "$T/$1/bin/sleep" && echo "$1 $$" > "$T/$1/data" && nix-store --add "$T/$1"
}
# model <pid>: _ILP32 or _LP64.
model() { pflags "$1" | sed -n 's/.*data model = \([_A-Z0-9]*\).*/\1/p'; }
# held <path>: the collector refuses to delete it, and it is still there.
held() { ! nix-store --delete "$1" > /dev/null 2>&1 && [ -e "$1/data" ]; }
# gone <path>: the collector deletes it.
gone() { nix-store --delete "$1" > /dev/null 2>&1 && [ ! -e "$1" ]; }

P_exe=$(mk exe); P_fd=$(mk fd); P_env=$(mk env); P_env64=$(mk env64); P_arg=$(mk arg); P_none=$(mk none)
"$P_exe/bin/sleep" 600 & PIDS="$PIDS $!"
/usr/bin/sleep 601 < "$P_fd/data" & PIDS="$PIDS $!"
env GCROOTS_TOOL="$P_env/bin/sleep" /usr/bin/sleep 602 & pid_env=$!; PIDS="$PIDS $!"
# illumos sleep is a 32-bit program; perl, where the system has it, is the 64-bit one.
perl=$(command -v perl) && {
	env GCROOTS_TOOL="$P_env64/bin/sleep" "$perl" -e 'sleep 603' "$P_arg/data" & pid_env64=$!; PIDS="$PIDS $!"
}
sleep 2

roots=$(nix-store --gc --print-roots 2> "$T/err"); rc=$?
[ $rc -eq 0 ] && ok "finding roots exits 0" || no "finding roots exits $rc"
[ -s "$T/err" ] && no "finding roots wrote to stderr: $(head -1 "$T/err")" || ok "finding roots is silent (no lsof error)"
echo "$roots" | grep "^/proc/$pid_env/as -> $P_env\$" > /dev/null \
	&& ok "the environment of a 32-bit process ($(model $pid_env)) is a root" \
	|| no "the environment of a 32-bit process is not a root"
held "$P_exe" && ok "a path a process runs from is kept" || no "a path a process runs from was deleted"
held "$P_fd" && ok "a path a process has open is kept" || no "a path a process has open was deleted"
held "$P_env" && ok "a path named only in a process's environment is kept" \
	|| no "a path named only in a process's environment was deleted"
if [ -n "$perl" ]; then
	held "$P_env64" && ok "the same for a 64-bit process ($(model "$pid_env64"))" \
		|| no "a path named only in a 64-bit process's environment was deleted"
	gone "$P_arg" && ok "NEG a path named only in a process's arguments is deleted" \
		|| no "a path named only in arguments was kept: nix-store --delete <path> could never delete"
else
	echo "SKIP no perl: the 64-bit and the argument cases did not run"; nix-store --delete "$P_env64" "$P_arg" > /dev/null 2>&1
fi
gone "$P_none" && ok "NEG a path nothing uses is deleted" || no "a path nothing uses was kept: the cases above prove nothing"

# With the processes gone every path is garbage again: this is also the cleanup.
for p in $PIDS; do kill "$p" 2> /dev/null; done; PIDS=; sleep 1
for p in "$P_exe" "$P_fd" "$P_env" "$P_env64"; do gone "$p" || no "$p is still held after its process was killed"; done
[ $bad -eq 0 ] && echo "PASS test-gc-runtime-roots" || echo "FAILED test-gc-runtime-roots"
exit $bad
