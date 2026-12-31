#!/usr/bin/env bash
# test-create-homes.sh -- modules/config/create-homes.sh never makes a home under a file system that is not mounted.
# A stand-in zfs answers from $T/list and mounts only what $T/mountable names.  Runs anywhere; SH picks the shell.
set -u
S=$(cd "$(dirname "$0")/.." && pwd)/modules/config/create-homes.sh; T=$(mktemp -d); bad=0
trap 'find "$T" -mindepth 0 -delete' EXIT
mkdir "$T/bin"
cat > "$T/bin/zfs" <<Z
#!/bin/sh
case "\$1" in
list) cat "$T/list" ;;
mount) echo "\$2" >> "$T/mounts"; grep -qx "\$2" "$T/mountable" ;;
esac
Z
chmod +x "$T/bin/zfs"
me=$(id -un) gr=$(id -gn)
# run <what> <want rc> <want homes> <zfs list lines, @ = root> <mountable> <home>...
run() {
  what=$1 wrc=$2 want=$3 mountable=$5; printf '%b' "$4" | sed "s,@,$T/r,g" > "$T/list"; shift 5
  echo "$mountable" > "$T/mountable"; : > "$T/mounts"; mkdir -p "$T/r/home"
  args=(); for h; do args+=("$me" "$gr" "$T/r$h"); done
  PATH=$T/bin:$PATH ${SH:-sh} "$S" "${args[@]}" > "$T/out" 2>&1; rc=$?
  got=$(cd "$T/r" && find . -mindepth 2 -type d | sort | tr '\n' ' ')
  if [ "$rc" = "$wrc" ] && [ "$got" = "$want" ]; then echo "ok: $what"
  else echo "FAIL: $what: rc $rc (want $wrc), homes '$got' (want '$want')"; cat "$T/out"; bad=1; fi
  find "$T/r" -mindepth 0 -delete
}
run "mounted: the home is made" 0 "./home/a " 'yes\ton\t@/home\trpool/home\n' "" /home/a
run "not mounted and cannot be: nothing is made" 97 "" 'no\ton\t@/home\trpool/home\n' "" /home/a
run "not mounted, then mounted: the home is made" 0 "./home/a " 'no\ton\t@/home\trpool/home\n' rpool/home /home/a
run "the home is a dataset of its own" 97 "" 'yes\ton\t@/home\trpool/home\nno\ton\t@/home/a\trpool/home/a\n' "" /home/a
run "noauto, legacy and a like-named path do not count" 0 "./home/a " \
  'no\tnoauto\t@/home\trpool/x\nno\ton\tlegacy\trpool/y\nno\ton\t@/hom\trpool/z\n' "" /home/a
run "one user blocked, the other served" 97 "./home/b " 'no\ton\t@/home/a\trpool/home/a\n' "" /home/a /home/b
exit $bad
