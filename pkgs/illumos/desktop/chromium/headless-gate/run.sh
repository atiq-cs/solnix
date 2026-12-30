#!/bin/bash
# run.sh <out dir> <fonts dir> [--no-sandbox]: the stage S3 gate for headless_shell on illumos.
#
# Renders page.html (two scripts, a canvas and a styled box) to a PNG with
# --screenshot, dumps the DOM after the scripts ran with --dump-dom, and while
# a third run holds a page open, reads each child's privilege sets with
# ppriv(1).  With the sandbox on (the default), every renderer, GPU and network
# process must have dropped to its policy table's set (sandbox_solaris.cc) and
# sit in a session of its own.  With --no-sandbox (the negative control) the
# children keep the basic set, which this script also checks, so the two runs
# together show that the drop comes from the sandbox.
#
# Run as an ordinary user: root holds privileges outside the basic set, so its
# children would differ from the table for reasons that have nothing to do
# with the sandbox.
set -euo pipefail
OUT=${1:?usage: run.sh <out dir> <fonts dir> [--no-sandbox]}
FONTS=${2:?usage: run.sh <out dir> <fonts dir> [--no-sandbox]}
MODE=${3:-sandbox}
here=$(cd "$(dirname "$0")" && pwd)
work=${TMPDIR:-/var/tmp}/headless-gate.$$
mkdir -p "$work"
if [ "$(id -u)" = 0 ]; then
  echo "run.sh: run the gate as an ordinary user, not root" >&2
  exit 2
fi
cp "$here/page.html" "$here/lib.js" "$work/"
# Blink needs at least one font (font_fallback_list.cc's last-resort fallback); a
# fontconfig file naming only the given directory keeps the result independent
# of what the host has installed.
cat > "$work/fonts.conf" <<EOF
<?xml version="1.0"?>
<!DOCTYPE fontconfig SYSTEM "fonts.dtd">
<fontconfig>
  <dir>$FONTS</dir>
  <cachedir>$work/fc-cache</cachedir>
</fontconfig>
EOF
export FONTCONFIG_FILE="$work/fonts.conf"
flags=(--headless --disable-gpu-compositing --user-data-dir="$work/profile")
if [ "$MODE" = --no-sandbox ]; then
  flags+=(--no-sandbox)
fi
fail=0
check() {  # check <name> <condition result 0/1>
  if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

# 1. Screenshot.  The box is rgb(0,128,255) at (0..199, 0..99) and the canvas
# stripes below it alternate red and green every 20 px; png-probe.py reads the
# pixels back.
"$OUT/headless_shell" "${flags[@]}" --screenshot="$work/shot.png" --window-size=400,300 \
  "file://$work/page.html" > "$work/shot.log" 2>&1 || true
python3 "$here/png-probe.py" "$work/shot.png" > "$work/probe.txt" 2>&1
check screenshot $?
cat "$work/probe.txt"

# 2. The DOM after both scripts ran: the results lib.js's functions give in node.
"$OUT/headless_shell" "${flags[@]}" --dump-dom "file://$work/page.html" > "$work/dom.html" 2> "$work/dom.log" || true
grep -q 'primes=1229 sum=5736396 fib30=832040 sha=8eafe5ac' "$work/dom.html"
check dump-dom $?

# 3. Privileges of the live children.  A remote-debugging session keeps the
# browser and its renderer up; each child's command line names its type.
"$OUT/headless_shell" "${flags[@]}" --remote-debugging-port=0 "file://$work/page.html" \
  > "$work/live.log" 2>&1 &
browser=$!
sleep 8
"$here/ppriv-check.sh" "$browser" "$MODE"
check "child privileges ($MODE)" $?
kill "$browser"
wait "$browser" 2>/dev/null || true
echo "work dir: $work"
exit $fail
