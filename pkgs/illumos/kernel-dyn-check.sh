#!/usr/bin/bash
# kernel-dyn-check.sh <dir>: fail if any ELF object under <dir> (a kernel tree: unix, genunix and the modules)
# carries a RUNPATH or RPATH, or a NEEDED entry with an empty name.
#
# A module's NEEDED names are its depends_on list, which krtld resolves at modload; the proto's kernel objects
# carry no RUNPATH, since neither krtld nor the boot loader reads one.  An elfedit dyn:runpath on a module leaves
# both marks: the new string lands past the module's .strtab and the NEEDED names come out empty
# (mk-illumos-component.nix, kernelObjects).  Each bad object is printed with its marks.  elfdump comes from the
# environment (the builder's attr), else the host's.
set -eu
dir=$1
elfdump=${elfdump:-/usr/bin/elfdump}
elves=0
bad=0
while read -r f; do
  [ "$(od -An -tx1 -N4 "$f" 2>/dev/null | tr -d ' \n')" = 7f454c46 ] || continue
  elves=$((elves + 1))
  # An elfdump -d tag line is "[i] TAG value name"; a NEEDED whose string is gone has no name field.
  marks=$("$elfdump" -d "$f" 2>/dev/null |
    awk '$2 == "RUNPATH" || $2 == "RPATH" || ($2 == "NEEDED" && NF < 4) { print $2 }' | sort -u | tr '\n' ' ')
  [ -z "$marks" ] && continue
  echo "kernel-dyn-check: ${f#"$dir"/}: $marks" >&2
  bad=$((bad + 1))
done < <(find "$dir" -type f)
# A tree with no ELF in it means the wrong directory, not a clean kernel.
[ "$elves" -gt 0 ] || { echo "kernel-dyn-check: FAIL: no ELF object under $dir" >&2; exit 1; }
[ "$bad" -eq 0 ] || { echo "kernel-dyn-check: FAIL: $bad of $elves ELF objects under $dir carry a RUNPATH/RPATH or an empty NEEDED" >&2; exit 1; }
echo "kernel-dyn-check: OK: $elves ELF objects under $dir, none with a RUNPATH/RPATH or an empty NEEDED" >&2
