# Upstream review: four illumos aarch64 / GPU / ZFS efforts

Research note for `docs/research/`. Reviews four upstream efforts and records
what solnix should take from each, wholesale or in part, and what to
coordinate. No code changes accompany this note. Reviewed against solnix main
and the public upstream repositories (cloned over HTTPS, read-only).

The four efforts:

1. `richlowe/arm64-gate` (+ `richlowe/illumos-gate@arm64-gate`) - the illumos
   aarch64 port.
2. `nwilkens/open-gpu-kernel-modules` - the NVIDIA open-kernel-module fork our
   nvidia-oss port vendors.
3. `nwilkens/smartos-arm64` - SmartOS (illumos-joyent) on arm64.
4. The SmartOS / illumos-joyent "OpenZFS as default" question.

## Summary table

| # | candidate | license | our area | disposition | effort | goal |
|---|---|---|---|---|---|---|
| 1 | arm64-gate as our canonical upstream base; REBASE | CDDL | whole aarch64 port | adopt-part (rebase); our pin is ~3 mo stale | L | be exactly illumos |
| 1 | upstream GICv3 + ITS driver | CDDL | our forked `gicthree.c` | adopt-wholesale as base; upstream our deltas | M | stop carrying a full-file GIC fork |
| 1 | upstream ACPI stack (acpidev/acpinex/acpiged) | CDDL | our hand-rolled _CRS/SSDT shims | track-only now, adopt-part after rebase | M | use the real framework |
| 1 | PSCI + SMP bringup | CDDL | our Graviton SMP | adopt-wholesale as base | S | secondary-CPU bringup for free |
| 1 | PCIe host-bridge / ECAM / OSC | CDDL | our ECAM/bridge-window hacks | track-only now, adopt-part after rebase | M | replace hacks with upstream PCIe |
| 1 | GICv3 QEMU test harness | CDDL | our aarch64 boot smoke | adopt-part | S | test the GICv2 and GICv3 paths |
| 2 | `illumos` branch past our pin | MIT | our GPU pin | track-only (nothing newer) | - | stay current |
| 2 | `illumos-aarch64` branch (aarch64 GPU) | MIT | our vendored nvidia-oss | track-only now; adopt-wholesale when aarch64 GPU starts | L | a GPU stack on aarch64 |
| 2 | aarch64 DMA/cache/alignment fixes (arch-guarded) | MIT | same files | adopt-part (free with a pin bump; inert on x86) | S | correct aarch64 DMA |
| 2 | Rust GPU tooling (nvsmi, uvmtest, nvrm) | MIT | new leaf tooling | track-only | S | GPU query/test harness |
| 3 | SMMUv3 driver (from FreeBSD) | CDDL | an aarch64 IOMMU we lack | track-only; adopt-part if aarch64 GPU/IOMMU | L | confine DMA on aarch64 |
| 3 | GPU-behind-SMMU integration recipe | CDDL + MIT | aarch64 GPU bring-up | track-only | L | the only working aarch64 GPU stack |
| 3 | arm64 ecosystem map | CDDL | our aarch64 planning | adopt-part (reference) | S | which tree builds on which |
| 3 | LX / HVM zones on arm64 | - | our LX interest | not-usable (does not exist) | - | - |
| 4 | illumos-gate one-at-a-time OpenZFS import | CDDL | our gate pin | adopt-wholesale (already our policy) | S | ride the reconciliation |
| 4 | Ahrens's illumos->OpenZFS reconciling PRs | CDDL | ZFS fixes we'd carry | track-only | S | the gap is closing upstream |
| 4 | our three ZFS carries (0009, 0023, 0045) | CDDL | reconcile into illumos-gate | adopt-part (file 0009; drop 0023/0045 on the right pin) | S | shrink our ZFS carry to zero |
| 4 | a full OpenZFS-on-illumos platform port | - | - | not-usable (does not exist) | - | - |

## 1. richlowe/arm64-gate

`arm64-gate` is a bootstrap and image-build orchestration gate: a Makefile
that downloads nine source trees (a cross GCC 14.3 from `richlowe/gcc`
`il-14_3_0-arm64`, cross binutils, `richlowe/illumos-gate@arm64-gate`, u-boot,
ARM Trusted Firmware, Raspberry Pi firmware, dtc, an OmniOS aarch64 sysroot,
perl + perl-cross), builds the cross toolchain and the Solaris link-editor,
cross-builds illumos, and makes a bootable ZFS disk image for QEMU `virt` and
Raspberry Pi 4. The triple is `aarch64-unknown-solaris2.11`, which is ours.
The kernel itself lives in `richlowe/illumos-gate` branch `arm64-gate`. This
is the live, canonical illumos aarch64 effort (IPD 24), not a separate tree.

