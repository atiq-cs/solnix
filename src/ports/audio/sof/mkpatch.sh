#!/usr/bin/env bash
# mkpatch.sh: write scripts/patches/0018-audiohd-sof-dmic.patch from this
# directory, so the gate patch never drifts from the tested sources.
#
# The patch is the audiohd hooks (gate/audiohd-hooks.diff, against the
# pinned audiohd) plus these files added verbatim under
# usr/src/uts/common/io/audio/drv/audiohd/: audiohd_sof.[ch], sof_tplg.[ch],
# sof_ipc3.[ch], sof_abi.h, include/ as sof-include/, and gate/kinc/stdint.h
# (a kernel <stdint.h> for them) as sof-include/stdint.h.
# Run from anywhere; --check exits 1 when the committed patch is stale.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
out=$root/scripts/patches/0018-audiohd-sof-dmic.patch
dst=usr/src/uts/common/io/audio/drv/audiohd

# One new-file diff per source, in a fixed order.
add() {
	local src=$1 path=$2 n
	n=$(wc -l < "$src")
	printf 'diff --git a/%s b/%s\nnew file mode 100644\n' "$path" "$path"
	printf -- '--- /dev/null\n+++ b/%s\n@@ -0,0 +1,%d @@\n' "$path" "$n"
	sed 's/^/+/' "$src"
}

gen() {
	cat "$here/gate/0018-header.txt"
	cat "$here/gate/audiohd-hooks.diff"
	local f
	for f in audiohd_sof.c audiohd_sof.h sof_abi.h sof_ipc3.c sof_ipc3.h \
	    sof_tplg.c sof_tplg.h; do
		add "$here/$f" "$dst/$f"
	done
	(cd "$here/include" && find . -type f | LC_ALL=C sort) | while read -r f; do
		f=${f#./}
		add "$here/include/$f" "$dst/sof-include/$f"
	done
	add "$here/gate/kinc/stdint.h" "$dst/sof-include/stdint.h"
}

if [ "${1:-}" = --check ]; then
	if ! gen | cmp -s - "$out"; then
		echo "mkpatch: $out is stale; run $0" >&2
		exit 1
	fi
	exit 0
fi
gen > "$out"
echo "wrote $out"
