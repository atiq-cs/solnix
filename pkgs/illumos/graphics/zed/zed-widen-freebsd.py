#!/usr/bin/env python3
"""zed-widen-freebsd.py <srctree> -- widen Zed's own source so illumos (and solaris) join every
cfg gate where Zed already pairs linux with freebsd.

Zed treats freebsd as its tier-2 unix-desktop companion to linux: across the workspace it writes
`any(target_os = "linux", target_os = "freebsd")` (and the negated `not(any(...))` form) to mean
"a unix desktop that is not macos/windows".  gpui_platform's gpui_linux dependency and its
current_platform()/linux() constructors are gated exactly this way, so on illumos -- which matches
neither linux nor freebsd -- no platform compiles at all.  illumos runs the same Wayland + Mesa +
POSIX stack as freebsd here, so it belongs on the same side of every such gate.

The rewrite is a single literal-substring replace of
    target_os = "linux", target_os = "freebsd"
to
    target_os = "linux", target_os = "freebsd", target_os = "illumos", target_os = "solaris"
which is correct in BOTH polarities: inside a positive `any(...)` illumos joins the unix-desktop
path; inside a `not(any(...))` illumos joins the exclusion and so stays off the non-desktop
(macos/windows stub) branch.  The trailing-variant gates (`..., target_os = "windows"` etc.) carry
the same substring and are widened too.

This is the mechanical FIRST PASS of the port.  Bare `cfg(target_os = "linux")` gates that have no
freebsd companion are left alone here: some are genuinely Linux-only (/proc, inotify, cgroups) and
each needs its own judgement as the on-illumos build surfaces it.

This edits Zed's own crates in the source tree (not vendored crates), so no .cargo-checksum.json
re-stamping is needed.  The count of rewritten occurrences is printed and asserted non-zero.
"""
import os
import sys

SRC = sys.argv[1]
OLD = 'target_os = "linux", target_os = "freebsd"'
NEW = ('target_os = "linux", target_os = "freebsd", '
       'target_os = "illumos", target_os = "solaris"')

# Expected occurrence count at the pinned Zed version (v1.25.3).  A drift here means an upstream
# bump changed the gate layout; surface it loudly rather than silently widening a different set.
EXPECT = 116

total = 0
files = 0
for root, _dirs, names in os.walk(os.path.join(SRC, "crates")):
    for name in names:
        if not (name.endswith(".rs") or name == "Cargo.toml"):
            continue
        p = os.path.join(root, name)
        s = open(p, encoding="utf-8").read()
        c = s.count(OLD)
        if c == 0:
            continue
        open(p, "w", encoding="utf-8").write(s.replace(OLD, NEW))
        total += c
        files += 1

print(f"zed-widen-freebsd: widened {total} gate(s) across {files} file(s)", file=sys.stderr)
if total == 0:
    sys.exit("FATAL: zed-widen-freebsd: no linux+freebsd gate found (upstream changed?)")
if total != EXPECT:
    sys.exit(f"FATAL: zed-widen-freebsd: widened {total} gates, expected {EXPECT} "
             f"(Zed version drift -- re-survey the cfg gates)")
