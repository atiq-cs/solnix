#!/bin/bash
# nb.sh <targets...>: ninja -k 0 in out/r, log to /var/tmp/chr3/nb.log; prints error count.
# shellcheck source=/dev/null
. /var/tmp/chr3/env.sh
cd /var/tmp/chr2/src || exit 1
ninja -C out/r -j "${J:-48}" -k "${K:-0}" "$@" > /var/tmp/chr3/nb.log 2>&1; rc=$?
echo "rc=$rc errors: $(grep -c 'error:' /var/tmp/chr3/nb.log) failed: $(grep -c '^FAILED' /var/tmp/chr3/nb.log)"
