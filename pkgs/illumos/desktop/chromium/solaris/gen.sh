#!/bin/bash
# gen.sh: gn gen out/r on the host.
# shellcheck source=/dev/null
. /var/tmp/chr3/env.sh
cd /var/tmp/chr2/src || exit 1
/nix/store/l1zv3r40pn1qg3sxq4izmzx0ak5w71li-gn-0-unstable-2026-10-08/bin/gn gen out/r "$@" 2>&1 | head -"${N:-40}"
