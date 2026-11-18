#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""classify-unresolved.py -- group the gate's unresolved symbols by where they would come from.

usage: classify-unresolved.py NOUVEAU_DIR UNRESOLVED_TXT FAIL_TXT

For each unresolved symbol, look for its definition in the nouveau sources (a function name at the start
of a line followed by '(', or a global initialised at file scope).  A symbol defined in a file that
failed to compile is INTERNAL: it resolves once that file compiles (N1b).  A symbol defined nowhere in
nouveau is EXTERNAL: an OS interface the illumos side must supply (N1c).  EXTERNAL symbols are then
grouped by name prefix into the Linux subsystem they belong to.  Prints a report on stdout.
"""
import pathlib
import re
import sys

# Linux subsystem groups for EXTERNAL symbols, first match wins.
GROUPS = [
    ("pci", r"^(pci_|pcie_|nouveau_to_pci_dev$)"),
    ("i2c", r"^i2c_"),
    ("acpi", r"^(acpi_|ACPI)"),
    ("maple tree (VM_BIND regions)", r"^(mas_|mt_|mtree_)"),
    ("clocks/regulators", r"^(clk_|regulator_)"),
    ("power", r"^(orderly_poweroff|pm_)"),
    ("io mapping", r"^(ioremap|iounmap|io_mapping_)"),
]


def definitions(root):
    """Map symbol -> set of .c files (relative) that define it."""
    # A definition starts a line: either the name itself (nouveau's usual style, return type on the line
    # above) or a return type and the name on one line, and is not a prototype (no ';' before '{').
    func = re.compile(r"^(?:[A-Za-z_][\w \t*]*[\s*])?([A-Za-z_]\w*)\([^;{]*\)\s*\{", re.M)
    data = re.compile(r"^(?:static\s+)?(?:const\s+)?(?:struct\s+\w+|\w+)\s+\**\s*([A-Za-z_]\w*)(?:\[\])?\s*=",
                      re.M)
    defs = {}
    for path in root.rglob("*.c"):
        text = path.read_text(errors="replace")
        rel = str(path.relative_to(root))
        for m in func.finditer(text):
            defs.setdefault(m.group(1), set()).add(rel)
        for m in data.finditer(text):
            defs.setdefault(m.group(1), set()).add(rel)
    return defs


def main():
    root = pathlib.Path(sys.argv[1])
    unresolved = pathlib.Path(sys.argv[2]).read_text().split()
    failed = set(pathlib.Path(sys.argv[3]).read_text().split())
    defs = definitions(root)
    internal = {}
    external = []
    for sym in unresolved:
        where = defs.get(sym, set())
        in_failed = sorted(where & failed)
        if in_failed:
            internal.setdefault(in_failed[0], []).append(sym)
        elif where:
            # Defined in a file that compiled: should not be unresolved.  Report it.
            internal.setdefault("(compiled file?) " + sorted(where)[0], []).append(sym)
        else:
            external.append(sym)
    print(f"unresolved {len(unresolved)}: internal {sum(map(len, internal.values()))} "
          f"(defined in {len(internal)} nouveau files that do not compile yet), external {len(external)}")
    print()
    print("EXTERNAL (OS interfaces illumos must supply), by subsystem:")
    grouped = {}
    for sym in external:
        name = next((g for g, rx in GROUPS if re.search(rx, sym)), "other")
        grouped.setdefault(name, []).append(sym)
    for name, syms in sorted(grouped.items(), key=lambda kv: -len(kv[1])):
        print(f"  {name} ({len(syms)}): {' '.join(sorted(syms))}")
    print()
    print("INTERNAL, by the failing file that defines them:")
    for f, syms in sorted(internal.items(), key=lambda kv: -len(kv[1])):
        print(f"  {f} ({len(syms)}): {' '.join(sorted(syms))}")


if __name__ == "__main__":
    main()
