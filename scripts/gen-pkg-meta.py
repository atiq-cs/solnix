#!/usr/bin/env python3
# gen-pkg-meta.py: (re)generate pkgs/illumos/meta/packages.json and licenses.json, the package metadata
# (meta.description, homepage, license, mainProgram) that pkgs/illumos/meta/default.nix attaches to every
# solnix package by pname.
#
# Where each field comes from:
#   - A solnix pname with a nixpkgs counterpart takes the counterpart's description, homepage and license
#     (lib.licenses.<shortName>, by name).  A counterpart is a nixpkgs attribute whose pname (or attr name)
#     equals ours AND whose source is the same project: the two src URLs share a repo or tarball basename,
#     or the versions are equal.  A name match alone is not enough (solnix's mako is the Python template
#     library, nixpkgs' top-level mako the Wayland notifier), so unverified matches are left out unless
#     APPROVED below names them.
#   - A pname with no counterpart takes the "# <pname> (<SPDX>): <text>" comment above its recipe, the
#     convention the cli/ recipe files use, when there is one.
#   - mainProgram is set only where a real bin/ listing of the package's output shows the program: the
#     counterpart's mainProgram when bin/ has it, else the pname, else the only program in bin/.  The
#     listings come from nix-store --export banks of built outputs (--bins, made by --list-bins), plus the
#     cargo builder's `bins` attribute.
# pkgs/illumos/meta/hand.nix overrides any field by hand; it is read at evaluation time, not here.
#
# Inputs (each a file, so a run is repeatable; the commands that make them):
#   --np-meta   nix-env -f <nixpkgs> -qaP --json --meta --system-filter x86_64-linux
#                 --arg config '{ allowAliases = false; allowUnfree = true; }'
#               where <nixpkgs> is the flake's pinned nixpkgs (solnix-pkgs.inputs.nixpkgs).
#   --np-extra  JSON {pname: {attr, pname, version, url, meta}} for counterparts the nix-env walk does not
#               reach (gst_all_1.*, python313Packages.*, nerd-fonts.*, lua54Packages.*), by direct eval.
#   --np-src    TSV attr<TAB>src url for the candidate nixpkgs attrs (nix eval of <attr>.src.urls).
#   --solnix    TSV attr<TAB>pname<TAB>version<TAB>src url<TAB>cargo bins, one per packages.<system>
#               attribute, for each of x86_64-, aarch64- and sparcv9-solaris (repeatable).
#   --bins      TSV store path<TAB>space-separated bin/ and sbin/ entries ("name@" = a symlink), from
#               --list-bins over export banks, or `nix store ls --store https://cache.solnix.io <out>/bin`
#               for served outputs that are not banked (repeatable).
#   --rows      recipes.tsv-shaped files (pname ... out debug) that map a banked store path to its pname.
#   --np-licenses  JSON of nixpkgs lib.licenses (the attrsets only), copied to licenses.json.
import argparse
import collections
import json
import os
import re
import struct
import subprocess
import sys
import urllib.parse

