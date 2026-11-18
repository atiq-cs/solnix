# PROVENANCE: src/drm-port/nouveau (vendored Linux nouveau for the illumos port)

## Upstream

| field | value |
| --- | --- |
| upstream | Linux stable, https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git |
| tag | `v6.18.55` (annotated, PGP-signed by Greg Kroah-Hartman) |
| commit | `725bd2f3c81d54edccb66fead01d4c0c222e2231` |
| tree of drivers/gpu/drm/nouveau | `67f2c2b85d09b61ff2aa5489a253fb399a7dc093` |
| blob of include/uapi/drm/nouveau_drm.h | `dd87f8f30793d9df698c92f78bdb37d78f0dcafd` |
| vendored by | `git archive v6.18.55 drivers/gpu/drm/nouveau include/uapi/drm/nouveau_drm.h \| tar -x -C linux/` |
| files | 1304 (1303 under drivers/gpu/drm/nouveau, plus nouveau_drm.h), no edits |
| content hash | `find . -type f \| LC_ALL=C sort \| xargs sha256sum \| sha256sum` in linux/ = `b980270865b6af3c4aaddc6a901c7ecbc29e2602441f6c11a192fecf4ff32c14` |
| vendored on | 2026-11-18, by nvk1 |

The tree keeps its upstream layout under `linux/`, so `diff -r` against a fresh `git archive` of the tag is
the integrity check (it was run when vendoring: identical).

## Why this tree

- nouveau has no BSD port for GSP-RM GPUs.  Measured 2026-11-18: OpenBSD's sys/dev/pci/drm (37a498de, the
  drm core i915 runs on) has no nouveau; FreeBSD drm-kmod (branches up to 6.12-lts and master) has none;
  NetBSD's drm2 has a Linux 5.6-era nouveau whose gsp/ has only base.c and gv100.c, no GSP-RM.
- OpenBSD's drm 37a498de tracks linux-6.18.y up to 6.18.55 (its commit messages cite "linux-6.18.y/6.18.55").
  Taking nouveau from the same point release keeps every drm interface nouveau calls (drm_gpuvm, drm_exec,
  drm_sched, TTM, the atomic helpers) the same as the core we link against.
- v6.18.55 drives GA103 (lixi's RTX 3080 Ti Laptop, 10de:2420, nouveau's nv173) through GSP-RM: the ga102 GSP
  backend tries firmware 570.144 (r570), then 535.113.01 (r535) (nvkm/subdev/gsp/ga102.c:180-181), and it
  has the VM_BIND/EXEC uAPI NVK requires (nouveau_uvmm.c, nouveau_exec.c).

## What else is here

| path | what | origin |
| --- | --- | --- |
| `linux/` | the vendored tree, verbatim | Linux v6.18.55 |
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
git fetch --depth 1 https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git tag v6.18.55
git rev-parse 'v6.18.55^{commit}'      # 725bd2f3c81d54edccb66fead01d4c0c222e2231
mkdir ../fresh && git archive 'v6.18.55^{commit}' drivers/gpu/drm/nouveau include/uapi/drm/nouveau_drm.h | tar -x -C ../fresh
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
