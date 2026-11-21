#!/usr/bin/env python3
"""Rewrite FreeBSD's www/chromium patch set into the base of chromium's illumos arm.

Usage: solaris-arm.py <freebsd files/ dir> <out dir> [--report]
       solaris-arm.py --selftest

FreeBSD's port adds the BSDs beside Linux in two forms: C++ `BUILDFLAG(IS_BSD)` and GN `is_bsd`.  Nearly all of those
sites are generic POSIX (illumos needs the same branch), so each one *added* by a patch is widened to take Solaris
too: `BUILDFLAG(IS_BSD)` becomes `BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)` (PartitionAlloc's PA_BUILDFLAG
likewise), and `is_bsd` becomes `is_bsd || is_solaris`, parenthesised where the surrounding operators need it.
IS_SOLARIS is upstream's own flag (build/build_config.h maps __sun to it), so illumos gets an honest flag of its own
and never claims to be a BSD.

Only `+` lines change, and each stays one line, so every hunk's line counts still hold and the output patches apply
to the same tree FreeBSD's do.  Flags naming one BSD (IS_FREEBSD, is_openbsd, __FreeBSD__, ...) are left alone:
those sites use that BSD's own kernel API, and the illumos code for them is written by hand (solaris/cxxarm.py).
The GN definition of is_bsd itself is not widened either: BUILDCONFIG.gn's solaris arm is hand-written.

A FreeBSD port bump regenerates the base with this script; --report lists, per patch, the sites it widened, so a
reviewer can read the mechanical part as a table instead of 1,300 diffs.
"""

import os
import re
import sys

# A flag site: the C++ macro call (BUILDFLAG, or PartitionAlloc's own PA_BUILDFLAG, kept as the site wrote it) or the
# bare GN identifier.  \b keeps is_bsd from matching inside is_bsd_foo.
CXX = re.compile(r"\b((?:PA_)?BUILDFLAG)\(IS_BSD\)")
GN = re.compile(r"\bis_bsd\b")
# The GN definition (`is_bsd = ...`) and mojom feature names (`"is_bsd"`) are not uses of the flag.
GN_SKIP = re.compile(r"^\s*is_bsd\s*=|\"is_bsd\"")


def needs_parens(line, start, end):
    """Say whether `X || Y` put in place of line[start:end] must be parenthesised to keep its meaning.

    Note that `||` binds loosest of the operators these lines use (!, &&, ||, ==), so the bare form is right only when
    the neighbours on both sides are `||`, an opening/closing parenthesis, or the edge of the expression.
    """
    before = line[:start].rstrip()
    after = line[end:].lstrip()
    left_ok = (
        before == ""
        or before.endswith("(")
        or before.endswith("||")
        or re.search(r"#\s*(el)?if$", before) is not None
        or re.search(r"\b(if|elif)\s*\($", before) is not None
        or before.endswith("=")
        and not before.endswith("==")
        and not before.endswith("!=")
    )
    right_ok = (
        after == ""
        or after.startswith(")")
        or after.startswith("||")
        or after.startswith("//")
        or after.startswith("{")
        or after.startswith("\\")
    )
    return not (left_ok and right_ok)


def widen(line, pattern, extra):
    """Return line with every pattern match widened by `|| extra`, and the number of sites widened.

    extra may name the match's first group as {0} (the macro the site used).
    """
    out = []
    pos = 0
    count = 0
    for m in pattern.finditer(line):
        out.append(line[pos : m.start()])
        repl = m.group(0) + " || " + extra.format(*m.groups())
        if needs_parens(line, m.start(), m.end()):
            repl = "(" + repl + ")"
        out.append(repl)
        pos = m.end()
        count += 1
    out.append(line[pos:])
    return "".join(out), count


def rewrite_patch(text, is_gn):
    """Rewrite one patch file's text; return (new text, number of sites widened)."""
    lines = text.split("\n")
    total = 0
    for i, line in enumerate(lines):
        # Added lines only; "+++ " is the file header.
        if not line.startswith("+") or line.startswith("+++ "):
            continue
        body = line[1:]
        body, n = widen(body, CXX, "{0}(IS_SOLARIS)")
        total += n
        if is_gn and not GN_SKIP.search(body):
            body, n = widen(body, GN, "is_solaris")
            total += n
        lines[i] = "+" + body
    return "\n".join(lines), total