# Name matches the source check cannot confirm (a renamed repo, a mirror URL, an older nixpkgs version of
# the same project), checked by hand against both recipes.
APPROVED = {
    "bash-language-server",
    "butane",
    "cacert",
    "chromium",
    "clang-tools",
    "cmake",
    "cosmic-ext-calculator",
    "dav1d",
    "dns-root-data",
    "docker",
    "docker-client",
    "fastfetch",
    "ffmpeg",
    "firefox",
    "firefox-esr",
    "gh-review-conductor",
    "gnulib",
    "gopls",
    "graphene",
    "gst-libav",
    "gst-plugins-bad",
    "gst-plugins-base",
    "gst-plugins-good",
    "gstreamer",
    "home-manager",
    "hyphen",
    "iperf3",
    "libadwaita",
    "libidn2",
    "libsieve",
    "libsodium",
    "libtiff",
    "libuecc",
    "libuv",
    "libxkbcommon",
    "libxml2",
    "lmdb",
    "lua5_4",
    "luarocks",
    "m4",
    "markdownlint-cli",
    "markupsafe",
    "mesa",
    "micro-httpd",
    "neovim",
    "nerd-fonts-fira-code",
    "nerd-fonts-sauce-code-pro",
    "nerd-fonts-symbols-only",
    "nerd-fonts-ubuntu-mono",
    "nv-codec-headers",
    "packaging",
    "postgresql",
    "prettier",
    "pyright",
    "rtptools",
    "smartmontools",
    "sqlite",
    "talkfilters",
    "tea",
    "typescript-language-server",
    "tzdata",
    "ungoogled-chromium",
    "unifont",
    "updfparser",
    "vendir",
    "wayland",
    "wayland-protocols",
    "wbox",
    "xmlstarlet",
    "yadm",
    "yaml-language-server",
    "basez",
    "chafa",
    "gn",
    "gmp6",
    "sof-firmware",
}
# solnix pnames whose nixpkgs counterpart has another name: the same project, checked by hand against both
# recipes, so these need no source or version check.
ALIASES = {
    "git-delta": "delta",
    "bdwgc": "boehmgc",
    "cbindgen": "rust-cbindgen",
    "yq": "yq-go",
    "mako": "python313Packages.mako",
    "cosmic-workspaces": "cosmic-workspaces-epoch",
    "bzip2-bin": "bzip2",
    "harfbuzz-full": "harfbuzzFull",
    "hunspell-dict-en-us": "hunspellDicts.en_US",
    "rust": "rustc-unwrapped",
    "top-htop": "htop",
    "mesa-nvk": "mesa",
    "cosmic-term-wgpu": "cosmic-term",
    "boost-context": "boost",
}


def strip_version(name):
    m = re.match(r"^(.*?)-([0-9][^-]*)(-.*)?$", name)
    return m.group(1) if m else name


def src_keys(url):
    """Project keys of a source URL: the repo name, the crate name, or the tarball basename."""
    if not url or url in ("-", "ERR"):
        return set()
    u = urllib.parse.unquote(url.lower()).replace("codeload.github.com", "github.com")
    keys = set()
    m = re.search(
        r"(github\.com|gitlab\.[a-z.]+|codeberg\.org|git\.sr\.ht|salsa\.debian\.org)/"
        r"(?:api/v4/projects/)?([^/?]+)/([^/?]+)",
        u,
    )
    if m:
        keys.add(("repo", m.group(3).removesuffix(".git").removeprefix("~")))
    m = re.search(r"projects/([^/]+)/([^/?]+)/repository", u)
    if m:
        keys.add(("repo", m.group(2)))
    m = re.search(r"crates/([^/]+)", u)
    if m:
        keys.add(("repo", m.group(1)))
    b = u.rstrip("/").rsplit("/", 1)[-1]
    b = re.sub(r"\.(tar\.\w+|tgz|zip|gz|xz|bz2)$", "", b)
    b = re.sub(r"[-_.]?(v|r|rel|release)?[-_.]?[0-9][0-9a-z._-]*$", "", b)
    if b and not re.fullmatch(r"[0-9a-f]{20,}|archive|download|refs|tags|v|", b):
        keys.add(("base", b.replace("_", "-")))
    return keys


def load_solnix(paths):
    """pname -> {versions, url, bins} over every packages.<system> listing."""
    sol = {}
    for path in paths:
        for line in open(path):
            f = line.rstrip("\n").split("\t")
            if len(f) < 5 or f[1] in ("-", ""):
                continue
            e = sol.setdefault(f[1], {"versions": set(), "url": "-", "bins": set()})
            if f[2] != "-":
                e["versions"].add(f[2])
            if e["url"] == "-" and f[3] != "-":
                e["url"] = f[3]
            if f[4] != "-":
                e["bins"].update(f[4].split())
    return sol


def load_bins(bins_paths, rows_paths):
    """pname -> set of bin/ entries, from banked outputs (a symlink's name counts as a program)."""
    pname_of = {}
    for path in rows_paths:
        for line in open(path):
            f = line.rstrip("\n").split("\t")
            if f[0] != "pname" and len(f) > 8:
                pname_of[f[8]] = f[0]
    bins = collections.defaultdict(set)
    for path in bins_paths:
        for line in open(path):
            sp, _, entries = line.rstrip("\n").partition("\t")
            if sp in pname_of:
                bins[pname_of[sp]].update(x.rstrip("@") for x in entries.split() if not x.startswith("."))
    return bins


