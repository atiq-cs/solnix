#!/usr/bin/bash
# protonmail-bridge-cgo-ld.sh: the external linker go's cgo link step runs (-extld, ./protonmail-bridge.nix).
# go links the program at its random work dir (/tmp/go-buildNNN/b001/exe/a.out) and illumos ld records the -o name as the
# FILE symbol of .symtab and .SUNW_ldynsym, so two builds of the same inputs differed there.  An absolute -o is linked from
# its own directory under its basename instead.  Every other argument go passes is absolute or a flag.
# NB: SOLNIX_CGO_GCC names the store gcc; the -m64 is the one go would add from CC="gcc -m64".
o=""; a=()
while [ $# -gt 0 ]; do
  if [ "$1" = -o ] && [ $# -ge 2 ]; then o=$2; shift 2; else a+=("$1"); shift; fi
done
case "$o" in
  /*) cd "${o%/*}" || exit 1; exec "$SOLNIX_CGO_GCC" -m64 -o "${o##*/}" "${a[@]}" ;;
  "") exec "$SOLNIX_CGO_GCC" -m64 "${a[@]}" ;;
  *) exec "$SOLNIX_CGO_GCC" -m64 -o "$o" "${a[@]}" ;;
esac
