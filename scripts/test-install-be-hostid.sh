#!/usr/bin/env bash
# test-install-be-hostid.sh -- self-check for install-be's drop_legacy_hostid.  Extracts the REAL function from
# install-be.sh and runs it in fake BEs.  Wants: the bare "0x1b0b57ec" line every install wrote before 03fea0d5 (the
# kernel reads only the rot47-quoted form, so it booted hostid 0) is removed, so the next boot derives the hostid from
# SMBIOS; a quoted /etc/hostid (svc-hostid's), any other bare value, and a missing file are left as they are.  The
# control is install-be without the function (main before this change): it must FAIL the legacy case.  No illumos.
set -u
IBE="${1:-$(dirname "$0")/../modules/system/activation/install-be.sh}"
W=$(mktemp -d "${TMPDIR:-/tmp}/hostidchk.XXXXXX")
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=; ok() { echo "PASS  $1"; }; bad() { echo "FAIL  $1"; FAILED=1; }

{ grep -E '^(die|say)\(\) ' "$IBE"; awk '/^drop_legacy_hostid\(\) \{/,/^\}/' "$IBE"; } > "$W/fn.sh"
grep -q '^drop_legacy_hostid() ' "$W/fn.sh" || { echo "FAIL  extract: drop_legacy_hostid not found in $IBE"; exit 1; }
grep -qx 'drop_legacy_hostid' "$IBE" || { echo "FAIL  install-be does not call drop_legacy_hostid"; exit 1; }
sh -n "$W/fn.sh" || { echo "FAIL  extracted block is not valid shell"; exit 1; }
no_drop() { :; }

# svc-hostid's file for hostid 1b0b57ec: "# DO NOT EDIT", then 0x1b0b57ec rot47'd and quoted.
quoted=$(printf '# DO NOT EDIT\n"%s"\n' "$(echo 0x1b0b57ec | tr 'P-~!-O' '!-OP-~')")

check() {   # $1 = label, $2 = function, $3 = the BE's etc/hostid ("" = none), $4 = want gone(1)/kept(0)
  local BE="$W/be.$1"; mkdir -p "$BE/etc"
  [ -z "$3" ] || printf '%s\n' "$3" > "$BE/etc/hostid"
  # shellcheck disable=SC1091  # fn.sh is extracted from install-be.sh at run time
  ( cd "$BE" && . "$W/fn.sh" && "$2" ) 2> "$W/$1.err" || { bad "$1: $2 failed: $(head -1 "$W/$1.err")"; return; }
  if [ "$4" = 1 ]; then
    if [ ! -e "$BE/etc/hostid" ]; then ok "$1: removed"; else bad "$1: still there: $(head -1 "$BE/etc/hostid")"; fi
  elif [ -z "$3" ]; then
    if [ ! -e "$BE/etc/hostid" ]; then ok "$1: still none"; else bad "$1: a file appeared"; fi
  else
    if [ "$(cat "$BE/etc/hostid")" = "$3" ]; then ok "$1: kept byte for byte"; else bad "$1: changed"; fi
  fi
}
check legacy drop_legacy_hostid 0x1b0b57ec 1
check quoted drop_legacy_hostid "$quoted" 0
check other-bare drop_legacy_hostid 0x12345678 0
check legacy-plus drop_legacy_hostid "$(printf '0x1b0b57ec\n# edited')" 0
check none drop_legacy_hostid "" 0

# negative control: install-be without the function keeps the legacy file
CFAILED=$FAILED; FAILED=
check ctl-legacy no_drop 0x1b0b57ec 1 > "$W/ctl.out"
if [ -n "$FAILED" ]; then echo "PASS  control (no drop_legacy_hostid) FAILS the legacy case as required"
else echo "FAIL  control passed the legacy case"; CFAILED=1; fi
FAILED=$CFAILED
if [ -n "$FAILED" ]; then echo "SOME FAILED"; exit 1; fi
echo "ALL PASS"