def recipe_comments(root):
    """pname -> (spdx, text) from "# <pname> (<SPDX>): <text>" comments in pkgs/illumos."""
    out = {}
    pat = re.compile(r"^\s*# ([A-Za-z0-9_.+-]+) \(([A-Za-z0-9.+ -]+)\): (.+)$")
    for d, _, files in os.walk(os.path.join(root, "pkgs/illumos")):
        if "seed-main" in d:
            continue
        for fn in sorted(files):
            if fn.endswith(".nix"):
                for line in open(os.path.join(d, fn), errors="replace"):
                    m = pat.match(line)
                    if m and m.group(1) not in out:
                        out[m.group(1)] = (m.group(2), m.group(3))
    return out


def comment_description(text):
    """The first clause of a recipe comment, as a description: "the X tool, as nixpkgs" -> "The X tool"."""
    t = re.split(r"\.(\s|$)|;|, as nixpkgs| \(nixpkgs| \(as nixpkgs", text)[0].strip()
    return t[:1].upper() + t[1:] if t else None


def license_names(lic, by_short):
    """A nixpkgs meta.license (attrset or list) as lib.licenses shortNames, or the attrset if not one."""
    if isinstance(lic, list):
        return [license_names(x, by_short) for x in lic]
    if isinstance(lic, dict) and lic.get("shortName") in by_short:
        return lic["shortName"]
    return lic


def build_index(np_meta):
    top_pname = collections.defaultdict(list)
    any_pname = collections.defaultdict(list)
    top_name = collections.defaultdict(list)
    for attr, v in np_meta.items():
        p = v.get("pname")
        if p:
            any_pname[p].append(attr)
            if "." not in attr:
                top_pname[p].append(attr)
        if "." not in attr:
            top_name[strip_version(v.get("name", ""))].append(attr)
    return top_pname, any_pname, top_name


def counterpart(p, e, np_meta, np_src, index, extra):
    """The verified nixpkgs counterpart of solnix pname p, as (attr, record), or None."""
    top_pname, any_pname, top_name = index
    cands = []
    if p.startswith("python3.13-"):
        cands += [a for a in any_pname.get(p[len("python3.13-") :], []) if a.startswith("python313Packages.")]
    cands += top_pname.get(p, []) + ([p] if p in np_meta else []) + top_name.get(p, [])
    if ALIASES.get(p) in np_meta:
        cands.append(ALIASES[p])
    good = []
    for a in dict.fromkeys(cands):
        v = np_meta[a]
        same_ver = (v.get("version") or "") in e["versions"]
        same_src = bool(src_keys(e["url"]) & src_keys(np_src.get(a)))
        if same_ver or same_src or a == ALIASES.get(p):
            # the closest version wins among same-source candidates (python313 over python311 for 3.13.18)
            near = max(
                (len(os.path.commonprefix([v.get("version") or "", x])) for x in e["versions"]), default=0
            )
            good.append((not same_ver, v.get("pname") != p, -near, a != p, len(a), a))
    if good:
        a = min(good)[-1]
        return a, np_meta[a]
    x = extra.get(p)
    if x and (
        p in APPROVED
        or (x.get("version") or "") in e["versions"]
        or src_keys(e["url"]) & src_keys(x.get("url"))
    ):
        return x["attr"], {"meta": x.get("meta") or {}, "version": x.get("version")}
    return None


def main_program(p, np_mp, bins):
    """The program `nix run` should start: nixpkgs' choice, the pname, or the only program, if bin/ has it."""
    for cand in (np_mp, p):
        if cand and cand in bins:
            return cand
    return next(iter(bins)) if len(bins) == 1 else None


