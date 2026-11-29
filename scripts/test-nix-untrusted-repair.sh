#!/bin/sh
# test-nix-untrusted-repair.sh: check that nix-daemon refuses repair requests from untrusted clients.
#
# Run as root on a test host whose nix-daemon is the nix under test.  USER must be a local account that is
# allowed to use the daemon (allowed-users) but is not in trusted-users.
#
#   sh scripts/test-nix-untrusted-repair.sh <user> <expect>
#
# <expect> is "refused" for a nix carrying patches 0010-0011 (nix-illumos-patches/224) and "allowed" for one
# without them; the second form is the negative control.  The test adds a small text file of its own with
# builtins.toFile, then asks for the same file again with --repair, once as the untrusted user (which reaches
# the daemon's AddToStore with the repair flag set) and once as root.  It checks the file's NAR hash is the same
# afterwards in every case.
set -eu

U=${1:?usage: test-nix-untrusted-repair.sh <user> <refused|allowed>}
EXPECT=${2:?usage: test-nix-untrusted-repair.sh <user> <refused|allowed>}
case $EXPECT in refused|allowed) ;; *) echo "expect must be refused or allowed" >&2; exit 2 ;; esac

# A per-run name and content, so the path is new on every run and belongs to this test only.
TAG=solnix-repair-test-$$-$(date +%s)
EXPR="builtins.toFile \"$TAG\" \"$TAG\""

as_user() {
  su "$U" -c "NIX_REMOTE=daemon nix-instantiate --eval --read-write-mode $1 -E '$EXPR'" 2>&1
}

# Step 1: the untrusted user adds the file without repair; that must work.
P=$(as_user "" | tr -d '"')
case $P in /nix/store/*-"$TAG") ;; *) echo "FAIL: plain add as $U printed: $P"; exit 1 ;; esac
H0=$(nix-store --query --hash "$P")

# Step 2: the same request with --repair, as the untrusted user.
OUT=$(as_user "--repair") && RC=0 || RC=$?
case $EXPECT in
  refused)
    if [ "$RC" -eq 0 ] || ! printf '%s\n' "$OUT" | grep -q "not privileged to repair"; then
      echo "FAIL: repair as $U was not refused (rc=$RC): $OUT"; exit 1
    fi ;;
  allowed)
    if [ "$RC" -ne 0 ]; then echo "FAIL: repair as $U failed on the control nix (rc=$RC): $OUT"; exit 1; fi ;;
esac
[ "$(nix-store --query --hash "$P")" = "$H0" ] || { echo "FAIL: $P changed after repair as $U"; exit 1; }

# Step 3: root may still repair, and the path stays valid and unchanged.
nix-instantiate --eval --read-write-mode --repair -E "$EXPR" >/dev/null
nix-store --verify-path "$P"
[ "$(nix-store --query --hash "$P")" = "$H0" ] || { echo "FAIL: $P changed after repair as root"; exit 1; }

echo "PASS: repair as $U $EXPECT, as root allowed; $P unchanged"
