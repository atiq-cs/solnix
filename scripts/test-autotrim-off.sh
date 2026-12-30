#!/usr/bin/env bash
# test-autotrim-off.sh [repo] -- the trim-integrity rule (illumos 18615 + 18384: TRIM can lose writes), kept until the
# gate pin carries both fixes (docs/zfs-pools.md):
#   1. every `zpool create` a solnix script, module or image builder runs passes -o autotrim=off;
#   2. nothing runs or schedules a TRIM: no `zpool trim`, no autotrim=on, no ported NixOS services.zfs.trim.
# Scans the git-tracked scripts (*.sh, *.nix, *.py, shebang files) outside docs/; the scripts/test-*.sh fixtures are
# skipped. Comments are ignored and backslash-continued lines are joined. Runs anywhere (git, bash, awk).
# Self-check first: planted bad files must be caught and planted harmless ones must not.
set -u
R=${1:-$(cd "$(dirname "$0")/.." && pwd)}
W=$(mktemp -d /tmp/autotrim.XXXXXX); trap 'find "$W" -mindepth 1 -delete; rmdir "$W"' EXIT
PROG='
function flush(   s, n, seg) {
  if (buf == "") return
  s = buf; buf = ""
  if (s ~ /zpool[ \t]+trim|autotrim[ \t]*=[ \t]*"?on|services\.zfs\.trim/) print fn ":" start ": runs or schedules a TRIM"
  while (match(s, /(^|[;&|({!]|\$\(|then|do|sudo|run_to [0-9]+|run|if|exec)[ \t]*zpool[ \t]+create/)) {
    s = substr(s, RSTART + RLENGTH)
    n = match(s, /zpool[ \t]+create/); seg = n ? substr(s, 1, n - 1) : s
    if (seg !~ /-o[ \t]*autotrim=off/) print fn ":" start ": zpool create without -o autotrim=off"
  }
}
FNR == 1 { flush() }
{
  line = $0
  if (buf == "" && line ~ /^[ \t]*#/) next
  sub(/[ \t]#.*$/, "", line)
  if (buf == "") { start = FNR; fn = FILENAME }
  if (line ~ /\\$/) { buf = buf substr(line, 1, length(line) - 1) " "; next }
  buf = buf line; flush()
}
END { flush() }'
FAILED=0
want() { # want <n violations> <fixture name> <lines...>
  local n=$1 f=$W/$2; shift 2; printf '%s\n' "$@" > "$f"
  local got; got=$(awk "$PROG" "$f" | wc -l | tr -d ' ')
  if [ "$got" = "$n" ]; then echo "PASS  self-check $(basename "$f"): $got"; else echo "FAIL  self-check $(basename "$f"): want $n, got $got"; FAILED=1; fi
}
want 1 bare.sh 'zpool create -f tank c1d0'
want 0 continued.sh 'run_to 60 zpool create -f -d \' '  -o autotrim=off -m none tank c1d0 || die x'
want 1 second-of-two.sh 'if ! zpool create -f -o autotrim=off a c1d0 \' '   && ! zpool create -f a c1d0s0; then :; fi'
want 1 subst.sh '_e=$(run_to 60 zpool create -f t c1d0 2>&1)'
want 1 or-chain.nix '  zpool list p >/dev/null 2>&1 || zpool create -f p c1d0'
want 0 harmless.sh '# zpool create tank c1d0' 'echo "zpool create failed"' 'log "throwaway zpool create (rc=0)"' 'x=1  # (zpool create -B labels it)'
want 1 trim.sh 'zpool trim tank'
want 1 set-on.sh 'zpool set autotrim=on tank'
want 1 nixos-trim.nix '  services.zfs.trim.enable = true;'
want 2 create-on.sh 'zpool create -o autotrim=on tank c1d0'
[ "$FAILED" = 0 ] || { echo "FAIL  the checker itself is broken; not scanning"; exit 1; }

git -C "$R" grep -l -I -E 'zpool[[:space:]]+(create|trim)|autotrim|services\.zfs\.trim' -- . ':!docs' ':!*.md' ':!scripts/test-*.sh' \
  > "$W/cand" || { echo "FAIL  git grep found no candidates in $R (wrong repo?)"; exit 1; }
: > "$W/files"
while read -r f; do
  case $f in *.sh|*.nix|*.py) echo "$R/$f";; *) head -c2 "$R/$f" | grep -q '^#!' && echo "$R/$f";; esac
done < "$W/cand" >> "$W/files"
nf=$(wc -l < "$W/files" | tr -d ' ')
[ "$nf" -gt 0 ] || { echo "FAIL  no scripts to scan"; exit 1; }
tr '\n' '\0' < "$W/files" | xargs -0 awk "$PROG" | sed "s|^$R/||" > "$W/bad"
if [ -s "$W/bad" ]; then cat "$W/bad"; echo "FAIL  $(wc -l < "$W/bad" | tr -d ' ') violation(s) in $nf scanned files"; exit 1; fi
echo "PASS  $nf scanned files: every zpool create sets autotrim=off, and nothing runs a TRIM"
