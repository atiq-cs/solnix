# Rebase plan: solnix aarch64 port onto current richlowe/illumos-gate@arm64-gate

Scoping document.  No code was changed in our tree; this plans the rebase that
upstream1's review named the single highest-value aarch64 action.  Pin a
specific upstream revision before executing and re-check HEAD first (the ACPI
stack is days old and still moving).

Measured against a fresh `git clone --filter=blob:none -b arm64-gate
https://github.com/richlowe/illumos-gate` on 2026-12-07.  All line counts and
revisions below come from that clone.

## The two pins, and why they differ

Our aarch64 port has two distinct "base" revisions, and they are not the same
commit.  Keeping them apart is the first thing the rebase has to get right.

1. The **proto pin**: our aarch64 proto tarball
   (`pkgs/illumos/aarch64/gate.nix`) is an ingested binary artifact built at
   arm64-gate **gate rev 73466454** (a Sept merge commit).  We do not build
   the gate from source; we restore this proto and ingest it with
   `builtins.path`.
2. The **source-fork base**: our out-of-tree kernel patches under
   `src/aarch64-arm64-gate-patches/` were developed against a *later* checked
   out source than the proto.  Our `gicthree.c` full-file fork matches upstream
   commit **c7cf47a0bb** (2026-08-09) plus our deltas, and our
   `fakebop.c.orig` snapshot matches upstream **af29229ced** (2026-08-23)
   exactly.  Both of those commits are newer than the proto pin 73466454 and
   are ancestors of HEAD.

So our "3 months stale" is really two gaps: the proto is pinned at a Sept
merge, while the hand-patched kernel sources track August arm64-gate commits.
The rebase has to re-point both and reconcile them against one chosen HEAD.

