#!/bin/sh
# run.sh OBSD OUT (dmabuf/test): build and run test_dmabuf_il against misc/dmabuf, obsd_dmabuf.c and the dma-buf
# functions of OpenBSD drm_linux.c in the tree OBSD (cut by name, unchanged), then each DMABUF_SABOTAGE, which must
# FAIL.  The kernel model is nvidia-drm/test/dmabuf's.  Work files go under OUT.  Exit 0 = all as required.
set -eu
O=${1:?usage: run.sh OBSD OUT}; W=${2:?usage: run.sh OBSD OUT}
T=$(cd "$(dirname "$0")" && pwd); M=$T/../../nvidia-drm/test/dmabuf
mkdir -p "$W"
for f in dmabuf_close dma_buf_export dma_buf_get dma_buf_put dma_buf_fd get_dma_buf fd_install get_unused_fd_flags \
    put_unused_fd; do
  awk -v f="$f" '{ if (index($0, f "(") == 1) { p = 1; print prev } prev = $0 } p { print } p && /^}/ { exit }' \
      "$O/drm_linux.c"
done > "$W/dl_cut.c"
[ "$(grep -c '^}' "$W/dl_cut.c")" -eq 9 ] || { echo "FATAL: drm_linux.c dma-buf cut: not 9 functions" >&2; exit 1; }
set -- -m64 -O2 -Wall -Werror -Wno-format-truncation -I"$M" -I"$W"
${CC:-gcc} "$@" -o "$W/test_dmabuf_il" "$T/test_dmabuf_il.c"
"$W/test_dmabuf_il" > "$W/test_dmabuf_il.out" 2>&1 || { cat "$W/test_dmabuf_il.out" >&2; echo "FATAL: test_dmabuf_il" >&2; exit 1; }
tail -1 "$W/test_dmabuf_il.out"
for s in 1 2 3; do
  ${CC:-gcc} "$@" -DDMABUF_SABOTAGE="$s" -o "$W/neg$s" "$T/test_dmabuf_il.c"
  if "$W/neg$s" > "$W/neg$s.out" 2>&1; then echo "FATAL: NEGATIVE CONTROL test_dmabuf_il $s DID NOT FAIL" >&2; exit 1; fi
  echo "negative control (test_dmabuf_il $s) FAILS as required: $(grep -c '^FAIL' "$W/neg$s.out")"
done
# dmabuf_sg.h, the scatterlist an importer builds from the pinned pfns (i915's import), and its negative controls
${CC:-gcc} -m64 -O2 -Wall -Werror -o "$W/test_dmabuf_sg" "$T/test_dmabuf_sg.c"
"$W/test_dmabuf_sg" > "$W/test_dmabuf_sg.out" 2>&1 || { cat "$W/test_dmabuf_sg.out" >&2; echo "FATAL: test_dmabuf_sg" >&2; exit 1; }
tail -1 "$W/test_dmabuf_sg.out"
for s in 1 2 3; do
  ${CC:-gcc} -m64 -O2 -Wall -Werror -DDMABUF_SG_SABOTAGE="$s" -o "$W/sgneg$s" "$T/test_dmabuf_sg.c"
  if "$W/sgneg$s" > "$W/sgneg$s.out" 2>&1; then echo "FATAL: NEGATIVE CONTROL test_dmabuf_sg $s DID NOT FAIL" >&2; exit 1; fi
  echo "negative control (test_dmabuf_sg $s) FAILS as required: $(grep -c '^FAIL' "$W/sgneg$s.out")"
done
