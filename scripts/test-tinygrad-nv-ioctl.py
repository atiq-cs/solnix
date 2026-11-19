#!/usr/bin/env python3
"""Check that tinygrad's NV ioctl encoding decodes correctly on the illumos RM.

tinygrad's NV backend builds each RM escape as Linux _IOWR('F', nr, size) with a
13-bit size field (ops_nv.py nv_iowr).  illumos' own <sys/ioccom.h> size field
is 8 bits (IOCPARM_MASK), but the illumos nvidia driver does not use it: it
decodes the command word with its own NV_IOC_* macros (nv-illumos.h), whose
size field is 14 bits, as on Linux.  This test runs tinygrad's real nv_iowr
against a recording fd, decodes every command word with the driver's macros
(compiled from nv-illumos.h itself), and checks the escape number, the
direction, the type byte, and that the size equals the C sizeof() of the
argument struct the RM validates (escape.c RmValidateIoctl, nvidia_ioctl.c
nv_validate_ioctl_data).  CARD_INFO is the case that matters: tinygrad sends 64
entries, 4608 bytes, far over 255.

Usage: test-tinygrad-nv-ioctl.py <tinygrad-src> <rm-src> [<nv-illumos.h>]
  <tinygrad-src>  a tinygrad tree (the package's source)
  <rm-src>        the open-gpu-kernel-modules tree the driver is built from
                  (nvidia-oss-modules' rmSrc)
  <nv-illumos.h>  default <rm-src>/kernel-illumos/nvidia/nv-illumos.h
Needs a host C compiler (cc) of the same data model (LP64).  Exits 0 on PASS.
"""

import ctypes
import pathlib
import re
import subprocess
import sys
import tempfile

# The escapes tinygrad's NVKIface sends through nv_iowr, with the RM's argument
# type for each and whether the RM takes an array of it.  The types are the
# ones the RM's validation tables name.
ESCAPES = [
    ("NV_ESC_CARD_INFO", "nv_ioctl_card_info_t", 64),
    ("NV_ESC_REGISTER_FD", "nv_ioctl_register_fd_t", 1),
    ("NV_ESC_RM_ALLOC", "NVOS21_PARAMETERS", 1),
    ("NV_ESC_RM_CONTROL", "NVOS54_PARAMETERS", 1),
    ("NV_ESC_RM_MAP_MEMORY", "nv_ioctl_nvos33_parameters_with_fd", 1),
    ("NV_ESC_RM_ALLOC_MEMORY", "nv_ioctl_nvos02_parameters_with_fd", 1),
    ("NV_ESC_RM_FREE", "NVOS00_PARAMETERS", 1),
    ("NV_ESC_RM_MAP_MEMORY_DMA", "NVOS46_PARAMETERS", 1),
]

NV_IOC_NAMES = ("NV_IOC_INOUT", "NV_IOC_DIR", "NV_IOC_TYPE", "NV_IOC_NR", "NV_IOC_SIZE")


class RecordingFd:
    """A stand-in for tinygrad's FileIOInterface: records the request word."""

    fd = -1

    def __init__(self):
        self.requests = []

    def ioctl(self, request, arg):
        self.requests.append(request)
        return 0


def driver_macros(header: pathlib.Path) -> str:
    """Return the driver's NV_IOC_* #define lines, failing if any is missing."""
    lines = [ln for ln in header.read_text().splitlines()
             if re.match(r"#define\s+(%s)\b" % "|".join(NV_IOC_NAMES), ln)]
    found = {re.match(r"#define\s+(\w+)", ln).group(1) for ln in lines}
    missing = set(NV_IOC_NAMES) - found
    if missing:
        sys.exit(f"FAIL: {header} lacks {sorted(missing)}")
    return "\n".join(lines)


def c_facts(rm: pathlib.Path, macros: str, words: dict) -> dict:
    """Compile a probe against the RM headers; return decoded fields and sizes.

    For each escape: the escape number, sizeof(type) * count, and the driver's
    decode of tinygrad's command word (dir, type, nr, size).
    """
    body = []
    for name, typ, count in ESCAPES:
        w = words[name]
        body.append(
            f'printf("{name} %u %zu %u %u %u %u\\n", (unsigned)({name} & 0xff), '
            f"sizeof({typ}) * {count}, NV_IOC_DIR({w}U) == NV_IOC_INOUT, "
            f"NV_IOC_TYPE({w}U), NV_IOC_NR({w}U), NV_IOC_SIZE({w}U));")
    src = "\n".join([
        "#include <stdio.h>",
        "#include <stddef.h>",
        '#include "nvtypes.h"',
        '#include "nv-ioctl-numbers.h"',
        '#include "nv-ioctl.h"',
        '#include "nv_escape.h"',
        '#include "nvos.h"',
        '#include "nv-unix-nvos-params-wrappers.h"',
        macros,
        "int main(void) {",
        *body,
        "return 0; }",
    ])
    inc = ["src/common/sdk/nvidia/inc", "kernel-open/common/inc",
           "src/nvidia/arch/nvalloc/unix/include", "src/common/inc"]
    with tempfile.TemporaryDirectory() as td:
        c, exe = pathlib.Path(td, "p.c"), pathlib.Path(td, "p")
        c.write_text(src)
        cmd = ["cc", "-o", str(exe), str(c)] + [f"-I{rm / i}" for i in inc]
        subprocess.run(cmd, check=True)
        out = subprocess.run([str(exe)], check=True, capture_output=True, text=True).stdout
    facts = {}
    for ln in out.split("\n"):
        if ln:
            name, *vals = ln.split()
            facts[name] = [int(v) for v in vals]
    return facts


def tinygrad_words(tg: pathlib.Path) -> tuple[dict, int]:
    """Run tinygrad's nv_iowr for each escape; return the request words and 'F'."""
    sys.path.insert(0, str(tg))
    from tinygrad.runtime.autogen import nv_615 as nv_gpu
    from tinygrad.runtime.ops_nv import nv_iowr

    words = {}
    for name, typ, count in ESCAPES:
        struct = getattr(nv_gpu, typ)
        arg = (struct * count)() if count > 1 else struct()
        fd = RecordingFd()
        nv_iowr(fd, getattr(nv_gpu, name), arg)
        if len(fd.requests) != 1 or ctypes.sizeof(arg) == 0:
            sys.exit(f"FAIL: {name}: nv_iowr made {len(fd.requests)} ioctls")
        words[name] = fd.requests[0]
    return words, ord("F")


def main() -> int:
    """Compare tinygrad's encoding with the driver's decode; print PASS/FAIL."""
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    tg, rm = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2])
    hdr = pathlib.Path(sys.argv[3]) if len(sys.argv) == 4 else \
        rm / "kernel-illumos/nvidia/nv-illumos.h"
    words, magic = tinygrad_words(tg)
    facts = c_facts(rm, driver_macros(hdr), words)
    bad = 0
    for name, _typ, _count in ESCAPES:
        nr, csize, inout, typ, dnr, dsize = facts[name]
        ok = inout == 1 and typ == magic and dnr == nr and dsize == csize
        big = " (over illumos IOCPARM_MASK 255)" if csize > 255 else ""
        print(f"{'ok  ' if ok else 'FAIL'} {name}: word {words[name]:#010x} -> nr {dnr} "
              f"size {dsize}, RM wants nr {nr} size {csize}{big}")
        bad += not ok
    print("PASS" if bad == 0 else f"FAIL: {bad} escape(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