The important finding: upstream has moved well past what our port documents
assume. Our in-tree assessment says the port is GICv2 + devicetree only, with
no device-enumeration framework for ACPI, so Graviton (GICv3 + ACPI) is blocked
at the port. The GIC and dboot pieces turned out to pre-date our pin; the new
thing is the ACPI device framework. Corrected after the detailed rebase scoping
(docs/research/arm64-gate-rebase-plan.md): `illumos-gate@arm64-gate` already had
GICv3 (`gicthree.c`), GICv3 ITS and GICv2, and dboot's dual FDT+ACPI config
(`dboot_conf_acpi.c`, `dboot_conf_fdt.c`), at our pin 73466454. What landed
2026-12-01..04 and we lack is the ACPI device framework (acpidev, acpinex,
acpiged, ~8k lines), plus SMCCC/PSCI/FF-A rework, CPU power management, a GICv3
parent-ops refactor, and PCIe `_OSC`/MSI. So the GIC re-port is small (our
`gicthree.c` fork is one commit behind upstream); the real work is re-expressing
our solnix-only `dboot_synth_fdt.c` onto the new acpidev framework.

Our port is a modified copy on a stale base. Our aarch64 proto is pinned at an
old arm64-gate revision, and we carry a large set of out-of-tree patches. Our
`gicthree.c` is upstream's GICv3 driver (identical header and copyright) plus
roughly 80 lines of our Graviton deltas: bounded redistributor await polls
(hardening against Graviton's non-SBSA PL011 TX-flag behaviour) and
multi-region redistributor handling. Our port also adds Graviton/Nitro
platform bring-up, ENA admin-queue fixes, the SPCR/PL011 AMAZON console quirk,
_CRS-in-SSDT / synthetic-FDT shims, an EFI-loader chunked ZFS read, ECAM
on-trap handling, ITS-per-root-complex handling, and a static-TLS fix. Upstream
does not have the Graviton-specific pieces; we wrote the ACPI/_CRS shims only
because the old pin had no ACPI, which upstream now provides properly.

Recommendation: rebase our aarch64 port onto current `arm64-gate`. This is
the single highest-value action across all four efforts, so it leads. Our
aarch64 proto is pinned at arm64-gate gate rev 73466454 (the September proto),
with our Graviton patches layered late October; current
`illumos-gate@arm64-gate` HEAD is from early December. That is roughly a
three-month gap spanning the GICv3 finalisation and the entire ACPI-stack
landing. Rebasing re-points the proto at the current base, re-ports our
Graviton deltas onto upstream's now-present GICv3/ACPI/PSCI/PCIe (expect
conflicts in the ~80-line GICv3 drift and the retirement of our ACPI shims in
favour of upstream's framework), and re-verifies on real Graviton hardware the
frontier we already proved once. Effort L: toolchain + proto rebuild is S-M
and mostly mechanical through the arm64-gate harness; re-porting the Graviton
deltas is the real M-L work; real-hardware re-verification is M. Do not do the
rebase yet; this note scopes it.

Then upstream our Graviton deltas as clean illumos patches, in priority order:
the bounded GICv3 redistributor await, the multi-region redistributor
handling, the SPCR/PL011 AMAZON console quirk, the ENA admin-queue fixes, and
the ITS-per-root-complex handling. These are exactly the real-Graviton cases
upstream's QEMU-virt testing cannot exercise, so they carry weight upstream
and reduce our carry. Adopt upstream's ACPI framework in place of our
hand-rolled shims once rebased, and watch its commits closely because the
stack is new and still moving. Adopt the GICv3 QEMU harness for our aarch64
boot smoke. Coordinate rather than race: GICv3 and ACPI are being written
upstream now, and the licenses match (CDDL), so there is no barrier to
contributing back.

License: CDDL throughout. u-boot and ARM Trusted Firmware are GPL but are
build-time boot firmware, not linked into the base, so they sit on the
GPL-fine-for-build-tools side of our policy. No decompilation. Usable.

## 2. nwilkens/open-gpu-kernel-modules

The `illumos` branch tip is exactly our pin; nothing is newer on the branch
our PROVENANCE tracks, so for the x86 build there is nothing to take. The
`illumos-console` branch is already merged into our pin.

The `illumos-aarch64` branch is the find: a clean descendant of our exact pin
(zero divergence), with two dozen recent commits adding a full aarch64 NVIDIA
GPU port: build the RM objects for illumos aarch64, select module flags by
`TARGET_ARCH`, use `dsb st`/`SMT_PAUSE` in place of x86 `sfence`/`pause`, map
uncached system memory as Normal non-cacheable, aligned device-mapping copies,
CPU-cache invalidation for bound DMA, UVM atomics/barriers ordered for aarch64,
PCI config through the root complex per segment, BAR CPU addresses from the
nexus, IOMMU/SMMU-aware system-memory allocation, and Tegra iGPU support (no
framebuffer BAR). It also adds MIT-licensed Rust userspace tooling (an nvsmi
query tool, uvmtest, an nvrm RM-client crate, a fakerm test harness). Its build
uses the same triple and toolchain as our aarch64 port, cross-built against an
illumos tree that has the arm64 port (effort 1).

This does not conflict with our own work. Our solnix patches on nvidia-oss are
all x86/dGPU power-management and attach-safety (modeset-load ordering, coarse
RTD3 D3cold, cold-attach Resizable BAR restore, no root-tree walk during
attach, revoke a user pin on unmap). The aarch64 branch sits on a different
axis (DMA/IOMMU/cache/alignment), all `#if defined(__aarch64__)`-guarded, so it
is inert on x86. It does not touch our devmap file or the attach root-walk
path, so there is no conflict with our devmap fix or our attach patches.

Recommendation: keep the pin where it is for x86; nothing newer exists there.
Track `illumos-aarch64` now and adopt it wholesale when we start aarch64 GPU;
it is a clean superset of our pin built with our exact toolchain, and it is the
obvious base. Do not fork it. The aarch64 DMA/cache/alignment fixes come free
with a pin bump and are inert on x86. Coordinate: we have real-hardware
power-management and attach findings their tree lacks; offering those upstream
(MIT, clean) reduces our carry and helps a tree we will want to consume.

License: MIT throughout, including the new Rust tooling. We already drop
NVIDIA's one GPL-2.0-only file and replace it with our clean-room MIT version.
No decompilation: this is NVIDIA's own open RM source plus the illumos glue.
Usable.

## 3. nwilkens/smartos-arm64

A fresh, active, experimental port of SmartOS (illumos-joyent) to arm64, first
target the NVIDIA DGX Spark (GB10 SoC): UEFI + ACPI + GICv3-with-ITS, PSCI, no
device tree. It boots the illumos-joyent kernel into a RAM-disk root with 20
CPUs, a new NIC driver, a native `joyent-minimal` zone, a new SMMUv3 driver,
and the NVIDIA GPU (effort 2) running UVM self-tests behind the SMMU with ATS.

Its README is the clearest single map of the arm64 illumos ecosystem: built on
`richlowe/illumos-gate@arm64-gate` plus a van der Westhuizen tree for ACPI
platform support, with the toolchain from `richlowe/arm64-gate`, the kernel
from `TritonDataCenter/illumos-joyent` on an arm64 work branch, and the GPU
from effort 2. All four efforts in this note converge on arm64-gate.

What is reusable: the SMMUv3 driver (ported from FreeBSD, with the Linux driver
used for behaviour reference only) is the only illumos aarch64 IOMMU in
existence, and the GPU-behind-SMMU recipe (the exact boot properties and the
root-nexus DMA hooks that make the NVIDIA open modules run on arm64) is the
working reference for an aarch64 GPU bring-up. Both are track-only until our
aarch64 GPU story is real, then adopt-part, watching the SMMU's documented
security gaps (it is under active review and not yet trustworthy for
confinement). The DGX Spark independently hits the same PCI patterns we patched
for Graviton: each PCI segment its own root complex with its own ECAM, a
two-level GICv3 ITS device table, and bridge windows sized larger than the host
bridge. Two independent ports converging on the same fixes is strong evidence
our deltas belong upstream.

What does not apply: LX zones on arm64 do not exist. The brief flags this repo
as relevant to LX zones; the README's own "not working" list says HVM and LX
zones do not exist on arm64. What runs is a native `joyent-minimal` zone, which
is not an LX brand. Our own LX work is x86-only against an OmniOS LX subsystem.
So for LX-on-arm64, little applies, and the reason is that it is unstarted
everywhere. The new NIC driver and the GB10-specific bring-up shortcuts are not
things we want.

License: CDDL 1.0 (the nvsmi tool is MIT, matching effort 2). The SMMU and NIC
drivers are FreeBSD BSD-2 code ported into the CDDL tree; no GPL code was
copied. No decompilation. Usable, with the caveat that the SMMU driver is
explicitly not yet trustworthy for confinement.

## 4. SmartOS / illumos-joyent "OpenZFS as default"

The claim is that the SmartOS/illumos-joyent team is moving their distro to
OpenZFS, replacing illumos's in-gate ZFS. Against the public repos that
framing does not match a discoverable effort.

There is no OpenZFS platform support for illumos: `openzfs/zfs` has Linux,
FreeBSD, and a work-in-progress NetBSD port, with no illumos platform directory
and no open PR to add one. The arm64-gate and illumos-joyent trees still run
in-gate ZFS (the classic `zfs_vnops.c` layout, not OpenZFS's split). There is
no "replace in-gate ZFS / OpenZFS as default" issue or PR on illumos-gate,
illumos-joyent, or smartos-live.

What is actually happening is bidirectional, one-commit-at-a-time
reconciliation, and it is very active. illumos-gate imports OpenZFS changes
individually, each tagged "Imported from OpenZFS". Matt Ahrens is the bridge,
pushing a steady stream of illumos-origin fixes into OpenZFS (around ten open
PRs in the last month). SmartOS/illumos-joyent contributes specific ZFS
improvements rather than a wholesale swap: a draft PR ports OpenZFS's ARC
parallel eviction and zio/vdev SSD-path work into their in-gate ZFS, and
another tunes scrub I/O. Each of these can flow to illumos-gate and then to us
through the pin. DilOS is the one distro that ships illumos with OpenZFS in
place of in-gate ZFS, but it is dormant.

This maps cleanly onto our standing directive, which our tree already
implements: a 4-week re-pin cadence tightened to within a week of any ZFS
data-integrity fix, a drift check that counts ZFS commits behind, and a watch
on OpenZFS releases for feature-flag parity (we catalogue the 20 OpenZFS-2.4
features our pin lacks). We carry three ZFS-lineage fixes to reconcile, all
NULL-ZIL / mmap panics in `zfs_vnops.c`: 0009 (zfs_holey mmap flush; OpenZFS
de198f2d9 + 102b468b5; ours to file, decision `mmap-seek-hole`), 0023
(zfs_putpage on a snapshot must not zil_commit; illumos 18802, Matthew
Ahrens's own commit, the fix he asked 0009's review to wait for), and 0045
(O_SYNC open/close of a snapshot must not touch its ZIL; illumos 18803,
imported from OpenZFS 2301755dfb, drop on the first pin bump that contains it).
A snapshot reader can trigger 0023 and 0045 to panic the kernel.

Recommendation: no wholesale adoption, because the SmartOS OpenZFS-default
effort as described does not exist as a takeable artefact. Keep the current
cadence (re-pin plus the ZFS drift check); it is the correct response to a
one-at-a-time reconciliation, not a swap. Resolve the three carries: finish
filing 0009, and confirm 0023 and 0045 land with the next pin bump so we can
drop them. Track the SmartOS ZFS perf PRs and DilOS as weak signals; adopt
only if illumos takes them, at which point they arrive with a pin bump.
Coordinate per the maintainer's ask: the useful offer is not help with an
OpenZFS swap (there isn't one) but cross-referencing our three ZFS carries and
our feature-flag gap analysis with the TritonDataCenter team.

License: CDDL throughout. No GPL, no decompilation. Usable.

## The one coordination fact

All four efforts converge on `richlowe/illumos-gate@arm64-gate` and the people
around it. Our aarch64 port is a modified copy of their GICv3 on a stale pin;
their aarch64 GPU and SMMU work is fresh and built with our exact toolchain;
their ZFS is in-gate ZFS converging with OpenZFS upstream, which our pin
already rides. The single highest-value action across all four is to rebase our
aarch64 port onto current arm64-gate and feed our real-hardware deltas back,
which de-risks the GPU and SMMU adoption paths and keeps us aligned with the
ZFS cadence we already follow.