def target_of(text):
    """The path a patch modifies, from its +++ header (FreeBSD's patches are -p0)."""
    for line in text.split("\n"):
        if line.startswith("+++ "):
            return line[4:].split("\t")[0].strip()
    raise ValueError("no +++ header")


# --selftest: each added line on the left must come out as the right (the last three stay unchanged).
SELFTEST_CASES = {
    "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD)":
        "#if BUILDFLAG(IS_LINUX) || BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)",
    "#if BUILDFLAG(IS_BSD)": "#if BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)",
    "#if !BUILDFLAG(IS_BSD)": "#if !(BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS))",
    "#if BUILDFLAG(IS_LINUX) && !BUILDFLAG(IS_BSD)":
        "#if BUILDFLAG(IS_LINUX) && !(BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS))",
    "#if (BUILDFLAG(IS_BSD))": "#if (BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS))",
    "    BUILDFLAG(IS_BSD)": "    BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)",
    "#elif BUILDFLAG(IS_BSD) && X": "#elif (BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS)) && X",
    "  if (is_linux || is_bsd) {": "  if (is_linux || is_bsd || is_solaris) {",
    "  if (!is_bsd) {": "  if (!(is_bsd || is_solaris)) {",
    "  foo = is_clang && !is_bsd": "  foo = is_clang && !(is_bsd || is_solaris)",
    "  x = is_bsd": "  x = is_bsd || is_solaris",
    'is_bsd = current_os == "openbsd"': 'is_bsd = current_os == "openbsd"',
    '  enabled_features += [ "is_bsd" ]': '  enabled_features += [ "is_bsd" ]',
    "  is_bsd_thing = 1": "  is_bsd_thing = 1",
    "    BUILDFLAG(IS_BSD) || \\": "    BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS) || \\",
    "#if BUILDFLAG(IS_BSD) // c": "#if BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS) // c",
    "  return BUILDFLAG(IS_BSD);": "  return (BUILDFLAG(IS_BSD) || BUILDFLAG(IS_SOLARIS));",
}


def selftest():
    """Check the rewrite on the operator contexts the patch set uses; return the number of failures."""
    bad = 0
    for given, want in SELFTEST_CASES.items():
        got = rewrite_patch("+" + given, True)[0][1:]
        if got != want:
            print(f"selftest: {given!r} -> {got!r}, want {want!r}", file=sys.stderr)
            bad += 1
    # Context and removed lines stay as FreeBSD wrote them, and only GN files get the GN rule.
    got, n = rewrite_patch("--- a\n+++ b/x.cc\n BUILDFLAG(IS_BSD)\n-BUILDFLAG(IS_BSD)\n+BUILDFLAG(IS_BSD)", False)
    bad += n != 1 or got.split("\n")[2] != " BUILDFLAG(IS_BSD)"
    bad += rewrite_patch("+bool is_bsd = true;", False)[1] != 0
    pa = rewrite_patch("+#if PA_BUILDFLAG(IS_APPLE) || PA_BUILDFLAG(IS_BSD)", False)[0]
    bad += pa != "+#if PA_BUILDFLAG(IS_APPLE) || PA_BUILDFLAG(IS_BSD) || PA_BUILDFLAG(IS_SOLARIS)"
    print(f"selftest: {'FAIL' if bad else 'PASS'}", file=sys.stderr)
    return bad


def main(argv):
    if argv[1:] == ["--selftest"]:
        return 1 if selftest() else 0
    if len(argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    src, dst = argv[1], argv[2]
    report = "--report" in argv[3:]
    os.makedirs(dst, exist_ok=True)
    names = sorted(n for n in os.listdir(src) if n.startswith("patch-"))
    if not names:
        print(f"FATAL: no patch-* files in {src}", file=sys.stderr)
        return 1
    widened_files = 0
    widened_sites = 0
    for name in names:
        with open(os.path.join(src, name), encoding="utf-8", errors="surrogateescape") as f:
            text = f.read()
        target = target_of(text)
        is_gn = target.endswith((".gn", ".gni"))
        new, n = rewrite_patch(text, is_gn)
        with open(os.path.join(dst, name), "w", encoding="utf-8", errors="surrogateescape") as f:
            f.write(new)
        if n:
            widened_files += 1
            widened_sites += n
            if report:
                print(f"{n}\t{target}")
    print(f"solaris-arm: {len(names)} patches, {widened_sites} sites widened in {widened_files}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