def generate(args):
    np_meta = json.load(open(args.np_meta))
    extra = {k: v for k, v in json.load(open(args.np_extra)).items() if v}
    np_src = dict(line.rstrip("\n").split("\t", 1) for line in open(args.np_src) if "\t" in line)
    licenses = json.load(open(args.np_licenses))
    sol = load_solnix(args.solnix)
    banked = load_bins(args.bins, args.rows)
    comments = recipe_comments(args.root)
    index = build_index(np_meta)
    spdx = {v["spdxId"]: k for k, v in licenses.items() if v.get("spdxId")}
    table, stats = {}, collections.Counter()
    for p, e in sorted(sol.items()):
        bins = banked.get(p, set()) | e["bins"]
        cp = counterpart(p, e, np_meta, np_src, index, extra)
        m = {}
        np_mp = None
        if cp:
            nm = cp[1]["meta"]
            stats["nixpkgs"] += 1
            for k in ("description", "homepage"):
                if nm.get(k):
                    m[k] = nm[k]
            # nixpkgs interpolates its own version into some descriptions ("GNU Compiler Collection, version
            # 15.3.0"); solnix's version can differ (aarch64's gcc is 14.3.0), so drop that phrase.
            nv = cp[1].get("version")
            if m.get("description") and nv:
                m["description"] = re.sub(
                    r"(,| -)?( major)? version " + re.escape(nv) + r"\b", "", m["description"]
                )
            if nm.get("license"):
                m["license"] = license_names(nm["license"], licenses)
            np_mp = nm.get("mainProgram")
        elif p in comments:
            stats["comment"] += 1
            lic, text = comments[p]
            d = comment_description(text)
            if d:
                m["description"] = d
            if lic in spdx:
                m["license"] = spdx[lic]
        mp = main_program(p, np_mp, bins)
        if mp:
            m["mainProgram"] = mp
            stats["mainProgram"] += 1
            stats["mainProgram!=pname"] += mp != p
        if m:
            table[p] = m
    return table, licenses, stats


def list_bins(files):
    """--list-bins: print store path<TAB>bin entries for each path in zstd nix-store --export streams."""
    for fn in files:
        proc = subprocess.Popen(["zstd", "-dcq", fn], stdout=subprocess.PIPE)
        r = proc.stdout

        def raw(n):
            b = r.read(n)
            if len(b) != n:
                raise EOFError(fn)
            return b

        def u64():
            return struct.unpack("<Q", raw(8))[0]

        def s():
            n = u64()
            b = raw(n)
            raw((8 - n % 8) % 8)
            return b.decode("utf-8", "replace")

        def node(path, acc):
            assert s() == "(" and s() == "type"
            t = s()
            if t == "regular":
                k = s()
                if k == "executable":
                    s()
                    k = s()
                n = u64()
                raw(n + (8 - n % 8) % 8)
                assert s() == ")"
                return "f"
            if t == "symlink":
                s()
                s()
                assert s() == ")"
                return "l"
            while (k := s()) != ")":
                assert k == "entry" and s() == "(" and s() == "name"
                name = s()
                assert s() == "node"
                kind = node(path + [name], acc)
                assert s() == ")"
                if len(path) == 1 and path[0] in ("bin", "sbin"):
                    acc.append(name + ("@" if kind == "l" else ""))
            return "d"

        while u64() == 1:
            assert s() == "nix-archive-1"
            acc = []
            node([], acc)
            assert u64() == 0x4558494E
            sp = s()
            for _ in range(u64()):
                s()
            s()
            u64()
            print(sp + "\t" + " ".join(sorted(acc)), flush=True)
        r.close()
        proc.wait()


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--list-bins", nargs="+", metavar="EXPORT.zst")
    ap.add_argument("--root", default=os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
    for a in ("np-meta", "np-extra", "np-src", "np-licenses"):
        ap.add_argument("--" + a)
    ap.add_argument("--bins", action="append", default=[])
    ap.add_argument("--solnix", action="append", default=[])
    ap.add_argument("--rows", action="append", default=[])
    args = ap.parse_args()
    if args.list_bins:
        list_bins(args.list_bins)
        return
    table, licenses, stats = generate(args)
    out = os.path.join(args.root, "pkgs/illumos/meta")
    with open(os.path.join(out, "packages.json"), "w") as f:
        json.dump(table, f, indent=0, sort_keys=True, ensure_ascii=False)
        f.write("\n")
    with open(os.path.join(out, "licenses.json"), "w") as f:
        json.dump(licenses, f, indent=0, sort_keys=True, ensure_ascii=False)
        f.write("\n")
    print(dict(stats), "entries", len(table), file=sys.stderr)


if __name__ == "__main__":
    main()
