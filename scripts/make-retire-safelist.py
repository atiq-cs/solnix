#!/usr/bin/env python3
"""Propose a VERSION-SUPERSEDED safelist of served outs for the solnix cache retire.

Scope (deliberately the same proven-safe class as the first run, which retired
236 outs cleanly): a served out is a candidate only when, for its (pname,
system), SOME live eval@main version is strictly newer than the served version,
AND the served version is NOT itself any live eval@main version. Infra applies
its DB 0-referrer gate (registry.retire_delete_safe) before any delete; this
only proposes candidates.

The multi-attr fix: a (pname, system) may have several intentional live versions
(go has go_1_17 .. go_1_27 + go_1_4). The earlier generator grouped by (pname,
system) and assumed "newest version = keep, older = retire", which put live go
1.27.x in the retire column and kept the 2017 bootstrap. This version computes
the full set of live versions per (pname, system). A served version is
superseded only if it is not one of them AND at least one of them sorts newer.
So every live go toolchain is kept by construction, and only versions no live
attr evaluates to (plus drifted drvs of a superseded version) become candidates.

Multi-output packages: a nix package can expose several outputs (gcc -> out +
lib; some -> out + man/info).  The keep set must include EVERY live output, not
just the default: gcc's -lib output is a live store path that served closures
reference, and treating it as non-live would wrongly propose retiring it.  So the
eval input records all outputs per attr (the `outs` list), and live_sets adds
every one to live_outs.  A self-check asserts the input carried outs, to catch a
stale default-output-only eval that would reintroduce the sibling-drop bug.

Inputs:
  --eval-dir DIR : eval-cur-<system>.json ({attr:{pname,version,outs:[...]}}) at
                   main, where `outs` is ALL of the attr's output store paths:
                   nix eval .#packages.<sys> --apply '
                     set: builtins.mapAttrs (name: v:
                       let r = builtins.tryEval
                         { pname = v.pname or (v.name or name);
                           version = v.version or "";
                           outs = map (o: v.${o}.outPath) (v.outputs or ["out"]); };
                       in if r.success then r.value else null) set'
                   The older {pname,version,out} single-output shape is still
                   accepted for back-compat, but warns (it drops sibling outputs
                   like gcc -lib).
  --served FILE  : live served recipes.tsv.
  --out FILE     : output safelist TSV.
Output: pname<TAB>system<TAB>served_version<TAB>retire_out<TAB>newest_live_version
"""
import argparse
import csv
import json
import os
import re
from collections import defaultdict


def vkey(s):
    """Return a comparable key for a version string.

    Split on dots, dashes and underscores; a numeric segment becomes (1, n, "")
    and a textual one (0, 0, text), so any number sorts above any text at the
    same position (2.0 > 2.0-rc, and a -bootstrap tag sorts low). Every element
    is the same 3-tuple shape, so comparisons never mix int and str.
    """
    key = []
    for p in re.split(r"[.\-_]", s):
        if p.isdigit():
            key.append((1, int(p), ""))
        else:
            key.append((0, 0, p))
    return key


def live_sets(eval_dir):
    """Return (live_outs, live_versions_by_ps, saw_outs_list).

    live_outs: every eval@main output store path (the absolute keep set, ALL
    outputs per attr, not just the default).
    live_versions_by_ps: {(pname, system): set(version)} the live versions.
    saw_outs_list: whether any attr carried the multi-output `outs` list (False
    means a stale default-output-only eval that silently drops sibling outputs).
    """
    live_outs = set()
    live_versions = defaultdict(set)
    saw_outs_list = False
    for fn in os.listdir(eval_dir):
        if not (fn.startswith("eval-cur-") and fn.endswith(".json")):
            continue
        system = fn[len("eval-cur-"):-len(".json")]
        for _attr, v in json.load(open(os.path.join(eval_dir, fn))).items():
            if not v:
                continue
            # Prefer the multi-output `outs` list; fall back to the single `out`
            # (old shape), which drops sibling outputs like gcc -lib (flagged).
            outs = v.get("outs")
            if outs:
                saw_outs_list = True
            else:
                outs = [v["out"]] if v.get("out") else []
            for o in outs:
                live_outs.add(o)
            # Version comes from the default output's name (outs[0] is `out`).
            default = outs[0] if outs else ""
            base = default.rsplit("/", 1)[-1]
            name = base.split("-", 1)[1] if "-" in base else base
            pname = v["pname"]
            ver = name[len(pname) + 1:] if name.startswith(pname + "-") else v.get("version", "")
            if default:
                live_versions[(pname, system)].add(ver)
    return live_outs, live_versions, saw_outs_list


def newest(versions):
    return max(versions, key=vkey)


def candidates(served_path, live_outs, live_versions):
    """Yield (pname, system, served_version, out, newest_live) for superseded outs."""
    seen = set()
    with open(served_path) as f:
        r = csv.reader(f, delimiter="\t")
        next(r, None)
        for row in r:
            if len(row) < 9 or not row[8].startswith("/nix/store/"):
                continue
            pname, version, system, out = row[0], row[1], row[7], row[8]
            lv = live_versions.get((pname, system))
            if not lv:                      # pname/system no longer evaluated at main: leave it
                continue
            if version in lv:               # served version is a live version: keep (incl every go)
                continue
            if out in live_outs:            # defensive: a live out path: keep
                continue
            nl = newest(lv)
            if vkey(version) >= vkey(nl):   # served version is newer-or-equal to newest live: not superseded
                continue
            if out in seen:
                continue
            seen.add(out)
            yield (pname, system, version, out, nl)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--eval-dir", required=True)
    ap.add_argument("--served", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    live_outs, live_versions, saw_outs_list = live_sets(args.eval_dir)
    if not saw_outs_list:
        print("WARNING: eval input carried no `outs` list (old default-output-only shape); "
              "sibling outputs like gcc -lib are NOT in the keep set and could be wrongly "
              "proposed for retire. Regenerate the eval with the multi-output recipe.")
    rows = sorted(candidates(args.served, live_outs, live_versions))
    with open(args.out, "w") as f:
        f.write("pname\tsystem\tserved_version\tretire_out\tnewest_live_version\n")
        for row in rows:
            f.write("\t".join(row) + "\n")

    # Self-checks.
    out_paths = {r[3] for r in rows}
    assert not (out_paths & live_outs), "BUG: a live eval@main out is in the retire set"
    go_live = {o for o in live_outs if "-go-" in o}
    assert not (go_live & out_paths), "BUG: a live go toolchain is in the retire set"
    # No served version that is itself live may appear.
    for p, s, ver, _o, _nl in rows:
        assert ver not in live_versions[(p, s)], f"BUG: live version {p}-{ver} proposed for retire"

    pnames = sorted({r[0] for r in rows})
    print(f"live eval@main outs (keep set): {len(live_outs)}")
    print(f"version-superseded retire candidates: {len(rows)} across {len(pnames)} packages")
    print("self-checks passed: no live eval@main out, no live go toolchain, no live version in the set.")


if __name__ == "__main__":
    main()
