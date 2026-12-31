#!/bin/sh
# create-homes.sh <user> <group> <home> [...]: make each missing home, mode 0700 (users.users.<name>.createHome).
#
# Never under a file system that should be mounted and is not: that home would land on the file system below it, hide
# the user's real one, and make every later `zfs mount -a` refuse the mountpoint ("directory is not empty").  Such a
# home is left out and the service ends degraded, so `svcs -x` names it.
rc=0

# Status 0 when everything that belongs at or above $1 is mounted.  `return` inside the loop is meant: the loop runs in
# this shell under ksh93 and in a subshell under others, and gives the function's status in both.
mounted_above() {
  zfs list -H -o mounted,canmount,mountpoint,name -t filesystem 2>/dev/null |
    while IFS='	' read -r _is _can _mp _ds; do
      [ "$_is" = no ] && [ "$_can" = on ] || continue
      case "$1/" in "$_mp"/*) ;; *) continue ;; esac
      zfs mount "$_ds" || { echo "$1: not created, because $_ds is not mounted on $_mp"; return 1; }
    done
}

while [ $# -ge 3 ]; do
  u=$1 g=$2 h=$3; shift 3
  mounted_above "$h" || { rc=97; continue; }   # SMF_EXIT_MON_DEGRADE
  # shellcheck disable=SC2174 # only the home itself is 0700; a missing parent gets the usual mode
  [ -d "$h" ] || mkdir -p -m 0700 "$h" || { rc=97; continue; }
  # A home owned by root is what appears when a dataset under it was mounted before the account's home existed.
  # shellcheck disable=SC2012 # illumos has no stat(1), and only the owner field is read
  [ "$(ls -ld "$h" | awk '{print $3}')" != root ] || chown "$u:$g" "$h" || rc=97
done
exit $rc
