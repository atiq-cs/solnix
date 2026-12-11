#!/usr/bin/env python3
"""Assemble the openssh 10.6p2 REPLACE wave folder for ORCH to send.

bootbuilder1, 2026-12-11.  The wave replaces the openssh CVE fix plus its two
served referrers (gcr, gnome-keyring) that the land gate flagged as not-a-leaf,
each with its debug out.  NO READY is written here (ORCH sends); this produces the
folder and runs the local-structure checks.

The row facts (url/sha256/deps/flags) come from the newest served recipes.tsv rows
for each pname, except openssh's url+sha256, which move to the 10.6p2 tarball (a
version bump).  The new out/debug store paths and pathinfo come from the build host.
"""
import json
import os
import subprocess
import sys

WAVE = "/scratch/solnix/bootbuilder1/wave/openssh-cve-9ddded70"
ANCHOR = "9ddded70"  # short; the full sha is resolved below from the ref clone
BATCH = "L1"
PATHINFO = "/scratch/solnix/bootbuilder1/pathinfo.json"
NARSRC = "/scratch/solnix/solnix-bank-bootbuilder1/openssh-wave-20261211"

# Per package: the 10-column row facts.  (url, sha256) is the src FOD; for openssh
# it is the 10.6p2 tarball, for the referrers the unchanged served src.
OPENSSH_URL = "https://cdn.openbsd.org/pub/OpenBSD/OpenSSH/portable/openssh-10.6p2.tar.gz"
OPENSSH_SHA = "9ae44872090cf2f06b3cf9ff147e7f16f309671340763ed2f99248398ae29d5b"
GCR_URL = "https://download.gnome.org/sources/gcr/3.41/gcr-3.41.2.tar.xz"
GCR_SHA = "bad10f3c553a0e1854649ab59c5b2434da22ca1a54ae6138f1f53961567e1ab7"
GK_URL = "https://download.gnome.org/sources/gnome-keyring/50/gnome-keyring-50.0.tar.xz"
GK_SHA = "cbd72062c53c9702bc2c4733991ad5f051ca682882b30905a2829bcf1a8ecc7c"

MANFLAG = "has_manpages=y has_docs=n edition=unstable origin_distro=illumos"
NOMANFLAG = "has_manpages=n has_docs=n edition=unstable origin_distro=illumos"
SYS = "x86_64-solaris"

# Each entry: pname, version, url, sha, deps(main), flags(main),
#   new_out, new_debug, served_out(replaced), served_debug(replaced).
PKGS = [
    dict(pname="openssh", version="10.6p2", url=OPENSSH_URL, sha=OPENSSH_SHA,
         deps="gcc,illumos-userland,libc,openssl,zlib", flags=MANFLAG,
         new_out="/nix/store/va8kxgkcxljb31hhhw6whcixipadj2y0-openssh-10.6p2",
         new_debug="/nix/store/l7f8nc7g4h14zvvjcmgflmrfnr8b6482-openssh-10.6p2-debug",
         served_out="/nix/store/xmxrrsw50grd52inx9k6adnmrjq5n1aw-openssh-10.6p1",
         served_debug="/nix/store/ndqnjs68i7p66cz29djm2s4ygvbgmjna-openssh-10.6p1-debug"),
    dict(pname="gcr", version="3.41.2", url=GCR_URL, sha=GCR_SHA,
         deps="at-spi2-core,cairo,dbus,fontconfig,freetype,fribidi,gcc,gdk-pixbuf,"
              "glib,gnupg,gtk3,harfbuzz,illumos-userland,libc,libepoxy,libgcrypt,"
              "libgpg-error,libxkbcommon,mesa,p11-kit,pango,wayland",
         flags=NOMANFLAG,
         new_out="/nix/store/r6p6mffd89g3l1j2p2nadci8p72c2wm2-gcr-3.41.2",
         new_debug="/nix/store/kscvdsp3bgbhaxzgjmgkminjhmbfszg8-gcr-3.41.2-debug",
         served_out="/nix/store/ylmhc67als8y3bbr8s1dplclsyvfmxr5-gcr-3.41.2",
         served_debug="/nix/store/scg8q9867pw66sfhm4wd743m8zkbcg0g-gcr-3.41.2-debug"),
    dict(pname="gnome-keyring", version="50.0", url=GK_URL, sha=GK_SHA,
         deps="gcc,gcr,glib,illumos-userland,libc,libgcrypt,libgpg-error,p11-kit",
         flags=NOMANFLAG,
         new_out="/nix/store/zbawpx0m5aqw7z4hmkabv3vzdxkdswjs-gnome-keyring-50.0",
         new_debug="/nix/store/g72915q17sarjdhkavrcs0jcsfnqg920-gnome-keyring-50.0-debug",
         served_out="/nix/store/k8lyq3ns5pziv627dxwdh12qi8kvarpz-gnome-keyring-50.0",
         served_debug="/nix/store/2fmdf50ayxbz4xxqk5n2c7d59aj99yl4-gnome-keyring-50.0-debug"),
]


