#!/bin/bash
# neg-grants.sh <chrome> <fonts dir> (as an ordinary user): the negative control for each privilege the policy table
# grants.  For every grant (gpu file_read; network file_read, file_write, net_access), it starts the browser on a nested
# COSMIC session with the sandbox on, removes that one privilege from the live child's effective and permitted sets
# with ppriv(1) (a process may always shrink another of the same user's sets), then makes the child use it: a new
# page load for the network service (http:// over loopback, and the cookie/profile writes it does) and a WebGL page
# for the GPU process.  A grant is load-bearing when the browser's log shows that child failing after the removal.
# Each case prints "grant <type> <priv>: <outcome>"; the log lines it matched are in the work dir.
set -eu
CHROME=${1:?usage: neg-grants.sh <chrome> <fonts dir>}
FONTS=${2:?usage: neg-grants.sh <chrome> <fonts dir>}
here=$(cd "$(dirname "$0")" && pwd)
hg=$here/../headless-gate
base=${TMPDIR:-/var/tmp}/neg-grants.$$
mkdir -p "$base"

# Prints the pid of the browser's child whose command line names `pattern`.
child_of() {
  local p
  for p in $(pgrep -P "$1"); do
    if pargs -l "$p" 2>/dev/null | grep -q -- "$2"; then echo "$p"; return; fi
  done
}

run_case() {  # run_case <type> <priv> <child pattern>
  local type=$1 priv=$2 pat=$3 w=$base/$1-$2 browser pid
  mkdir -p "$w"
  cp "$hg/page.html" "$hg/lib.js" "$w/"
  printf '%s\n' '<?xml version="1.0"?>' '<fontconfig>' "  <dir>$FONTS</dir>" "  <cachedir>$w/fc</cachedir>" \
    '</fontconfig>' > "$w/fonts.conf"
  bash "$here/session.sh" "$w/s" > /dev/null
  # A tiny loopback HTTP server the network service must reach for the second load.
  (cd "$w" && exec python3 -u -m http.server 0 --bind 127.0.0.1 > "$w/http.log" 2>&1) &
  local httpd=$!
  sleep 2
  local port; port=$(grep -o 'port [0-9]*' "$w/http.log" | head -1 | cut -d' ' -f2)
  (
    export XDG_RUNTIME_DIR=$w/s/xdg WAYLAND_DISPLAY; WAYLAND_DISPLAY=$(cat "$w/s/socket")
    export FONTCONFIG_FILE=$w/fonts.conf HOME=$w/s/home
    exec "$CHROME" --ozone-platform=wayland --no-first-run --enable-logging=stderr --user-data-dir="$w/profile" \
      --remote-debugging-port=0 "file://$w/page.html" > "$w/chrome.log" 2>&1
  ) &
  browser=$!
  sleep "${SETTLE:-20}"
  pid=$(child_of "$browser" "$pat")
  if [ -z "$pid" ]; then echo "grant $type $priv: no $type child found"; else
    [ "$priv" = none ] || ppriv -s "EP-$priv" "$pid"
    ppriv "$pid" | sed 's/^/  /' > "$w/after.ppriv"
    # Make the child use the privilege: a new tab on the loopback server.
    local dport; dport=$(grep -o 'DevTools listening on ws://127.0.0.1:[0-9]*' "$w/chrome.log" | grep -o '[0-9]*$' | head -1)
    curl -s -X PUT "http://127.0.0.1:$dport/json/new?http://127.0.0.1:$port/page.html" > "$w/newtab.json" || true
    sleep 8
    local served; served=$(grep -c 'GET /page.html' "$w/http.log" || true)
    local died=no; kill -0 "$pid" 2>/dev/null || died=yes
    echo "grant $type $priv: child $pid exited=$died, http GETs served=$served, $(grep -ciE 'fatal|crash|exited' "$w/chrome.log" || true) fatal/crash log lines"
  fi
  kill "$browser" "$httpd" 2>/dev/null || true
  wait "$browser" 2>/dev/null || true
  # shellcheck disable=SC2046 # two pids, split on purpose
  kill $(cat "$w/s/pids") 2>/dev/null || true
}

run_case network net_access network.mojom.NetworkService
run_case network file_read network.mojom.NetworkService
run_case network file_write network.mojom.NetworkService
run_case gpu file_read gpu-process
# The control: the same steps with nothing removed; the second load must be served.
run_case network none network.mojom.NetworkService
echo "work dir: $base"
