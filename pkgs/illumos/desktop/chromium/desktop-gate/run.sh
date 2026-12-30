#!/bin/bash
# run.sh <chrome> <fonts dir> [--no-sandbox]: the stage S6 gate for the Wayland chrome on illumos.
#
# Starts a nested COSMIC session (session.sh: cosmic-comp on a headless weston), opens the headless gate's
# page.html in a kiosk window on it, and then checks three things.  A grim screenshot of the compositor's
# output must show the page's styled box and the canvas stripes its scripts drew (png-probe.py, the same five
# pixels as the headless gate).  The page's console line must carry the results node computes for its
# scripts.  And every live child must hold its policy table's privilege sets, in a session of its own
# (ppriv-check.sh).  With --no-sandbox (the negative control) the children keep the basic set.
#
# Run as an ordinary user: root holds privileges outside the basic set.  Under set -e each check captures its
# status, so a failed check still lets the later ones run.
set -euo pipefail
CHROME=${1:?usage: run.sh <chrome> <fonts dir> [--no-sandbox]}
FONTS=${2:?usage: run.sh <chrome> <fonts dir> [--no-sandbox]}
MODE=${3:-sandbox}
here=$(cd "$(dirname "$0")" && pwd)
hg=$here/../headless-gate
GRIM=${GRIM:-/nix/store/cyjhxgpymzmdl0v3j70xi8bgvhg5s0cz-grim-1.5.0/bin/grim}
work=${TMPDIR:-/var/tmp}/desktop-gate.$$
mkdir -p "$work"
if [ "$(id -u)" = 0 ]; then
  echo "run.sh: run the gate as an ordinary user, not root" >&2
  exit 2
fi
cp "$hg/page.html" "$hg/lib.js" "$work/"
cat > "$work/fonts.conf" <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$FONTS</dir>
  <cachedir>$work/fc-cache</cachedir>
</fontconfig>
EOF
fail=0
check() {  # check <name> <condition result 0/1>
  if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

# The session.  Its pids are killed on every exit path.
bash "$here/session.sh" "$work/s"
trap 'kill $(cat "$work/s/pids") 2>/dev/null || true' EXIT
WAYLAND_DISPLAY=$(cat "$work/s/socket")
export XDG_RUNTIME_DIR=$work/s/xdg WAYLAND_DISPLAY FONTCONFIG_FILE=$work/fonts.conf
export HOME=$work/s/home

# The browser, in a full-screen kiosk window so the page sits at the output's origin.
flags=(--ozone-platform=wayland --kiosk --no-first-run --enable-logging=stderr --v=0
       --user-data-dir="$work/profile" --disable-gpu-compositing)
if [ "$MODE" = --no-sandbox ]; then
  flags+=(--no-sandbox)
fi
"$CHROME" "${flags[@]}" "file://$work/page.html" > "$work/chrome.log" 2>&1 &
browser=$!
sleep "${SETTLE:-15}"

# 1. Screenshot of the compositor's output.
"$GRIM" "$work/shot.png" || true
r=0; python3 "$hg/png-probe.py" "$work/shot.png" > "$work/probe.txt" 2>&1 || r=$?
check screenshot $r
cat "$work/probe.txt"

# 2. The scripts' results, from the page's console line.
r=0; grep -q 'gate-result primes=1229 sum=5736396 fib30=832040 sha=8eafe5ac' "$work/chrome.log" || r=$?
check js $r

# 3. Privileges of the live children.
r=0; "$hg/ppriv-check.sh" "$browser" "$MODE" || r=$?
check "child privileges ($MODE)" $r
kill "$browser" 2>/dev/null || true
wait "$browser" 2>/dev/null || true
echo "work dir: $work"
exit $fail
