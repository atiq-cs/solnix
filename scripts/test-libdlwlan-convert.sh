#!/usr/bin/env bash
# test-libdlwlan-convert.sh <gate usr/src> [proto]: unit test for the libdlwlan.c conversions that
# scripts/patches/0037-dladm-show-wifi-ac-ax-and-ifspeed.patch adds (mac_wifi_media_t -> dladm mode, ifspeed -> 500 kb/s
# units, the ac/ax strings, connect-wifi -m refusing ac/ax).  <gate usr/src> is a gate tree with 0037 applied; [proto]
# is the gate proto whose headers it builds against (default $SOLNIX_GATE_PROTO).  It links against the running
# system's 32-bit libraries (the ones /sbin/dladm uses), since the proto's libpool needs a libxml2 the proto lacks.
# Builds scripts/test-libdlwlan-convert.c, which includes libdlwlan.c (its converters are static), with libdladm's
# other objects from the same tree (libdladm's i_dladm_* helpers are not exported), 32-bit like /sbin/dladm.
# Runs ON illumos with a C compiler (solnix-dev).  Exit 0 iff every case passes; a tree without 0037 fails to build.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
[ "$(uname -s)" = SunOS ] || { echo "SKIP: needs illumos"; exit 0; }
S=${1:?usage: test-libdlwlan-convert.sh <gate usr/src> [proto]}
P=${2:-${SOLNIX_GATE_PROTO:?set SOLNIX_GATE_PROTO or pass the proto}}
C=$S/lib/libdladm/common
L=$(/usr/bin/ldd /sbin/dladm | awk '$1 == "libdladm.so.1" {print $3}')
L=${L%/libdladm.so.1}
[ -d "$L" ] || { echo "FAIL: cannot find /sbin/dladm's library directory"; exit 1; }
grep -q 'do_convert_media' "$C/libdlwlan.c" || { echo "FAIL: $C/libdlwlan.c lacks 0037 (no do_convert_media)"; exit 1; }
T=$(mktemp -d /var/tmp/test-libdlwlan.XXXXXX); trap 'find "$T" -depth -delete' EXIT
cc=${CC:-$(command -v gcc)} || { echo "FAIL: no C compiler (set CC)"; exit 1; }
CFLAGS=(-m32 -std=gnu99 -O2 -D_REENTRANT -D__EXTENSIONS__ '-DTEXT_DOMAIN="SUNW_OST_OSLIB"'
  -I"$C" -I"$S/uts/common" -I"$P/usr/include" -Wno-unknown-pragmas)
objs=()
for f in "$C"/*.c; do
  o=$(basename "$f" .c)
  [ "$o" = libdlwlan ] && continue
  "$cc" "${CFLAGS[@]}" -w -c -o "$T/$o.o" "$f"
  objs+=("$T/$o.o")
done
"$cc" "${CFLAGS[@]}" -Wall -Wno-unused-function -o "$T/convert" "$here/test-libdlwlan-convert.c" "${objs[@]}" \
  -L"$L" -Wl,-R"$L" \
  -ldevinfo -linetutil -lsocket -lscf -lrcm -lnvpair -lexacct -lkstat -lpool -lvarpd
"$T/convert"
