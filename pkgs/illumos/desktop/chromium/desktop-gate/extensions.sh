#!/bin/bash
# extensions.sh <chrome> <fonts dir> [<crx>...]: the desktop gate's extension check, as an ordinary user.
#
# A browser that runs no extensions never calls the extension APIs, so the page checks in run.sh can't see an API
# that aborts the browser.  This one starts the browser on a nested COSMIC session (session.sh) with the sandbox on,
# loads the probe extension (ext-check.py probe) with --load-extension, and installs each CRX given the way
# home-manager installs a user's extensions: a <profile>/External Extensions/<id>.json naming the file.  The probe's
# service worker calls chrome.runtime.getPlatformInfo() at startup and logs the answer; the CRXs' service workers
# run their own startup, which for several of them calls the same API.
#
# PASS needs all three: the browser process is still alive after HOLD seconds (default 60) and logged no FATAL; the
# probe reported an OS ("ext-probe platform os=<os>" in the browser's log); and every CRX with a service worker shows
# up as a running worker in DevTools' target list (/json/list on the remote debugging port), polled every 5 s through
# the hold: Chromium stops an idle extension worker after 30 s, so a worker that started and went idle counts.
# PROBE=0 leaves the probe out, to see what the CRXs alone do.
set -euo pipefail
CHROME=${1:?usage: extensions.sh <chrome> <fonts dir> [<crx>...]}
FONTS=${2:?usage: extensions.sh <chrome> <fonts dir> [<crx>...]}
shift 2
here=$(cd "$(dirname "$0")" && pwd)
HOLD=${HOLD:-60}
PORT=${PORT:-9333}
work=${TMPDIR:-/var/tmp}/extensions-gate.$$
mkdir -p "$work"
if [ "$(id -u)" = 0 ]; then
  echo "extensions.sh: run the gate as an ordinary user, not root" >&2
  exit 2
fi
printf '%s\n' '<?xml version="1.0"?>' '<fontconfig>' "  <dir>$FONTS</dir>" "  <cachedir>$work/fc</cachedir>" \
  '</fontconfig>' > "$work/fonts.conf"
fail=0
check() {  # check <name> <condition result 0/1>
  if [ "$2" = 0 ]; then echo "PASS $1"; else echo "FAIL $1"; fail=1; fi
}

# The probe, and the CRXs as External Extensions of a fresh profile.
load=()
if [ "${PROBE:-1}" = 1 ]; then
  python3 "$here/ext-check.py" probe "$work/probe"
  load=(--load-extension="$work/probe")
fi
: > "$work/crx.txt"
if [ $# -gt 0 ]; then
  python3 "$here/ext-check.py" external "$work/profile" "$@" > "$work/crx.txt"
fi
echo "CRXs installed: $(wc -l < "$work/crx.txt")"
cat "$work/crx.txt"

# The session and the browser.  Its pids are killed on every exit path.
bash "$here/session.sh" "$work/s"
trap 'kill $(cat "$work/s/pids") 2>/dev/null || true' EXIT
WAYLAND_DISPLAY=$(cat "$work/s/socket")
export XDG_RUNTIME_DIR=$work/s/xdg WAYLAND_DISPLAY FONTCONFIG_FILE=$work/fonts.conf
export HOME=$work/s/home
"$CHROME" --ozone-platform=wayland --no-first-run --enable-logging=stderr --v=0 \
  --user-data-dir="$work/profile" --disable-gpu-compositing --remote-debugging-port="$PORT" \
  "${load[@]}" about:blank > "$work/chrome.log" 2>&1 &
browser=$!
: > "$work/workers.txt"
for _ in $(seq $((HOLD / 5))); do
  sleep 5
  python3 "$here/ext-check.py" workers "$PORT" >> "$work/workers.txt" 2>/dev/null || true
done

# 1. Still up, and no fatal log line.
r=0; kill -0 "$browser" 2>/dev/null || r=1
if grep -aq 'FATAL' "$work/chrome.log"; then r=1; grep -a 'FATAL' "$work/chrome.log" | head -3; fi
check "browser up after ${HOLD}s" $r

# 2. The probe's answer.
if [ ${#load[@]} -gt 0 ]; then
  r=0; grep -ao 'ext-probe platform os=[a-z]* arch=[a-z0-9-]*' "$work/chrome.log" | head -1 || r=1
  check "probe getPlatformInfo" $r
fi

# 3. Each CRX's worker ran.
r=0
if [ -s "$work/crx.txt" ]; then
  while read -r id _ kind _; do
    [ "$kind" = sw ] || continue
    if grep -q " $id\$" "$work/workers.txt"; then echo "worker $id: ran"; else echo "worker $id: MISSING"; r=1; fi
  done < "$work/crx.txt"
  check "CRX service workers" $r
fi
kill "$browser" 2>/dev/null || true
wait "$browser" 2>/dev/null || true
echo "work dir: $work"
exit $fail
