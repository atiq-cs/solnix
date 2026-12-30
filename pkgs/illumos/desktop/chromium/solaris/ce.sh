#!/bin/bash
# ce.sh <ninja obj>...: rebuild objects; print unique errors.
# shellcheck source=/dev/null
. /var/tmp/chr3/env.sh
cd /var/tmp/chr2/src || exit 1
ninja -C out/r -k 0 "$@" 2>&1 | grep "error" | sed 's/\x1b\[[0-9;]*m//g; s#^\.\./\.\./##' | sort -u | cut -c1-"${W:-200}" | head -"${N:-50}"
