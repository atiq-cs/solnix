#!/usr/bin/bash
# ld-reloc-order.sh: builder of default.nix's ldRelocOrder.  The proto's link-editor (ldGate) carries
# scripts/patches/0011, which sorts the output relocations on the output symbol index, so one set of inputs
# gives one object whatever order ld meets each symbol in.  This checks that property once, on the ld every
# from-source build uses, with the gate's own relocs/order test inputs.
#
# sorted <object> <symtab>: the symbol relocations of every relocation section appear in non-decreasing
# symbol index order.  RELATIVE relocations (no symbol) are skipped: 0011 keeps them first.
set -eu
# derivation attributes (default.nix ldRelocOrder)
: "${out:?}" "${gate:?}" "${ld:?}" "${binutils:?}"
export PATH="$binutils/bin:/usr/bin"
mkdir -p "$out"; T=$PWD; O=$gate/opt/elf-tests/tests/relocs/order
sorted() {
  elfdump -s -N "$2" "$1" | awk '$1 ~ /^\[[0-9]+\]$/ { i = $1; gsub(/[][]/, "", i); print $NF, i }' > "$T/idx"
  elfdump -r "$1" | awk '$1 ~ /^R_/ && NF >= 5 { print $NF }' > "$T/syms"
  [ -s "$T/syms" ] || { echo "FATAL: $1 has no symbol relocations" >&2; exit 1; }
  awk 'NR == FNR { idx[$1] = $2; next } { if (!($1 in idx)) exit 2; if (idx[$1] < last) exit 1; last = idx[$1] }' \
    "$T/idx" "$T/syms"
}
for f in refs1 refs2 undefs; do as --64 "$O/$f.s" -o "$T/$f.o"; done

# Negative control: refs1.o's .rela.data names sym_delta, sym_alpha, sym_charlie, sym_alpha, an order that
# decreases in its symbol table, so the check must reject it.
if sorted "$T/refs1.o" .symtab; then echo "FATAL: negative control: unsorted refs1.o passed (the check cannot fail)" >&2; exit 1; fi

# ld must be the slice's, with the slice's libld.so.4 (its RUNPATH reaches lib/amd64 through $ORIGIN).
ldd "$ld/usr/bin/ld" | grep -q "libld.so.4 =>[[:space:]]*$ld/" || { echo "FATAL: $ld/usr/bin/ld does not map its own libld.so.4" >&2; exit 1; }
"$ld/usr/bin/ld" -G -o "$T/a.so" "$T/refs1.o" "$T/refs2.o" "$T/undefs.o"
"$ld/usr/bin/ld" -G -o "$T/b.so" "$T/undefs.o" "$T/refs1.o" "$T/refs2.o"
for s in a b; do sorted "$T/$s.so" .dynsym || { echo "FATAL: $s.so: output relocations not sorted on the symbol index (0011)" >&2; exit 1; }; done
elfdump -r "$T/a.so" > "$T/ra"; elfdump -r "$T/b.so" > "$T/rb"
cmp -s "$T/ra" "$T/rb" || { echo "FATAL: the output relocations depend on the order ld meets each symbol" >&2; exit 1; }
cp "$T/ra" "$out/relocs"
echo "=== ld 0011: both link orders give one sorted .SUNW_reloc; unsorted refs1.o rejected ===" >&2
