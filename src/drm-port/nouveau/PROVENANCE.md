# PROVENANCE: src/drm-port/nouveau (vendored Linux nouveau for the illumos port)

## Upstream

| field | value |
| --- | --- |
| upstream | Linux stable, https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git |
| tag | `v7.0.14` (annotated, PGP-signed by Greg Kroah-Hartman) |
| commit | `458c6079fc1d41d564c37679c8ace02cd83ee817` |
| tree of drivers/gpu/drm/nouveau | `21552c1b31a32c149997f681bf63b7555d039ec5` |
| blob of include/uapi/drm/nouveau_drm.h | `dd87f8f30793d9df698c92f78bdb37d78f0dcafd` |
| vendored by | `git archive v7.0.14 drivers/gpu/drm/nouveau include/uapi/drm/nouveau_drm.h \| tar -x -C linux/` |
| files | 1307 (1306 under drivers/gpu/drm/nouveau, plus nouveau_drm.h), no edits |
| content hash | `find . -type f \| LC_ALL=C sort \| xargs sha256sum \| sha256sum` in linux/ = `5eebbef2b0eb1313e29d9e2e4176e0ef20db4216f2d8c31e90583d2db056ec24` |
| vendored on | 2026-11-30, by nvrb3 (first vendored at v6.18.55 on 2026-11-18, by nvk1) |

The tree keeps its upstream layout under `linux/`, so `diff -r` against a fresh `git archive` of the tag is
the integrity check (it was run when vendoring: identical).

## Why this tree

- nouveau has no BSD port for GSP-RM GPUs.  Measured 2026-11-18: OpenBSD's sys/dev/pci/drm (37a498de, the
  drm core i915 runs on) has no nouveau; FreeBSD drm-kmod (branches up to 6.12-lts and master) has none;
  NetBSD's drm2 has a Linux 5.6-era nouveau whose gsp/ has only base.c and gv100.c, no GSP-RM.
- OpenBSD's drm 37a498de tracks linux-6.18.y up to 6.18.55 (its commit messages cite "linux-6.18.y/6.18.55").
  nouveau was first vendored at that point release, so every drm interface it calls (drm_gpuvm, drm_exec,
  drm_sched, TTM, the atomic helpers) matched the core we link against.
- v7.0.14 is nouveau driver 1.4.2, ahead of the drm core.  1.4.1 (Linux 6.19) maps a VM_BIND range with the BO's
  own page size (64 KiB or 2 MiB for a VRAM-only BO) where 6.18.55 mapped every range at 4 KiB, and 1.4.2 (7.0)
  fixes the large/small page table races of that series (d19512f5).  NVK uses the larger pages for VRAM-only
  memory.  OpenBSD's drm is still on linux-6.18.y (6.18.65 at bdb47ec3, 2026-11-24), so the interfaces 7.0's
  nouveau calls under new names are shims in port/: the `k*alloc_obj(s)/flex` allocators, `TRAILING_OVERLAP`,
  `ttm_bo_fini` (7.0's ttm_bo.c defines it as `ttm_bo_put`), `drm_gpuvm_bo_obtain_locked` (the renamed
  `drm_gpuvm_bo_obtain`, 9bf4ca1e), `ttm_device_init`'s flags argument (transform.sed), `drm_mode_size_dumb`
  (port/include/drm/drm_dumb_buffers.h), and the Tegra-only `clk_round_rate`/`clk_set_rate` and
  `<linux/devfreq.h>`.  The gate compiles all 758 objects with no unresolved symbol and the same warning count as
  6.18.55 (5906).
- The GSP firmware is unchanged: nouveau loads r570 570.144 at both tags (nvkm/subdev/gsp/ga102.c).
- v6.18.55 drives GA103 (lixi's RTX 3080 Ti Laptop, 10de:2420, nouveau's nv173) through GSP-RM: the ga102 GSP
  backend tries firmware 570.144 (r570), then 535.113.01 (r535) (nvkm/subdev/gsp/ga102.c:180-181), and it
  has the VM_BIND/EXEC uAPI NVK requires (nouveau_uvmm.c, nouveau_exec.c).

## What else is here

| path | what | origin |
| --- | --- | --- |
| `linux/` | the vendored tree, verbatim | Linux v7.0.14 |
| `gate.mk` | N1 compile gate: tree prep, compile, `ld -r`, unresolved list, negative control | solnix |
| `port/transform.sed` | build-time edits to a copy of linux/: Linux lock and list names onto OpenBSD's compat, as OpenBSD edits each driver it ports | solnix |
| `port/nouveau_prelude.h` | force-included shims for Linux interfaces OpenBSD's include/linux lacks | solnix |
| `port/include/` | Linux headers OpenBSD lacks (elf, i2c clients, maple tree, reboot) and empty placeholders | solnix |
| `port/objs.txt`, `port/mkobjs.sh` | the 758 objects the gate builds, regenerated from linux/'s Kbuild files | solnix |
| `port/classify-unresolved.py` | groups the unresolved list into nouveau-internal and OS-interface symbols | solnix |
| `port/trace-none.sh`, `port/none-trace.tsv` | the git-history trace of the 54 no-notice headers (LICENSE-AUDIT.md) | solnix |

Everything solnix wrote carries `SPDX-License-Identifier: MIT`.

## Reproduce

```sh
git init -q linux.git && cd linux.git
git fetch --depth 1 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git tag v7.0.14
git rev-parse 'v7.0.14^{commit}'      # 458c6079fc1d41d564c37679c8ace02cd83ee817
mkdir ../fresh && git archive 'v7.0.14^{commit}' drivers/gpu/drm/nouveau include/uapi/drm/nouveau_drm.h | tar -x -C ../fresh
diff -r ../fresh <solnix>/src/drm-port/nouveau/linux && echo identical
```

The gate (on an illumos build host, gcc 14 + binutils + gmake from pkgs.solnix.solnix-dev, GNU sed and patch):

```sh
cd src/drm-port/nouveau
gmake -f gate.mk OBSD=<OpenBSD sys/dev/pci/drm at 37a498de, from i915/fetch-obsd-drm.sh> \
    GATE=<illumos gate proto> W=<scratch dir> J=16
```

## Rebasing to a newer Linux

Re-vendor at the Linux point release the OpenBSD drm core is synced to at that time (check its commit
messages), regenerate `port/objs.txt` with `port/mkobjs.sh`, rerun the licence audit and `port/trace-none.sh`
for any new no-notice file, and rerun the gate.
