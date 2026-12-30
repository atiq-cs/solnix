# LICENSE-AUDIT: src/drm-port/nouveau

Rule (docs/x1-gpu-route.md §2.1): no GPL-only or LGPL-only file is compiled into the solnix kernel; a
dual-licensed file is used under its permissive licence; a file with no notice inside a Linux tree counts as
GPL-2.0-only until it is traced to a permissive original.

## Audit (src/drm-port/license-audit.sh, 2026-11-30, at v7.0.14)

```
src/drm-port/nouveau/linux  total=1212 PERM=1157 PD=0 DUAL=1 GPL=0 NONE=54
src/drm-port/nouveau/port   total=51   PERM=51   PD=0 DUAL=0 GPL=0 NONE=0
```

v7.0.14 adds four files over v6.18.55 (nvkm/subdev/clk/gk20a_devfreq.[ch], gp10b.[ch], each MIT by SPDX) and
removes one (nvkm/engine/disp/gb202.c).  The NONE list is the same 54 headers as at v6.18.55 (compared with
`port/none-trace.tsv`), so the trace below still covers it.

- PERM: MIT, by SPDX line or the MIT permission grant in the header.
- DUAL: `nouveau_ttm.c`, `GPL-2.0 OR MIT`.  Used under MIT, header kept.
- GPL: none among the .c/.h files.  `Kconfig` is `GPL-2.0-only`; it is build metadata, never compiled or
  shipped (the gate reads the Kbuild object lists, not Kconfig).
- The `Kbuild` files are MIT (SPDX).

## The 54 no-notice (NONE) headers

All 54 are headers that never carried a notice.  `port/trace-none.sh` (output in `port/none-trace.tsv`) finds,
in torvalds/linux history, the commit that created each one and checks where its text came from:

| verdict | count | meaning |
| --- | ---: | --- |
| SPLIT-FROM-MIT | 5 | the creating commit moved at least half of the new file's lines out of an MIT-noticed file (dispnv50/disp.c for atom.h, disp.h, head.h, wndw.h; include/nvkm/core/object.h for oclass.h) |
| NEW-IN-MIT-SERIES | 44 | written new in a nouveau commit whose other new files carry MIT notices and none carries any other licence |
| UNKNOWN | 5 | the script could not decide; checked by hand below |

The five decided by hand (MEASURED from each creating commit's file list and author):
- `include/nvfw/pmu.h`, `include/nvfw/sec2.h` (86ce2a71539c, Ben Skeggs, 2020-01-15): the commit adds just these
  two and modifies 14 files, 13 of them MIT at the time (falcon msgqueue, sec2, pmu, acr, secboot) and one
  (nvkm/subdev/acr/priv.h) itself a no-notice header from this list.
- `include/nvkm/core/falcon.h` (a128bbfacc06, Ben Skeggs, 2020-01-15): adds no other file; modifies
  include/nvkm/engine/falcon.h and nvkm/falcon/{base.c,priv.h,v1.c}, all MIT at the time.
- `include/nvkm/subdev/fault.h` (1ce466894b53, 2018-05-08) and `include/nvkm/subdev/gsp.h` (78cdadb8405e,
  2019-02-12), both Ben Skeggs: each adds a subdev stub (the header and a Kbuild) and edits the same device and
  subdev tables (core/subdev.c and engine/device/base.c MIT at the time; core/device.h, device/priv.h and
  subdev/Kbuild without a notice then, MIT SPDX at v6.18.55).

The project's own record agrees.  Linux commit b7019ac550eb ("drm/nouveau: fix bogus GPL-2 license header",
Ilia Mirkin, acked by Emil Velikov and Karol Herbst, signed off by Ben Skeggs, 2019) put MIT SPDX lines on 277
nouveau files that the 2017 bulk SPDX pass had marked GPL-2.0, and its message states that the project is
MIT-licensed and those files (mainly headers) were simply missing the boilerplate.  The 54 here are headers
created without a notice and not covered by that commit, by the same authors, in the same MIT tree.

**Verdict: all 54 trace to MIT nouveau work.**  None is GPL-only.  INFERRED for the 49 the script decided by
heuristic (shared lines or MIT siblings), and by hand for 5; not a lawyer's review.  If upstream ever adds
notices to these files, the audit will reclassify them on the next re-vendor.

## What gets compiled

The gate compiles the 758 objects of `port/objs.txt` (all from PERM or DUAL files) plus solnix's port/
headers.  It also compiles OpenBSD's drm core (already audited for i915: docs/x1-gpu-route.md §2.2) with
drm_gpuvm.c added; drm_gpuvm.c in OpenBSD 37a498de is `SPDX-License-Identifier: GPL-2.0-only OR MIT`
(MEASURED: its first line), used under MIT.
