#!/bin/bash
# ppriv-check.sh <browser pid> <sandbox|--no-sandbox>: check the privilege
# sets of a headless_shell browser's live children.
#
# Each child's process type comes from its --type= (and --utility-sub-type=)
# switch.  With the sandbox on, E, I, P and L must all equal that type's set in
# solaris_sandbox.cc's policy table, and the child must lead a session of its
# own.  With --no-sandbox, the renderer must still hold the basic set: that is
# the negative control.  ppriv -v prints sets by name, so basic expands to its
# nine privileges.  Prints one line per child and exits non-zero on any
# mismatch, or if no renderer or (with the sandbox on) no GPU process was
# found: the GPU process gives up file_read only after it has initialized GL,
# so the check must see a live one.
set -uo pipefail
BROWSER=${1:?usage: ppriv-check.sh <browser pid> <mode>}
MODE=${2:?usage: ppriv-check.sh <browser pid> <mode>}

# The policy table (solaris_sandbox.cc), as ppriv prints a set: comma-separated
# and sorted.  "none" is the empty set.
expected_set() {
  case "$1" in
    renderer|utility|gpu) echo none ;;
    network) echo file_read,file_write,net_access ;;
    audio) echo file_read,file_write ;;
    *) echo unknown ;;
  esac
}

# Prints the type a child's command line names: renderer, gpu, network or
# utility (for every utility sub-type except the network service).
child_type() {
  local args
  args=$(pargs -l "$1" 2>/dev/null)
  case "$args" in
    *--type=renderer*) echo renderer ;;
    *--type=gpu-process*) echo gpu ;;
    *--utility-sub-type=network.mojom.NetworkService*) echo network ;;
    *--utility-sub-type=audio.mojom.AudioService*) echo audio ;;
    *--type=utility*) echo utility ;;
    *) echo other ;;
  esac
}

# Prints one privilege set ("E", "I", "P" or "L") of a process by name (ppriv
# -v), sorted, and "none" when it is empty.
priv_set() {
  local set
  set=$(ppriv -v "$1" | sed -n "s/^[[:space:]]*$2: //p" | tr ',' '\n' | grep -v '^$' | sort | paste -sd, -)
  echo "${set:-none}"
}

# The basic set by name: what an unsandboxed child of an ordinary user keeps.
BASIC=file_link_any,file_read,file_write,net_access,proc_exec,proc_fork,proc_info,proc_secflags,proc_session

fail=0
renderers=0
gpus=0
for pid in $(pgrep -P "$BROWSER"); do
  type=$(child_type "$pid")
  [ "$type" = other ] && continue
  [ "$type" = renderer ] && renderers=$((renderers + 1))
  [ "$type" = gpu ] && gpus=$((gpus + 1))
  sets="E=$(priv_set "$pid" E) I=$(priv_set "$pid" I) P=$(priv_set "$pid" P)"
  limit=$(priv_set "$pid" L)
  sid=$(ps -o sid= -p "$pid" | tr -d ' ')
  if [ "$MODE" = --no-sandbox ]; then
    # Negative control: no drop, so the renderer keeps the basic set.
    want="E=$BASIC I=$BASIC P=$BASIC"
    if [ "$type" = renderer ] && [ "$sets" != "$want" ]; then fail=1; fi
    echo "$type pid=$pid sid=$sid $sets (control: renderer wants $want)"
  else
    s=$(expected_set "$type")
    want="E=$s I=$s P=$s"
    # The limit set must not exceed the profile either: it bounds what an exec could regain.
    if [ "$sets" != "$want" ] || [ "$limit" != "$s" ] || [ "$sid" != "$pid" ]; then fail=1; fi
    echo "$type pid=$pid sid=$sid $sets L=$limit (want $want L=$s, sid=pid)"
  fi
done
if [ "$renderers" = 0 ]; then
  echo "no renderer found under browser $BROWSER" >&2
  fail=1
fi
if [ "$MODE" != --no-sandbox ] && [ "$gpus" = 0 ]; then
  echo "no GPU process found under browser $BROWSER" >&2
  fail=1
fi
exit $fail
