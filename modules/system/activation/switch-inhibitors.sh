#!/sbin/sh
# switch-inhibitors.sh <running toplevel> <new toplevel>: refuse a live switch that changes a critical component.
# NixOS: system.switch.inhibitors (nixos/modules/system/activation/switchable-system.nix).  A generation lists
# named values in <toplevel>/switch-inhibitors, one "name<TAB>value" per line.  A name both generations carry
# whose value differs cannot change under a running system: the new generation must be booted instead.  Prints
# each such change and exits 1; exits 0 when there is none.  A name only one side has is not a change (as NixOS),
# so a generation from before this file existed never blocks.  SOLNIX_NO_CHECK=1 skips the check, as NixOS's
# NIXOS_NO_CHECK does.
# Why it exists: on 2026-12-28 a live switch on the X1 Extreme Gen 5 changed the dGPU's driver from nouveau to
# nvidia.  The new driver cannot attach while the old one holds the device, both nvidia services went to
# maintenance, and the thermal guard, restarted with new settings, rebooted the laptop under its user.
set -u
[ $# = 2 ] || { echo "usage: switch-inhibitors <running toplevel> <new toplevel>" >&2; exit 64; }
[ "${SOLNIX_NO_CHECK:-0}" = 1 ] && exit 0
old=$1/switch-inhibitors new=$2/switch-inhibitors
[ -f "$old" ] && [ -f "$new" ] || exit 0
changed=$(awk -F'\t' 'NR == FNR { o[$1] = $2; next } ($1 in o) && o[$1] != $2 { print "  " $1 ": " o[$1] " -> " $2 }' "$old" "$new")
[ -n "$changed" ] || exit 0	# guard:inhibit
echo "FATAL: this generation changes a component that cannot change under a running system:" >&2
echo "$changed" >&2
echo "Nothing was activated.  Use 'solnix-rebuild boot' and reboot instead." >&2
echo "(SOLNIX_NO_CHECK=1 skips this check; the switch may then fail or leave the system unstable.)" >&2
exit 1