def row(pname, version, url, sha, deps, flags, out, debug):
    """One 10-column recipes.tsv row (tab-separated)."""
    return "\t".join([pname, version, url, sha, "autotools", deps, flags, SYS, out, debug])


def main():
    rows_dir = os.path.join(WAVE, f"rows-{BATCH}")
    nar_dir = os.path.join(WAVE, "drain", BATCH, "nar")
    os.makedirs(rows_dir, exist_ok=True)
    os.makedirs(nar_dir, exist_ok=True)

    # Resolve the full 40-hex anchor from the read-only ref clone.
    full = subprocess.check_output(
        ["git", "-C", "/scratch/w9r3/snm2", "rev-parse", ANCHOR], text=True).strip()
    assert len(full) == 40, full

    hdr = "\t".join(["pname", "version", "url", "sha256", "buildsys", "deps",
                     "flags", "system", "out", "debug"])
    rows = [hdr]
    replaces = ["\t".join(["pname", "served out (replaced)", "new out"])]
    for p in PKGS:
        # main-out row: its debug column names the debug out.
        rows.append(row(p["pname"], p["version"], p["url"], p["sha"],
                        p["deps"], p["flags"], p["new_out"], p["new_debug"]))
        # debug-out row: deps = the pname, no debug column, no-manpages flag.
        rows.append(row(p["pname"], p["version"], p["url"], p["sha"],
                        p["pname"], NOMANFLAG, p["new_debug"], ""))
        # REPLACE mapping for both outs.
        replaces.append("\t".join([p["pname"], p["served_out"], p["new_out"]]))
        replaces.append("\t".join([p["pname"], p["served_debug"], p["new_debug"]]))

    with open(os.path.join(rows_dir, "rows.tsv"), "w") as f:
        f.write("\n".join(rows) + "\n")
    with open(os.path.join(rows_dir, "replaces.tsv"), "w") as f:
        f.write("\n".join(replaces) + "\n")
    with open(os.path.join(rows_dir, "anchor"), "w") as f:
        f.write(full + "\n")

    # pathinfo.json straight from the build host, keyed by the 6 new outs.
    with open(PATHINFO) as f:
        pi = json.load(f)
    with open(os.path.join(rows_dir, "pathinfo.json"), "w") as f:
        json.dump(pi, f, indent=2)

    # narhash.tsv: out -> narHash from pathinfo (serve-wave cross-checks the drained NAR).
    narhash = []
    for p in PKGS:
        for o in (p["new_out"], p["new_debug"]):
            e = pi.get(o) or (pi[0] if isinstance(pi, list) else {})
            nh = e.get("narHash", "") if isinstance(e, dict) else ""
            narhash.append(f"{o}\t{nh}")
    with open(os.path.join(rows_dir, "narhash.tsv"), "w") as f:
        f.write("\n".join(narhash) + "\n")

    # drain file: the absolute NAR dir for this batch.
    with open(os.path.join(rows_dir, "drain"), "w") as f:
        f.write(nar_dir + "\n")

    print(f"wrote rows ({len(rows)-1}), replaces ({len(replaces)-1}), anchor {full}")
    print(f"NAR dir: {nar_dir}")


if __name__ == "__main__":
    sys.exit(main())
