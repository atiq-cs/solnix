#!/usr/bin/env bash
# test-libfuse-solnix.sh -- libfuse-solnix (pkgs/illumos/libfuse-solnix.nix) and the module that lets its mount helper
# mount (modules/config/solnix-document-portal.nix, solnix.sandbox.documentPortal).
#  eval (any host with nix): off by default, so exec_attr is not generated; on, exec_attr is the stock file plus exactly
#    one line granting sys_mount and net_privaddr to the package's solnix-fuse-mount, and the package is in the
#    system profile.
#  run (an illumos host booted with solnix.sandbox.documentPortal.enable, FUSE_RUN=1, as root, FUSE_USERS="A B" two
#    ordinary users with no other use): A serves grantfs (src/libfuse-solnix/grantfs.c) on its $XDG_RUNTIME_DIR/doc.
#    A reads a granted file, an ungranted one is absent, a grant shows and a revoke hides, and
#    SIGTERM unmounts.  NEG: B and root can't read A's mount; B's own NFS call to A's server is refused; the helper
#    refuses B on A's port, on A's directory, unmounting A's mount, a non-loopback server, a host name, another
#    mount point, a ../ escape, an XDG_RUNTIME_DIR open to others, and a call without pfexec.
#   bash scripts/test-libfuse-solnix.sh [repo]                    # eval checks
#   FUSE_RUN=1 FUSE_USERS="u1 u2" bash scripts/test-libfuse-solnix.sh   # the run checks only (illumos)
# Exits 0 on pass, 1 on any FAIL.
F=$(cd "${1:-$(dirname "$0")/..}" && pwd)
bad=0
ok() { echo "ok: $1"; }; no() { echo "FAIL: $1"; bad=1; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1: got: $(printf '%s' "$2" | cut -c1-200)"; fi; }  # check <name> <got> <want>
has() { case $2 in *"$3"*) ok "$1" ;; *) no "$1: got: $(printf '%s' "$2" | tail -1 | cut -c1-200)" ;; esac; }

