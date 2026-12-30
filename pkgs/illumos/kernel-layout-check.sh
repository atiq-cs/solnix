#!/usr/bin/bash
# kernel-layout-check.sh GENUNIX UTS: does a module compiled against the kernel headers in UTS (an illumos-gate
# usr/src/uts tree) see the same struct layouts as the kernel GENUNIX was built with?
#
# The kernel's CTF (ctfdump -t) gives each struct's size and each member's bit offset.  This writes them out as
# _Static_assert()s and compiles that file against UTS with the include flags the out-of-tree modules use
# (nvidia-oss.nix KINC; dgputemp and touchpad take UTS the same way, after the proto).  Exit 0 when every
# assertion holds; exit 1 and print the failing assertions when any does not.  Exit 2 when the check itself
# cannot run (no ctfdump, a struct missing from the CTF, a compiler error that is not an assertion).
#
# NB: the struct list is those a module can reach and a carried patch can change (0015 grows vnode_t, proc_t,
# klwp_t, user_t, zone_t and brand_t).  Member offsets are checked only for structs with no bit-fields, because
# offsetof() refuses a bit-field; their sizes are still checked.  struct cpu is left out on purpose: its
# machcpu part depends on _MACHDEP, which the kernel sets and modules do not.
#
# Environment: GATE_INC (optional) is the gate proto's usr/include, searched last as the modules do.
set -eu
genunix=${1:?usage: kernel-layout-check.sh GENUNIX UTS}
uts=${2:?usage: kernel-layout-check.sh GENUNIX UTS}
sized="vnode file _kthread _klwp proc user zone cred uio sonode brand"
offsets="vnode file _kthread _klwp proc user zone"

[ -f "$genunix" ] || { echo "layout-check: no kernel at $genunix" >&2; exit 2; }
[ -f "$uts/common/sys/vnode.h" ] || { echo "layout-check: $uts is not a usr/src/uts tree" >&2; exit 2; }
command -v ctfdump >/dev/null || { echo "layout-check: no ctfdump on PATH" >&2; exit 2; }
work=$(mktemp -d "${TMPDIR:-/tmp}/layout-check.XXXXXX")
trap 'find "$work" -depth -delete' EXIT

# Step 1: the kernel's view.  ctfdump -t prints "  <id> struct NAME (SIZE bytes)" for each struct, then one
# "\tMEMBER type=T off=BITS bits (...)" line per member.  Keep the first definition of each listed struct.
ctfdump -t "$genunix" > "$work/ctf.txt" || { echo "layout-check: ctfdump -t $genunix failed" >&2; exit 2; }
awk -v sized=" $sized " -v offs=" $offsets " '
  /^  [<[][0-9]+[]>] / {
    cur = ""
    if ($2 == "struct" && $4 ~ /^\([0-9]+$/ && index(sized, " " $3 " ") && !($3 in seen)) {
      cur = $3; seen[cur] = 1; sz = substr($4, 2)
      printf "_Static_assert(sizeof (struct %s) == %s, \"sizeof (struct %s) is %s in the kernel\");\n", cur, sz, cur, sz
    }
    next
  }
  cur != "" && /^\t/ && index(offs, " " cur " ") {
    m = $1; off = $3; sub(/^off=/, "", off)
    if (m == "<anon>" || off % 8 != 0) next
    printf "_Static_assert(__builtin_offsetof(struct %s, %s) == %d, \"offsetof(struct %s, %s) is %d in the kernel\");\n", cur, m, off / 8, cur, m, off / 8
  }' "$work/ctf.txt" > "$work/asserts.h"
for s in $sized; do
  grep -q "sizeof (struct $s)" "$work/asserts.h" || { echo "layout-check: struct $s not in $genunix's CTF" >&2; exit 2; }
done

# Step 2: the module's view, the same headers in the same order as the modules include them.
cat > "$work/probe.c" <<'EOF'
#include <sys/types.h>
#include <sys/param.h>
#include <sys/systm.h>
#include <sys/vnode.h>
#include <sys/file.h>
#include <sys/thread.h>
#include <sys/klwp.h>
#include <sys/proc.h>
#include <sys/user.h>
#include <sys/zone.h>
#include <sys/cred_impl.h>
#include <sys/uio.h>
#include <sys/socketvar.h>
#include <sys/brand.h>
#include "asserts.h"
EOF
inc="-I$uts/i86pc -I$uts/intel -I$uts/common -isystem $(gcc -print-file-name=include)"
[ -z "${GATE_INC:-}" ] || inc="$inc -idirafter $GATE_INC"
# shellcheck disable=SC2086 # $inc is a list of flags
if gcc -m64 -std=gnu11 -fsyntax-only -ffreestanding -nostdinc -D_KERNEL -D_SYSCALL32 -D_SYSCALL32_IMPL \
    -D_ELF64 -D_DDI_STRICT -Dsun -D__sun -D__SVR4 $inc -I"$work" "$work/probe.c" 2> "$work/cc.log"; then
  echo "layout-check: PASS $(grep -c . "$work/asserts.h") layouts of $genunix match $uts"
  exit 0
fi
if grep -q 'static assertion failed' "$work/cc.log"; then
  grep 'static assertion failed' "$work/cc.log" | sed 's/.*static assertion failed: /layout-check: MISMATCH /' >&2
  exit 1
fi
echo "layout-check: the probe did not compile against $uts:" >&2; head -20 "$work/cc.log" >&2
exit 2
