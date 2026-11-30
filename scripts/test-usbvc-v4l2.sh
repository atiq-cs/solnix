#!/usr/bin/env bash
# test-usbvc-v4l2.sh <illumos-gate tree>: the usbvc poll entry, the 0033 frame-enumeration ioctls and 0038's reduced
# frame intervals (ENUM_FRAMEINTERVALS, S_PARM, G_PARM), extracted from the tree's own usbvc sources and compiled against
# userland mocks (test-usbvc-v4l2/hmock.h), so the logic runs with no camera and no kernel.  Exit 0 = every check passed.
# NEG: on a stock tree the poll entry is nochpoll, which answers ENXIO, and the poll checks fail (exit 1); with 0033 but
# not 0038 the interval checks fail.  A tree without 0033 runs the poll checks only.
set -euo pipefail
T=${1:?usage: test-usbvc-v4l2.sh <illumos-gate tree>}
D="$(cd "$(dirname "$0")" && pwd)/test-usbvc-v4l2"
C="$T/usr/src/uts/common/io/usb/clients/video/usbvc"
W=$(mktemp -d)
entry=$(grep -E '^[[:space:]]+[a-z_]+,[[:space:]]+/\* poll \*/' "$C/usbvc.c" | awk '{print $1}' | tr -d ,)
echo "cb_ops poll entry: $entry"
{
  echo "#include \"$D/hmock.h\""
  echo "#include \"$W/vdev.h\""
  [ "$entry" = nochpoll ] || python3 "$D/extract.py" "$C/usbvc.c" usbvc_chpoll
  echo "#define POLLFN $entry"
  if grep -q '^usbvc_simplify_fraction(' "$C/usbvc_v4l2.c"; then
    echo "#define HAVE_0038 1"
    grep '^#define[[:space:]]USBVC_FRAC_' "$C/usbvc_v4l2.c"
    python3 "$D/extract.py" "$C/usbvc_v4l2.c" usbvc_simplify_fraction
  fi
  if grep -q '^usbvc_v4l2_enum_framesizes(' "$C/usbvc_v4l2.c"; then
    echo "#define HAVE_0033 1"
    python3 "$D/extract.py" "$C/usbvc_v4l2.c" usbvc_match_image_size usbvc_v4l2_pix_defaults usbvc_v4l2_find_fmtgrp \
      usbvc_v4l2_enum_framesizes usbvc_v4l2_enum_frameintervals usbvc_v4l2_try_format usbvc_find_interval \
      usbvc_v4l2_set_parm usbvc_v4l2_get_parm
  fi
  cat "$D/htest.c"
} >"$W/t.c"
# the tree's own videodev2.h for the types and constants; the ioctl numbers are not used here
grep -v 'sys/ioccom.h' "$T/usr/src/uts/common/sys/videodev2.h" | sed 's/_IO[RW]*(.*)/0/' >"$W/vdev.h"
gcc -std=gnu11 -Wall -Wno-unused-function -Werror -o "$W/t" "$W/t.c"
set +e
"$W/t"
r=$?
find "$W" -mindepth 1 -delete
rmdir "$W"
exit $r
