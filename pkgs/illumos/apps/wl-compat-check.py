# wl-compat-check.py <wayland include dir> <src dir>... -- print, one per line, every WL_* identifier the sources use that neither
# libwayland's installed headers (wayland-*.h, which include the wayland.xml protocol header wayland-scanner generated for that
# release) nor the sources themselves (#define) provide. GTK 4's recipe builds against libwayland 1.23.1 while upstream asks for
# 1.24.0: this lists the 1.24-only protocol names it would need, so a GTK bump that starts using another one fails the build.
import os
import re
import sys

NAME = re.compile(r"(?<![A-Za-z0-9_])WL_[A-Z0-9_]+")
DEFINE = re.compile(r"^\s*#\s*define\s+(WL_[A-Z0-9_]+)", re.M)


def names(text):
    """Every WL_* identifier in a text."""
    return set(NAME.findall(text))


# What libwayland provides: every WL_* name in its installed headers.
inc = sys.argv[1]
have = set()
for f in os.listdir(inc):
    if f.startswith("wayland-") and f.endswith(".h"):
        have |= names(open(os.path.join(inc, f), errors="replace").read())

# What the sources use, and the WL_* macros they define for themselves.
used, own = set(), set()
for top in sys.argv[2:]:
    for d, _, files in os.walk(top):
        for f in files:
            if f.endswith((".c", ".h")):
                t = open(os.path.join(d, f), errors="replace").read()
                used |= names(t)
                own |= set(DEFINE.findall(t))

for n in sorted(used - have - own):
    print(n)
