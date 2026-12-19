#!/usr/bin/env python3
"""make-retire-safelist.py -- propose version-superseded served outs to retire.

Generates a safelist of served-cache outs that a newer version has superseded,
as input to the infra-side DB retire (registry.retire_outs /
registry.retire_delete_safe).  This script only PROPOSES candidates; the DB
0-referrer gate decides what actually deletes, and dropping a row from the
served authority is what drains its CVEs (deleting the bytes is separate
storage reclaim).

Scope: a served out is a candidate only when, for its (pname, system), some live
eval@main version is strictly newer than the served version, AND the served
version is not itself any live eval@main version.

KEY INVARIANT (the multi-attr rule): a (pname, system) may have several
intentional live versions at once.  go is the canonical case: the flake defines
go_1_17 .. go_1_27 plus go_1_4, eight coexisting toolchain attrs that projects
pin deliberately.  A naive "newest version per pname = keep, older = retire"
heuristic deletes live toolchains (it once put live go 1.27.x in the retire
column and kept the 2017 bootstrap).  This script never reasons from a single
"newest"; it builds the FULL set of live versions per (pname, system) and
excludes every one of them.  So a package with N live versions keeps all N by
construction, and only versions no live attr evaluates to (plus drifted drvs of
a superseded version) become candidates.  The self-checks at the end fail the
run if any live eval@main out, any live go toolchain, or any live version ever
lands in the output.

Inputs:
  --eval-dir DIR : directory of eval-cur-<system>.json files, each a map
                   {attr: {pname, version, out}} from a current-main eval:
                   nix eval .#packages.<system> --apply '
                     set: builtins.mapAttrs (name: v:
                       let r = builtins.tryEval
                         { pname = v.pname or (v.name or name);
                           version = v.version or ""; out = v.outPath; };
                       in if r.success then r.value else null) set'
  --served FILE  : the live served recipes.tsv (pname, version, ..., system[8],
                   out[9], debug[10]).
  --out FILE     : output safelist TSV.
Output columns: pname<TAB>system<TAB>served_version<TAB>retire_out<TAB>newest_live_version
"""
import argparse
import csv
import json
import os
import re
from collections import defaultdict


def vkey(s):
    """Return a comparable sort key for a version string.

    Split on dots, dashes and underscores; a numeric segment becomes (1, n, "")
    and a textual one (0, 0, text), so any number sorts above any text at the
    same position (2.0 > 2.0-rc, and a -bootstrap tag sorts low).  Every element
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
    """Return (live_outs, live_versions_by_ps) from the eval-cur-*.json files.

    live_outs is every eval@main out store path (the absolute keep set).
    live_versions_by_ps maps (pname, system) to the set of versions a live attr
    evaluates to at current main.
    """
    live_outs = set()
    live_versions = defaultdict(set)
    for fn in os.listdir(eval_dir):
        if not (fn.startswith("eval-cur-") and fn.endswith(".json")):
            continue
        system = fn[len("eval-cur-"):-len(".json")]
        for _attr, v in json.load(open(os.path.join(eval_dir, fn))).items():
            if not v:
                continue
            live_outs.add(v["out"])
            base = v["out"].rsplit("/", 1)[-1]
            name = base.split("-", 1)[1] if "-" in base else base
            pname = v["pname"]
            ver = name[len(pname) + 1:] if name.startswith(pname + "-") else v.get("version", "")
            live_versions[(pname, system)].add(ver)
    return live_outs, live_versions


def newest(versions):
    """Return the version that sorts newest under vkey()."""
    return max(versions, key=vkey)


def candidates(served_path, live_outs, live_versions):
    """Yield (pname, system, served_version, out, newest_live) for superseded outs.

    An out qualifies only when its (pname, system) still evaluates at main, the
    served version is neither a live version nor newer-or-equal to the newest
    live version, and the out path is not itself a live eval@main out.
    """
    seen = set()
    with open(served_path) as f:
        r = csv.reader(f, delimiter="\t")
        next(r, None)
        for row in r:
            if len(row) < 9 or not row[8].startswith("/nix/store/"):
                continue
            pname, version, system, out = row[0], row[1], row[7], row[8]
            live = live_versions.get((pname, system))
            if not live:                    # pname/system no longer evaluated at main: leave it
                continue
            if version in live:             # served version is a live version: keep (incl every go)
                continue
            if out in live_outs:            # defensive: a live out path: keep
                continue
            if vkey(version) >= vkey(newest(live)):  # not older than the newest live: not superseded
                continue
            if out in seen:
                continue
            seen.add(out)
            yield (pname, system, version, out, newest(live))


def go_toolchain_outs(live_outs):
    """Return the live go-compiler outs (go-<ver>), excluding go-* applications.

    The retire footgun is specifically the go toolchains, so the self-check
    matches the compiler store-path shape (hash-go-<digit...>), not go-task or
    other go-named applications.
    """
    return {o for o in live_outs if re.search(r"-go-\d", o.rsplit("/", 1)[-1])}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--eval-dir", required=True)
    ap.add_argument("--served", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()

    live_outs, live_versions = live_sets(args.eval_dir)
    rows = sorted(candidates(args.served, live_outs, live_versions))
    with open(args.out, "w") as f:
        f.write("pname\tsystem\tserved_version\tretire_out\tnewest_live_version\n")
        for row in rows:
            f.write("\t".join(row) + "\n")

    # Self-checks: the invariants that make the set safe.  Fail the run loudly
    # rather than emit a safelist that could retire a live toolchain.
    out_paths = {r[3] for r in rows}
    assert not (out_paths & live_outs), "BUG: a live eval@main out is in the retire set"
    assert not (go_toolchain_outs(live_outs) & out_paths), "BUG: a live go toolchain is in the retire set"
    for pname, system, ver, _out, _nl in rows:
        assert ver not in live_versions[(pname, system)], \
            f"BUG: live version {pname}-{ver} proposed for retire"

    pnames = sorted({r[0] for r in rows})
    print(f"live eval@main outs (keep set): {len(live_outs)}")
    print(f"version-superseded retire candidates: {len(rows)} across {len(pnames)} packages")
    print("self-checks passed: no live eval@main out, no live go toolchain, no live version in the set.")


if __name__ == "__main__":
    main()
