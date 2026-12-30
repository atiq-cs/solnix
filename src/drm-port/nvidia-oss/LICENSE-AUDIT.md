# LICENSE AUDIT — nvidia-oss

Audit of the vendored NVIDIA open-kernel-module illumos port (pin `822ece7`,
NVIDIA 615.71.09; re-run 2026-11-23 for the 822ece7 update), run with `src/drm-port/license-audit.sh`. The question for
solnix: does the **illumos glue** carry any copyleft that would keep it out of
the tree, and what license does the compiled module redistribute under.

## Result (one line)

**The illumos glue (`kernel-illumos/`) is MIT/permissive-clean: GPL=0, CDDL=0.**
The vendored tree as a whole is NVIDIA's **dual MIT/GPLv2** open-kernel-module
source, less its one GPL-2.0-only file (`kernel-open/nvidia-uvm/uvm_common.c`),
which solnix removed and replaced with a clean-room MIT file; redistributable,
no foreign/third-party or CDDL copyleft, and every built module is MIT.

## license-audit.sh output

    nvidia-oss/kernel-illumos  total=157  PERM=90  PD=0  DUAL=0  GPL=0  NONE=67
    nvidia-oss/kernel-open     total=439  PERM=423 PD=0  DUAL=0  GPL=0  NONE=16

At 8da2326 kernel-illumos read total=149 PERM=83 NONE=66.  Since then solnix added uvm_common_mit.c and the
negative-control source negctl-unresolved.c (NONE: a 1-function test input, solnix's own), and 822ece7 added
three MIT files (nv-console-range.h, tests/console/scanout_range_test.c, tests/console/vis_user_ioctl_test.c,
each `SPDX-License-Identifier: MIT`); his tests/console/Makefile and the two tests/pci/*.py files carry no
licence line and are not .c/.h, so the audit does not count them.  None of them is built into a module.

- **PERM=90** — MIT (NVIDIA/MNX headers + glue) or BSD. The 51 glue `.c` and
  their headers.
- **GPL=0, CDDL=0, DUAL=0** — no copyleft and no CDDL anywhere in the illumos
  interface layer. `grep -riI "GNU General Public License\|CDDL" kernel-illumos`
  returns **nothing**.
- **NONE=67** — negctl-unresolved.c (solnix's test input) and 66 **one-line** `lkpi/linux/*.h` shadow headers, each
  the single line `#include "uvm_illumos_kpi.h"` (verified: every NONE file is
  1 line). They are MNX's linux-KPI shim redirects, not Linux source; `NONE`
  here means "no SPDX/grant line", not "unknown origin". They inherit the MIT
  `uvm_illumos_kpi.h` they redirect to. Not a copyleft risk.

## The two "GPL" tokens in the glue — both benign (as the brief predicted)

A text grep for the string `GPL` in `kernel-illumos/` finds exactly two hits,
neither a license:

1. `nvidia-uvm/lkpi/kpi/uvm_kpi_file.h:117`
   `#define EXPORT_SYMBOL_GPL(sym)` — a **no-op macro**. Linux's
   `EXPORT_SYMBOL_GPL` is defined away to nothing on illumos (illumos has no
   per-symbol GPL export marking). It expands to empty; it imposes no license.
2. `nvidia-uvm/lkpi/conftest/headers.h:42`
   `#define NV_IS_EXPORT_SYMBOL_GPL_dma_iova_try_alloc 0` — a **conftest
   feature-probe constant** (= 0, "this Linux symbol is not GPL-exported
   here"). A build-time flag, not a license.

## The dual MIT/GPLv2 reality (correction to the brief)

`COPYING` states the files are individually MIT, then:

> "However, when linked together to form a Linux kernel module, the resulting
> Linux kernel module is dual licensed as MIT/GPLv2."

This is NVIDIA's standard open-kernel-module stance. Consequences for the
vendored tree:

- **`src/` (Resource Manager, ~2.1M lines): MIT.** `nv-kernel.o` /
  `nv-modeset-kernel.o` are *built from* this MIT source — redistributable,
  **no bundled firmware blob**. (Spot-checked: `SPDX-FileCopyrightText ...
  NVIDIA CORPORATION`, MIT grant.)
- **`kernel-illumos/` (the glue): MIT.** As above.
- **`kernel-open/` (NVIDIA OS-neutral sources): 0 GPL files here.** At the
  pin, exactly **one** source carries a GPLv2 header:
  `kernel-open/nvidia-uvm/uvm_common.c` (© 2013-2023 NVIDIA Corporation, "GNU
  General Public License ... version 2 ... or (at your option) any later
  version"). The other 221 UVM files are permissive. solnix removed it from
  the vendored tree: `kernel-illumos/nvidia-uvm/uvm_common_mit.c`, a
  clean-room MIT implementation of the interface the MIT `uvm_common.h`
  declares (process: `kernel-illumos/nvidia-uvm/CLEAN-ROOM.md`), is built in
  its place.

### Impact on the compile gate and the shipped modules

The compile gate (`gate.mk`) and the module build compile the illumos glue
**plus** the NVIDIA UVM sources from `kernel-open/nvidia-uvm/` (via
`NVIDIA_UVM_SOURCES` in `nvidia-uvm-sources.Kbuild`, minus four
illumos-replaced files, `uvm_common.c` among them). The module build starts
from the pinned upstream archive, so it deletes `uvm_common.c` from its copy
and fails if any UVM source left carries a GPL notice.

| built module | source | effective license |
| --- | --- | --- |
| `nvidia`, `nvidia_modeset`, `nvidia_i2c` | glue (MIT) + `nv-kernel.o`/`nv-modeset-kernel.o` from `src/` (MIT) | MIT |
| `nvidia_uvm` | glue (MIT) + `kernel-open/nvidia-uvm/*` (MIT) + `uvm_common_mit.c` (MIT) | MIT |

## Verdict

- **Glue clean for solnix:** `kernel-illumos/` is MIT/permissive, 0 GPL, 0 CDDL.
- **Vendor as-is, less one file:** NVIDIA source, no blob, redistributable;
  the GPL-2.0-only `uvm_common.c` is replaced, not shipped.
- **All four modules are MIT.** `pkgs/illumos/nvidia-oss.nix` tags
  `nvidia-oss`, `nvidia-oss-cuda`, `nvidia-oss-modules` and
  `nvidia-oss-cuda-modules` `lib.licenses.mit`. `nvidia_uvm` stays off by
  default as a hardware option (`hardware.graphics.nvidia.uvm`).

## EC2 compile-gate result (2026-10-11, off-hardware)

Verified on an illumos host (OpenIndiana, gcc 14.3.0, GNU ld 2.46.1,
`ILLUMOS_SRC` = illumos-gate master, `gmake -f gate.mk`):

| gate | license set | result |
| --- | --- | --- |
| `gate-mit` | nvidia + modeset + i2c (MIT) | **34/34 objects CLEAN, 0 errors** |
| `gate-uvm` | nvidia_uvm (then with the GPLv2 `uvm_common.c`) | 130 objects, **1 file** fails: `uvm_illumos_stack.c` needs the `thread_splitstack` KPI (header delta, see PROVENANCE.md) |

Negative control (both goals): breaking a header include makes the gate FAIL as
required -- the gate is non-vacuous. So the MIT path is proven to compile clean,
and the one UVM gap is a precise, named header reconciliation, not a port
defect.
