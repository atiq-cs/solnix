#!/usr/bin/env bash
# test-generate-config.sh -- self-check for solnix-generate-config's flake.lock pin.  Runs the real script with the
# module's placeholders filled in (as modules/system/activation/default.nix does) and a stub git on PATH, so it needs
# no illumos, no network and no nix.  The stub has commit $GOOD and refuses any other; GIT_OFFLINE=1 makes the server
# unreachable.  Each case checks what lands on disk, not just the exit code.
set -u
SCRIPT="${1:-$(dirname "$0")/solnix-generate-config}"
W=$(mktemp -d /tmp/gcchk.XXXXXX)
trap 'find "$W" -mindepth 1 -delete 2>/dev/null; rmdir "$W" 2>/dev/null' EXIT
FAILED=
GOOD=1111111111111111111111111111111111111111
BAD=2222222222222222222222222222222222222222
mkdir -p "$W/bin"
cat > "$W/bin/git" <<'GIT'
#!/bin/sh
[ "${GIT_OFFLINE:-0}" = 1 ] && exit 128
case "$*" in
  init*) exit 0 ;;
  *" fetch "*) case "$*" in *" $GOOD") exit 0 ;; *) exit 128 ;; esac ;;
  ls-remote*) exit 0 ;;
esac
exit 1
GIT
printf '#!/bin/sh\necho "${UNAME_P:-i386}"\n' > "$W/bin/uname"
chmod +x "$W/bin/git" "$W/bin/uname"
echo '{"baked": true}' > "$W/baked.lock"
sed -e "s,@solnixRevision@,$GOOD," -e "s,@solnixLock@,$W/baked.lock," \
    -e "s,^PATH=,PATH=$W/bin:," "$SCRIPT" > "$W/sgc"
grep -q "^PATH=$W/bin:" "$W/sgc" || { echo "FAIL  extract: PATH line moved"; exit 1; }

run() {  # <label> <revision> [env...]: generate into $W/<label>/etc/nixos; prints rc and the files written
  local label=$1 rev=$2; shift 2
  mkdir -p "$W/$label/etc"; printf 'REVISION=%s\n' "$rev" > "$W/$label/etc/solnix-release"
  env GOOD=$GOOD "$@" sh "$W/sgc" --root "$W/$label" --host t1 > "$W/$label.out" 2>&1
  echo "$? $(ls "$W/$label/etc/nixos" 2>/dev/null | tr '\n' ' ')"
}
check() {  # <label> <got> <want>
  if [ "$2" = "$3" ]; then echo "PASS  $1"; else echo "FAIL  $1: got '$2', want '$3'"; FAILED=1; fi
}
check "the built revision: locked" "$(run good $GOOD)" "0 configuration.nix flake.lock flake.nix hardware-configuration.nix "
cmp -s "$W/baked.lock" "$W/good/etc/nixos/flake.lock" || { echo "FAIL  flake.lock is not the baked lock"; FAILED=1; }
check "a revision the server lacks: refused, nothing written" "$(run bad $BAD)" "1 "
grep -q "refused: git.solnix.io has no commit $BAD" "$W/bad.out" || { echo "FAIL  no refusal message"; FAILED=1; }
check "server unreachable: written and locked" "$(run off $GOOD GIT_OFFLINE=1)" \
  "0 configuration.nix flake.lock flake.nix hardware-configuration.nix "
check "another fetchable revision: no lock" "$(run other $BAD GOOD=$BAD)" \
  "0 configuration.nix flake.nix hardware-configuration.nix "
check "no revision: no lock" "$(run dev "")" "0 configuration.nix flake.nix hardware-configuration.nix "
systems() { grep -oE '"[a-z0-9_]+-solaris"' "$W/$1/etc/nixos/flake.nix" | sort | uniq -c | tr -s ' \n' ' '; }
check "x86 (uname -p i386): system and pkgs are x86_64-solaris" "$(systems good)" ' 2 "x86_64-solaris" '
run arm $GOOD UNAME_P=aarch64 > /dev/null
check "aarch64: system and pkgs are aarch64-solaris" "$(systems arm)" ' 2 "aarch64-solaris" '
mkdir -p "$W/show/etc"; printf 'REVISION=%s\n' "$BAD" > "$W/show/etc/solnix-release"
sh "$W/sgc" --root "$W/show" --show-hardware-config > "$W/show.out" 2>&1
check "--show-hardware-config writes nothing" "$? $(ls "$W/show/etc")" "0 solnix-release"
[ -z "$FAILED" ] && echo "ALL GENERATE-CONFIG CHECKS PASS" || { echo "GENERATE-CONFIG CHECKS FAILED"; exit 1; }