Current upstream HEAD at clone time: **daf552d5** (2026-12-04, "armv8:
startup: provide unused_pages_vp").  From 73466454 to daf552d5 is 396 commits
total, 60 of which touch `usr/src/uts/armv8`.

## 1. The exact delta (upstream pin -> HEAD)

What upstream `illumos-gate@arm64-gate` gained in `usr/src/uts/armv8` across
those 60 commits, grouped:

**ACPI stack (genuinely new, the big add).**  Landed in the last few commits
before HEAD: `acpidev` (757ea2b4d5), `acpinex` (f519ab63b4), `acpiged`
(1466830498), plus the `acpi-root-tab` boot property (88e9e10b9a).  New source
runs to thousands of lines: `acpidev_gic.c` (1708 L), `acpidev_drv.c`
(1297 L), `acpidev_resource.c` (1203 L), `acpidev_mcfg.c` (1183 L),
`acpidev_util.c` (1058 L), `acpinex_drv.c` (824 L), `acpidev_iort.c` (799 L),
`acpidev_cpu.c` (695 L), `acpiged.c` (516 L), and a matching set of
`sys/acpidev*.h` headers.  This is active, days-old work.

**SMCCC / PSCI / FF-A rework.**  SMCCC was extracted from PSCI into its own
layer (`os/smccc.c` 176 L, `os/smccc_subr.c` 378 L, `sys/smccc.h`); `psci.c`
reworked (+631/-131) to return DDI error codes; bootinfo PSCI conduit fields
renamed to SMCCC; a new FF-A secure-partition transport (`io/ffa.c` 951 L,
`sys/ffa.h`).

**CPU power management (new).**  `cpudrv_mach.c` (496 L), `cpuidle.c` (493 L),
`cpunex.c` (171 L), a pluggable `cpu_halt` loop body, DVFS wired through
`platmod` (RPi4 frequency interface), and CPU devinfo hooks in startup.

**GICv3 refactor (not a new driver).**  GICv3 (`gicthree.c`), GICv3 ITS
(`gicv3_its.c`) and GICv2 (`gictwo.c`) all *already existed* at our pin.  Since
the pin, upstream added parent-ops decoupling (gicv2m and ITS decoupled from
gicthree/gictwo via `sys/gic_ops.h` 114 L), MBI support, interrupt child-ops
infrastructure, and `syspic_config_irq` for trigger-mode programming.
`gicthree.c` moved +982/-36 across those; most of that churn is the parent-ops
refactor, not our area.

**PCIe.**  `_OSC` negotiation (`pcie_osc.c` 43 L, `pcieb` _OSC), MSI support
(`pcieb: MSI is now supported`), PCI slot naming via SMBIOS Type 9 in
`pci_prd_armv8.c` (+156/-4).  Incremental on the existing `pcie_armv8.c`.

**VM / startup / x_call.**  MMU takeover-from-boot reworked "in a more normal
fashion", secondary-CPU bringup on a minimal identity mapping (99783d8575),
and `x_call.c` replaced with the i86pc implementation (+592/-231).

**Serial / console.**  `ns16550a` now names ports from
`motherboard-serial-ports-pa` (4ec36c5e92), and `fakebop` parses that property
into an int64 array from the SPCR (af29229ced).  This is the upstream path that
our Graviton SPCR quirk should converge onto.

**Correction to upstream1's findings and our landed doc.**  Both say the dboot
dual FDT+ACPI config (`dboot_conf_acpi.c` + `dboot_conf_fdt.c`) was *added*
since our pin.  It was not: both files already exist at 73466454 and only took
small refinements (+5/-2 each) to HEAD.  The dboot ACPI/FDT split predates our
pin.  The genuinely new ACPI work is the `acpidev`/`acpinex`/`acpiged` device
framework, not the dboot config selector.

**Toolchain.**  Unchanged in character.  arm64-gate builds a cross GCC 14.3
(`richlowe/gcc il-14_3_0-arm64`) + cross binutils + the Solaris link-editor;
triple `aarch64-unknown-solaris2.11`, exactly ours.  No toolchain-version bump
is forced by the kernel delta.  The rebase runs the same `nightly -T aarch64`
harness.

## 2. What we add on top (our Graviton deltas)

Inventory of `src/aarch64-arm64-gate-patches/`, with where each lands against
current upstream and whether it re-ports as a clean patch or needs re-deriving.
"Real-HW fix" means a Graviton/Nitro behaviour upstream's QEMU-virt testing
cannot exercise.

| delta | our form | targets | upstream status | real-HW fix | re-port |
|---|---|---|---|---|---|
| Bounded GICv3 redistributor await (`GICV3_AWAIT_MAX`, `reg_await_clear4_site`, capped report) | `a6-gicd-bounded-await-and-markers.patch` | `io/gicthree.c` | our fork base c7cf47a0bb; HEAD adds only fb1c22bf28 (+57) | yes (unbounded `while(ddi_get32...)` hangs on Graviton's non-SBSA redistributor flags) | **clean patch, small.**  Rebase ~80 L over one upstream commit |
| Multi-region redistributor handling (64 GICR regions) | `a6-gic-multiregion-redistributors.patch` | our invented `dboot_synth_fdt.c` | file absent upstream | yes (Graviton exposes 64 redistributors across regions) | **re-derive.**  Logic must move onto upstream's ACPI-MADT/GICR parsing, not our synth-FDT |
| SPCR/PL011 AMAZON console quirk + bounded FR poll | `a6-kcon-spcr-uart.patch`, `a6-kcon-boot-uart-fr-poll-fix.patch`, `a6-boot-uart-drop-txfe-drain.patch` | `dboot_synth_fdt.c` (quirk), `boot/boot_uart.c` + `os/fakebop.c` (FR poll) | `boot_uart.c` unchanged pin->HEAD and already knows `XBI_BSVC_UART_PL011` + SBSA register layout; fakebop now parses SPCR serial ports (af29229ced = our fakebop base) | yes (Graviton SPCR declares InterfaceType 0x00 "full 16550" for a device that is physically a PL011; OemId "AMAZON" forces PL011) | **split: boot_uart FR-poll part is a clean patch; the AMAZON quirk must be re-expressed against upstream's `motherboard-serial-ports-pa`/SPCR parse instead of our synth path** |
| ENA admin-queue fixes | `ena-admin-20261028/p10.diff` (and p8) | `common/io/ena/ena_admin.c` | file exists and is **unchanged** pin->HEAD | yes (Nitro ENA admin-queue poll/cleanup; upstream has the common ENA driver but not these) | **clean patch.**  Applies as-is; strongest standalone upstream candidate |
| ITS-per-root-complex | `its-per-rc-20261027/` (dboot + rc-its) | synth-FDT / dboot | upstream has ITS + now parent-ops decoupling | yes (Graviton exposes an ITS per root complex) | **re-derive** against upstream ITS parent-ops model |
| ECAM on-trap handling | `aa-ecam-ontrap-fix.sh` | PCIe config access | upstream added `pcie_armv8` + `_OSC` | maybe (ECAM config-abort handling on Nitro) | **re-evaluate**; upstream PCIe may subsume it |
| Nitro/EC2 platform bring-up | `nitro-vm-20261030/` | platform glue | none | yes | **re-derive**; glue, not a clean hunk |
| _CRS-in-SSDT / synth-FDT shims | `a6crs-ssdt-scan.patch`, `a6-hw-crs-synth-fdt.patch`, `a6-phandle-synth-fdt.patch`, `a6-acpi-handoff.patch` | our invented `dboot_synth_fdt.c` + dboot | upstream now has the `acpidev` ACPI framework | n/a (these exist only because the old base had no ACPI device framework) | **retire.**  Replace with upstream acpidev/acpinex/acpiged; feed our Graviton _CRS-in-SSDT findings to that framework |
| EFI-loader chunked ZFS read | `a6-loader-efipart-chunked-read.patch` | `boot/efi/libefi/efipart.c` | file **unchanged** pin->HEAD | yes (Graviton EFI block I/O needs chunked reads) | **clean patch.**  Applies as-is |
| static-TLS fix | `static-tls-20261029/` (libc, ld, rtld) | userland proto objects | — | yes (variant-1 static TLS) | **re-evaluate**; these three objects were rebuilt into the proto, so the rebuild re-derives them |
| VM/kbm edata align, mem/gcc14 build fixes | `a6-vm-kbm-edata-align.patch`, `a6-mem-plus-gcc14-build-fixes.patch`, `a6-mem-arena-grow-and-diag.patch` | `krtld/kobj.c`, `vm/hment.c`, `vm/hat_aarch64.h`, Makefiles | `kobj.c`/`hment.c` unchanged pin->HEAD; VM subsystem reworked (MMU takeover) | mixed (build fixes vs. a now-reworked VM path) | **re-evaluate.**  The gcc14 build fixes likely upstream already; the VM-area hunks must be checked against the MMU-takeover rework |

Full-file forks we carry (not patches): `gicthree.c` (3573 L, = upstream
c7cf47a0bb + ~80 L), `dboot_synth_fdt.c` (1521 L, **solnix-invented, no
upstream counterpart**), `efipart.c` (1293 L), and `fakebop.c.orig` (1732 L, a
`.orig` snapshot = upstream af29229ced, not a live fork).

The re-port is smaller than "a full-file GICv3 fork + an ACPI shim pile"
suggested, in two ways and larger in one:

- **GIC fork re-port is small (S), not M.**  Our fork tracks c7cf47a0bb, and
  upstream added exactly one gicthree.c commit since (fb1c22bf28, +57 L).  Our
  ~80-line delta rebases over one well-defined change.
- **fakebop re-port is M.**  Our base af29229ced is exact; upstream added
  ~2-3 commits since (MMU takeover touches fakebop, acpi-root-tab, SMBIOS
  manufacturer).  Our changes rebase over those.
- **The synth-FDT family is the real cost.**  Our multi-region redistributor,
  SPCR quirk, _CRS-in-SSDT and ITS-per-rc logic lives in the invented
  `dboot_synth_fdt.c`, which exists only because the old base lacked an ACPI
  device framework.  Upstream now provides one.  That logic cannot be "applied
  as a patch"; it must be re-expressed against `acpidev` + the SPCR serial-port
  parse.  This is the M-L work.

## 3. The rebase plan (steps, effort S/M/L)

Do not execute from this document.  **Re-check `arm64-gate` HEAD first** and
pin the specific revision you build against; the ACPI stack
(`acpidev`/`acpinex`/`acpiged`) landed 2026-12-01..12-04 and is still moving,
so HEAD at execution time will differ from daf552d5.  Record the chosen rev in
`pkgs/illumos/aarch64/gate.nix` the way 73466454 is recorded now.

1. **Pin the target revision. (S)**  `git -C <arm64-gate-clone> log -1` for the
   current `arm64-gate` HEAD; pick a rev that is not mid-ACPI-series (prefer a
   commit after the last `acpiged` commit lands and the tree builds clean).
   Record the 40-char sha and short sha.  Flag: if the ACPI series is still
   open, wait or pin to the last known-good pre-series commit and plan a second
   smaller rebase once ACPI settles.

2. **Rebuild the cross toolchain + proto. (S-M)**  On our aarch64 builder, run
   the arm64-gate harness at the chosen rev: build cross GCC 14.3 + binutils +
   Solaris ld, `nightly -T aarch64`, produce a fresh `proto/root_aarch64`.
   Re-bank the proto tarball; update `gate.nix`'s URL + sha256 (and the
   `aa64tls` note: the static-TLS rebuilt objects re-derive here).  Mostly
   mechanical; the harness does it.

3. **Re-point `gate.nix` and re-verify eval. (S)**  Swap the proto pin and the
   recorded rev.  `nix eval` the aarch64 package set to confirm it evaluates;
   expect every aarch64 drv hash to change (new proto).

4. **Re-port the clean-patch deltas. (S)**  Apply the deltas that target files
   upstream left unchanged pin->HEAD: `efipart.c` chunked read, `boot_uart.c`
   FR-poll, ENA admin-queue, and the GIC bounded-await (over the one new
   gicthree.c commit).  Verify each still applies; fix fuzz.

5. **Re-express the synth-FDT family onto the upstream ACPI framework. (M-L)**
   This is the real work.  Retire `dboot_synth_fdt.c` and the
   `a6crs-ssdt-scan` / `a6-hw-crs-synth-fdt` / `a6-phandle-synth-fdt` /
   `a6-acpi-handoff` shims.  Re-home onto `acpidev`/`acpinex`/`acpiged`:
   - multi-region redistributor -> upstream MADT/GICR parse
   - SPCR/PL011 AMAZON quirk -> upstream `motherboard-serial-ports-pa`/SPCR
     parse (fakebop af29229ced path + ns16550a 4ec36c5e92)
   - ITS-per-root-complex -> upstream ITS parent-ops
   - _CRS-in-SSDT findings -> acpidev resource handling
   Re-evaluate ECAM on-trap and the VM/kbm hunks against upstream's PCIe `_OSC`
   layer and MMU-takeover rework; drop what upstream now provides.

6. **Re-verify on real Graviton (c6g.metal). (M)**  Redo, against the new base,
   the frontier our docs already proved once (GICv3 init, _CRS/ACPI handoff,
   SPCR console, EFI-loader ZFS read, boot to login).  Negative control:
   confirm the unbounded-await hang reproduces without our GIC patch so the fix
   is credited to a mechanism, not a plausible story.

**Overall effort: L.**  Steps 1-4 are S-M and mostly mechanical; step 5 is the
M-L core; step 6 is M.  The payoff: our carry shrinks from a full-file GIC fork
plus an invented synth-FDT file plus an ACPI shim pile to a small set of
clean, upstreamable patches, and we converge on "be exactly illumos".

### Risk upstream1 named (carry it into execution)

The ACPI stack is days old (2026-12-01..12-04) and still under active
development by Michael van der Westhuizen.  A rebase onto a mid-series HEAD can
land on a half-finished `acpidev`.  Mitigation: re-check HEAD at execution
time, pin a specific settled revision (not "latest"), and record it.  If the
series is still open, pin the last pre-ACPI-series known-good commit and plan a
second, smaller ACPI rebase once it settles.  Budget for the fact that our
synth-FDT re-homing (step 5) is aimed at a moving target.

## 4. The upstreamable set (what to offer, in what form)

Offer the real-Graviton fixes that upstream's QEMU-virt testing cannot
exercise.  Priority order:

1. **Bounded GICv3 redistributor await** (gicthree.c) -- the cleanest and
   highest-value: an unbounded `while (ddi_get32(...) & mask);` on a stuck flag
   is a latent hang for anyone on non-SBSA redistributor hardware, not only
   Graviton.  Clean patch on upstream's current gicthree.c.
2. **ENA admin-queue fixes** (common/io/ena/ena_admin.c) -- file unchanged
   upstream, applies as-is, benefits any illumos on Nitro/EC2.
3. **SPCR/PL011 AMAZON console quirk** -- re-expressed against upstream's SPCR
   serial-port parse; narrowly a Graviton firmware quirk but worth a documented
   quirk hook.
4. **Multi-region redistributor handling** -- once re-homed onto the MADT/GICR
   parse, a generic improvement for any machine with >1 GICR region.
5. **ITS-per-root-complex** -- after re-homing onto upstream's ITS parent-ops.

### How arm64-gate takes contributions

From the clones: arm64-gate (`richlowe/arm64-gate`) is a GitHub-hosted
bootstrap gate; its README (150 L) is build instructions and points only at
IPD 24, with no contribution section.  The kernel lives in
`richlowe/illumos-gate` branch `arm64-gate`, whose `AArch64-README.md` names
the IPD-24 team (Hayashi Naoyuki, Michael van der Westhuizen, Jonathan Perkin,
Andy Fiddaman, Dominik Hassler, Marco van Wieringen, Richard Lowe).  The
aarch64 commits on that branch are authored directly by that team with no
PR-merge commits; the branch tracks illumos master via periodic "Merge branch
'master'" merges.  Core illumos commits that flow in from master carry the
standard `Reviewed by:` / `Approved by:` trailers (the illumos webrev + RTI
process), but the aarch64-specific commits do not -- they are pushed by the
gate maintainers.

Practical contribution path, in order of fit:

- **GitHub PR against `richlowe/illumos-gate` branch `arm64-gate`** -- the
  natural channel while the port lives on that fork.  Address it to the gate
  owner (Richard Lowe) and the relevant author (Michael van der Westhuizen for
  GIC/ACPI).  This is where our GIC and ENA patches should go first.
- **Coordinate with the author before the PR** -- the GIC and ACPI code is
  actively being written by van der Westhuizen; a short note describing our
  real-Graviton findings (the non-SBSA redistributor flags, the 64-region GICR
  layout, the AMAZON SPCR InterfaceType 0x00 quirk) lets him fold them into the
  framework he is building, rather than us racing a parallel version.
- **Upstream illumos proper (webrev + RTI via illumos.org)** -- the ENA
  admin-queue fix touches `common/io/ena`, which is in illumos-gate master, not
  only the aarch64 branch; it belongs in the normal illumos contribution
  process (`https://illumos.org/docs/contributing/`, the "Contributing to
  illumos" guide referenced by the illumos-gate README) once the aarch64 fork
  merges down, or directly if it is architecture-neutral.

No mailing-list patch workflow and no gerrit are in evidence for arm64-gate
itself; GitHub PR + direct coordination with the named maintainers is the fit.

## Appendix: facts this plan rests on (clone 2026-12-07)

- arm64-gate HEAD at clone: daf552d5 (2026-12-04).
- Our proto pin 73466454 is in history; 396 commits to HEAD, 60 touching
  `usr/src/uts/armv8`.
- Our `gicthree.c` fork base = c7cf47a0bb (2026-08-09); upstream added one
  gicthree.c commit since (fb1c22bf28, +57).
- Our `fakebop.c.orig` = upstream af29229ced (2026-08-23), exact.
- `dboot_synth_fdt.c` has no upstream counterpart (solnix-invented).
- `dboot_conf_acpi.c` + `dboot_conf_fdt.c` already existed at the pin
  (correction to the review's "added" claim).
- `boot_uart.c`, `efipart.c`, `kobj.c`, `hment.c`, `ena_admin.c` unchanged
  pin->HEAD (our patches on them apply clean).
- Toolchain unchanged in character: cross GCC 14.3, triple
  `aarch64-unknown-solaris2.11`.
