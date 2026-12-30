"""Print C function definitions from a source file (test-usbvc-v4l2.sh).

Usage: extract.py <file.c> <func>...  Each definition runs from its return-type
line through the first closing brace in column 0.  Exits non-zero when a
function is missing, so the harness cannot silently test nothing.
"""

import re
import sys


def main() -> None:
    """Print each named function of argv[1], in argv order."""
    with open(sys.argv[1]) as f:
        src = f.read()
    for name in sys.argv[2:]:
        pat = r"\n((?:static )?[a-z_][a-z0-9_ *]*\n)" + re.escape(name) + r"\("
        m = re.search(pat, src)
        if not m:
            sys.exit("no function " + name)
        end = src.index("\n}\n", m.start()) + 3
        print(src[m.start() + 1 : end])


if __name__ == "__main__":
    main()
