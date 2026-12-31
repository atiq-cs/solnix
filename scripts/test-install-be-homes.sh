#!/usr/bin/env bash
# test-install-be-homes.sh -- install-be step 7c clears a BE's own files from under a shared /home without losing any.
# Runs the step itself against a directory tree, with stand-ins for zfs, zpool and df.  Runs anywhere; SH picks the shell.
set -u
F=$(cd "$(dirname "$0")/.." && pwd)/modules/system/activation/install-be.sh; T=$(mktemp -d); bad=0
trap 'find "$T" -mindepth 0 -delete' EXIT
mkdir "$T/bin"; R=$T/be
{ echo 'die() { echo "FATAL: $*"; exit 1; }; say() { echo "$*"; }'; sed -n '/^# 7c\. /,/^# 8\. /p' "$F"; } > "$T/step.sh"
grep -q '^# 8\. ' "$T/step.sh" || { echo "FAIL: step 7c not found in install-be.sh"; exit 1; }
cat > "$T/bin/zfs" <<Z
#!/bin/sh
case "\$1" in
snapshot) mkdir -p "$R/.zfs/snapshot" "$T/snap" && cp -R "$R/." "$T/snap/" && mv "$T/snap" "$R/.zfs/snapshot/\${2#*@}" ;;
destroy) find "$R/.zfs" -delete ;;
list) cat "$T/list" ;;
esac
Z
printf '#!/bin/sh\necho -\n' > "$T/bin/zpool"
printf '#!/bin/sh\necho Filesystem; cat "%s/df"\n' "$T" > "$T/bin/df"
chmod +x "$T"/bin/*
# run <what> <want rc> <want files and dirs of the BE> <fs that df names> <zfs list lines> <path to make>...
run() {
  what=$1 wrc=$2 want=$3; echo "$4" > "$T/df"; printf '%b' "$5" > "$T/list"; shift 5
  mkdir -p "$R"; for p; do case $p in */) mkdir -p "$R$p" ;; *) mkdir -p "$R${p%/*}"; echo data > "$R$p" ;; esac; done
  PATH=$T/bin:$PATH ROOT=$R POOL=rpool BE=solnix-2 ${SH:-sh} -u "$T/step.sh" > "$T/out" 2>&1; rc=$?
  got=$(cd "$R" && find . -mindepth 1 | LC_ALL=C sort | tr '\n' ' ')
  if [ "$rc" = "$wrc" ] && [ "$got" = "$want" ]; then echo "ok: $what"
  else echo "FAIL: $what: rc $rc (want $wrc), tree '$got' (want '$want')"; cat "$T/out"; bad=1; fi
  find "$R" -delete
}
B=rpool/ROOT/solnix-2; H='rpool/home\ton\t/home\n'; X='rpool/export\ton\t/export\nrpool/export/home\ton\t/export/home\n'
run "an empty /home stays" 0 "./home " $B "$H" /home/
run "a stray empty home is removed" 0 "./home " $B "$H" /home/a/
run "a stray home with a file is moved whole, its empty directories too" 0 "./home ./home.found-by-solnix-2 \
./home.found-by-solnix-2/a ./home.found-by-solnix-2/a/d ./home.found-by-solnix-2/a/f " $B "$H" /home/a/f /home/a/d/
run "the skeleton's /export/home under a shared /export" 0 "./export " $B "$X" /export/home/
run "no shared home: the BE's own files are its own" 0 "./home ./home/a ./home/a/f " $B 'rpool/x\ton\t/x\n' /home/a/f
run "a dataset is mounted over it: refused, nothing moved" 1 "./home ./home/a ./home/a/f " rpool/home "$H" /home/a/f
run "an earlier copy is not overwritten" 1 "./home ./home.found-by-solnix-2 ./home.found-by-solnix-2/b ./home/a ./home/a/f " \
  $B "$H" /home/a/f /home.found-by-solnix-2/b
printf '#!/bin/sh\necho "rmdir: busy" >&2; exit 1\n' > "$T/bin/rmdir"; chmod +x "$T/bin/rmdir"
run "a directory that cannot be removed: refused" 1 "./home ./home/a " $B "$H" /home/a/
exit $bad
