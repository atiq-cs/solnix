#!/usr/bin/env python3
# restamp-checksum.py <crate-dir>: rewrite a vendored crate's .cargo-checksum.json so its
# "files" map lists exactly the files now present, each with its current sha256.
#
# cargo verifies every vendored crate against this manifest before building offline.  When a
# recipe REPLACES a crate's contents wholesale (here: the xcb-imdkit stub swap in
# wezterm-build.sh), the stale manifest no longer matches, so cargo refuses the crate.  The
# per-file sed re-stamp used for in-place edits (cosmic-comp-vendor-fixup.sh) cannot add or
# drop files, so this rewrites the whole map.
#
# The "package" field (the registry crate's own sha, or null for a git source) is preserved:
# cargo does not re-check it for a path/git-sourced vendored crate, and keeping it avoids
# changing the manifest's shape.
import hashlib
import json
import os
import sys

CRATE = sys.argv[1]
CKSUM = os.path.join(CRATE, ".cargo-checksum.json")

old = json.load(open(CKSUM, encoding="utf-8"))
files = {}
for root, _dirs, names in os.walk(CRATE):
    for n in names:
        p = os.path.join(root, n)
        rel = os.path.relpath(p, CRATE)
        if rel == ".cargo-checksum.json":
            continue
        with open(p, "rb") as fh:
            files[rel] = hashlib.sha256(fh.read()).hexdigest()

out = {"files": files, "package": old.get("package")}
json.dump(out, open(CKSUM, "w", encoding="utf-8"))
print("restamp-checksum %s: %d files" % (os.path.basename(CRATE), len(files)), file=sys.stderr)