# The run checks: everything A does goes through `as A`, with HOME and XDG_RUNTIME_DIR under one scratch tree.
run_checks() {
  local a b ua ub W H G M D GR P gpid i
  read -r a b <<< "${FUSE_USERS:-}"
  [ -n "$a" ] && [ -n "$b" ] || { echo "FAIL: FUSE_USERS must name two users"; exit 1; }
  H=$(command -v solnix-fuse-mount); G=$(dirname "$(dirname "$H")")/libexec/libfuse-solnix/grantfs
  [ -x "$H" ] && [ -x "$G" ] || { echo "FAIL: solnix-fuse-mount/grantfs not installed"; exit 1; }
  ua=$(id -u "$a"); ub=$(id -u "$b")
  W=$(mktemp -d /var/tmp/test-libfuse.XXXXXX); chmod 755 "$W"
  for u in "$a" "$b"; do
    mkdir -p "$W/run/$(id -u "$u")/doc" "$W/home/$u"; chmod 0700 "$W/run/$(id -u "$u")"
    chown -R "$u" "$W/run/$(id -u "$u")" "$W/home/$u"
  done
  as() { local u=$1; shift; su "$u" -c "HOME=$W/home/$u XDG_RUNTIME_DIR=$W/run/$(id -u "$u") $*" 2>&1; }
  M=$W/run/$ua/doc; D=$W/home/$a/data; GR=$W/home/$a/grants
  as "$a" "mkdir $D; echo granted-content > $D/a.txt; echo secret > $D/b.txt; echo a.txt > $GR" > /dev/null

  # A mounts grantfs; it prints "mounted" once the helper has run.
  su "$a" -c "HOME=$W/home/$a XDG_RUNTIME_DIR=$W/run/$ua $G $D $GR $M > $W/home/$a/gfs.log 2>&1 & echo \$!" \
    > "$W/gfs.pid"
  gpid=$(cat "$W/gfs.pid")
  for ((i = 0; i < 60; i++)); do grep -q mounted "$W/home/$a/gfs.log" && break; sleep 0.5; done
  P=$(awk -v m="$M" '$2==m {print $4}' /etc/mnttab | tr ',' '\n' | sed -n 's/^port=//p')
  [ -n "$P" ] || { no "mount: $(tail -2 "$W/home/$a/gfs.log")"; kill "$gpid"; exit 1; }
  ok "mount: NFS on 127.0.0.1:$P, $(awk -v m="$M" '$2==m {print $4}' /etc/mnttab | grep -o 'nosuid.*noac')"
  check "ls shows only the grant" "$(as "$a" "ls $M")" a.txt
  check "read granted" "$(as "$a" "cat $M/a.txt")" granted-content
  has "ungranted absent" "$(as "$a" "cat $M/b.txt")" "No such file"
  # grantfs polls GRANTS every 50 ms (the portal invalidates before it answers), so give it a beat.
  as "$a" "echo b.txt >> $GR" > /dev/null; sleep 0.3
  check "grant shows" "$(as "$a" "cat $M/b.txt")" secret
  as "$a" "echo b.txt > $GR" > /dev/null; sleep 0.3
  has "revoke hides" "$(as "$a" "cat $M/a.txt")" "No such file"

  # NEGs: another uid, at the file system, at RPC, and at the helper.
  has "NEG $b can't list A's mount" "$(as "$b" "ls $M")" "Permission denied"
  has "NEG $b can't read A's file" "$(as "$b" "cat $M/b.txt")" "Permission denied"
  has "NEG root can't list A's mount" "$(ls "$M" 2>&1)" "Permission denied"
  has "NEG $b's own NFS call refused" "$(as "$b" "rpcinfo -n $P -t 127.0.0.1 100003 3")" "not available"
  has "CTRL A's own NFS call answered" "$(as "$a" "rpcinfo -n $P -t 127.0.0.1 100003 3")" "ready and waiting"
  local Rb=$W/run/$ub
  has "NEG $b on A's port" "$(as "$b" "pfexec $H mount 127.0.0.1:$P $Rb/doc")" "belongs to another user"
  has "NEG $b on A's directory" \
    "$(su "$b" -c "XDG_RUNTIME_DIR=$W/run/$ua pfexec $H mount 127.0.0.1:$P $M" 2>&1)" "not the caller's directory"
  has "NEG $b unmounts A's mount" \
    "$(su "$b" -c "XDG_RUNTIME_DIR=$W/run/$ua pfexec $H umount 127.0.0.1:$P $M" 2>&1)" "not the caller's directory"
  has "NEG non-loopback server" "$(as "$b" "pfexec $H mount 10.0.0.1:2049 $Rb/doc")" "must be 127.0.0.1"
  has "NEG host name" "$(as "$b" "pfexec $H mount localhost:$P $Rb/doc")" "must be 127.0.0.1"
  has "NEG other mount point" "$(as "$b" "pfexec $H mount 127.0.0.1:$P $W/home/$b")" "mount point must be"
  has "NEG ../ escape" "$(as "$b" "pfexec $H mount 127.0.0.1:$P $Rb/doc/../../$ua/doc")" "Permission denied"
  chmod 755 "$Rb"
  has "NEG XDG_RUNTIME_DIR open" "$(as "$b" "pfexec $H mount 127.0.0.1:$P $Rb/doc")" "open to others"
  chmod 700 "$Rb"
  # B serves its own grantfs (a second user can mount too), then tries to unmount it without pfexec.
  as "$b" "mkdir $W/home/$b/d; : > $W/home/$b/g" > /dev/null
  su "$b" -c "HOME=$W/home/$b XDG_RUNTIME_DIR=$Rb $G $W/home/$b/d $W/home/$b/g $Rb/doc > $W/home/$b/gfs.log 2>&1 &
    echo \$!" > "$W/gfsb.pid"
  for ((i = 0; i < 60; i++)); do grep -q mounted "$W/home/$b/gfs.log" && break; sleep 0.5; done
  local Pb; Pb=$(awk -v m="$Rb/doc" '$2==m {print $4}' /etc/mnttab | tr ',' '\n' | sed -n 's/^port=//p')
  if [ -n "$Pb" ]; then ok "CTRL $b mounts its own"
  else no "CTRL $b mounts its own: $(tail -1 "$W/home/$b/gfs.log")"; fi
  # Its own checks pass; the kernel refuses, since the helper holds nothing without pfexec.
  has "NEG no pfexec, no unmount" "$(as "$b" "$H umount 127.0.0.1:$Pb $Rb/doc")" "insufficient privileges"
  kill -TERM "$(cat "$W/gfsb.pid")"
  check "A's mount still there" "$(awk -v m="$M" '$2==m' /etc/mnttab | wc -l | tr -d ' ')" 1

  kill -TERM "$gpid"; for ((i = 0; i < 20; i++)); do kill -0 "$gpid" 2>/dev/null || break; sleep 0.5; done
  check "SIGTERM unmounts" "$(awk -v m="$M" '$2==m' /etc/mnttab | wc -l | tr -d ' ')" 0
  sleep 1; find "$W" -depth -delete
  [ $bad = 0 ] && echo "PASS" || echo "FAILED"; exit $bad
}
[ "${FUSE_RUN:-}" = 1 ] && run_checks

ev() { nix eval --raw --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1; }
E='c.environment.generatedEtc'
check "off: exec_attr not generated" "$(ev "toString ($E ? \"security/exec_attr\")" '{ }')" ""
on='{ solnix.sandbox.documentPortal.enable = true; }'
got=$(ev "$E.\"security/exec_attr\"" "$on")
stock=$(cat "$F/modules/config/exec_attr.stock")
extra=${got#"$stock"$'\n'}
pkg=$(ev 'c.solnix.sandbox.documentPortal.package.outPath' "$on")
want="Basic Solaris User:suser:cmd:::$pkg/bin/solnix-fuse-mount:privs=sys_mount,net_privaddr"
if [ "$extra" != "$got" ] && [ "$extra" = "$want" ]; then
  ok "on: stock exec_attr + one grant"
else
  no "on: exec_attr tail: $(printf '%s' "$extra" | tail -2 | cut -c1-200)"
fi
check "on: package in the system profile" \
  "$(ev "toString (builtins.elem c.solnix.sandbox.documentPortal.package c.environment.systemPackages)" "$on")" 1
[ $bad = 0 ] && echo "PASS" || echo "FAILED"; exit $bad
