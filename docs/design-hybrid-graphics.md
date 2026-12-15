# Full hybrid graphics on lixi: the achievable modes, the gaps, and a phased plan

lixi is a muxless ThinkPad X1 Extreme Gen 5: an Intel iGPU (Alder Lake-P, i915)
wired to the internal eDP panel, and an NVIDIA RTX 3080 Ti Laptop (GA103,
nouveau/NVK) wired to the external HDMI port.  The maintainer's goal
(2026-12-15) is full hybrid graphics: drive the external monitor on the dGPU,
also use the dGPU for the internal panel, and switch between the iGPU and the
dGPU like Linux PRIME.  This document scopes that against what solnix/illumos
has today.  It does not implement anything.

The external-monitor first light (the native HDMI modeset and the get_modes
repopulate fix) is already landed on separate lanes.  This plan places those in
the roadmap and scopes the rest: the dGPU rendering the internal panel
(reverse-PRIME), and the switch plus its power policy.

## 1. The topology: muxless, so "dGPU drives the internal panel" is not a mux

lixi has no hardware display mux.  The internal eDP panel is physically wired to
the Intel iGPU's display engine; the external HDMI port is physically wired to
the dGPU's display engine (encoder 47 = TMDS, docs/lixi-dgpu-hdmi-probe.md).
Neither signal path can be rerouted at runtime.  tzmon's dGPU-off logic
(scripts/patches/0005) depends on this exact wiring: condition 5 ("no function
is the console framebuffer") holds precisely because lixi's console is the
iGPU, and the GA103 drives no panel the firmware cares about.  No evidence of a
mux exists anywhere in the sources, and the whole dGPU-power story (tzmon cuts
the slot cold at boot, nouveau powers it on on demand) only makes sense on a
muxless board.  Treat "is there a mux?" as settled: there is not.

So on this hardware, a scan-out engine owns its panel for the life of the boot.
"Use the dGPU for the internal panel" cannot mean the dGPU's display engine
lighting the eDP panel directly; the wires do not reach it.  It can only mean
the dGPU _renders_ the frame and the frame is handed to the iGPU, which
_scans it out_ to the panel.  That is reverse-PRIME (Linux's PRIME output
offload / render offload).  The maintainer's goal #2 reduces to reverse-PRIME,
not a mux switch.  This is not a limitation we chose; it is the board.

### The four modes that are physically possible on this muxless board

| # | Render | Scan out | Panel | What it is | Status today |
|---|--------|----------|-------|------------|--------------|
| a | iGPU | iGPU | internal eDP | the plain desktop | works (COSMIC on iris, daily driver) |
| b | dGPU (one app) | iGPU | internal eDP | per-app offload, frame copied to the compositor | works via G2 (wl_shm CPU copy); G3 (zero-copy PRIME) is the optimisation |
| c | dGPU (whole desktop) | iGPU | internal eDP | reverse-PRIME: the compositor renders on the dGPU, the iGPU scans out | not reached: needs the compositor to render on card1 and reverse-PRIME to card0 |
| d | dGPU | dGPU | external HDMI | direct scan-out on the dGPU's own port | lit at the DRM layer (connected, 4K modes, modeset reaches SETCRTC); the compositor-output wiring is the remaining step |

Mode (a) is the floor and never goes away.  Mode (d) is the external-monitor
case and is proven at the DRM layer.  Mode (c) is the literal reading of goal #2
and is the big unbuilt piece.  Mode (b) already exists per-app and is the proof
that the render-and-copy path works; its zero-copy upgrade (G3) shares the exact
dma-buf machinery mode (c) needs.

A fifth arrangement exists only on the proprietary nvidia stack:
`hardware.graphics.nvidia.extendDesktop` lets cosmic-comp open nvidia-drm's
card1 and drive a monitor on an NVIDIA port, but it copies every frame through
the CPU (card1's GBM is Mesa's kms_swrast; cross-driver PRIME is not ported on
that path) and it precludes CUDA and NVK for that boot.  It is a CPU-copy
stopgap for external output on the proprietary driver, not a route to hybrid,
and this plan does not build on it.  The nouveau/NVK stack is the hybrid route.

## 2. What illumos/solnix has versus needs, per mode

### Cross-driver dma-buf (PRIME): the one bridge, and it points the right way

A dma-buf made by one DRM module is invisible to another, because each module
links its own copy of the OpenBSD drm core.  solnix closes this with a separate
misc driver, `misc/dmabuf` (src/drm-port/dmabuf), a single fd-to-file slot table
that every registered DRM module shares, with a page hand-off: the exporter
pins the buffer and hands the importer the pfns of its pages
(dmabuf_il.h: `dmabuf_il_pageops`, `dmabuf_il_pin`).  OpenBSD's own
`dma_buf_attach` path is `notyet`, so this page hand-off is how foreign pages
cross, not Linux's attach/map_dma_buf.

The direction is fixed and it is the one hybrid needs:

- **nouveau exports.**  nouveau_glue.c registers pageops whose `dpo_pin` calls
  `nouveau_gem_prime_pin` (pins the BO in GART, hands the TTM pages' pfns).  It
  serves export-sync (an implicit-sync fence over the BO's reservation object,
  as DMA_BUF_IOCTL_EXPORT_SYNC_FILE / poll(2)).  nouveau is export-only: it does
  not import a foreign buffer.
- **i915 imports.**  dmabuf/obsd-i915import.patch adds
  `i915_gem_object_get_pages_foreign`: it takes the exporter's pinned pages
  (pinned once at import, held until free, so get_pages cannot fail and the
  exporter cannot move them), binds the object by DMA address only
  (dmabuf_sg.h, no struct vm_page, so no CPU mmap of its own, I915_CACHE_NONE),
  and critically patches intel_fb_bo.c so a framebuffer over a foreign dma-buf
  is accepted **for scan-out, LINEAR layout only** ("a foreign dma-buf scans out
  LINEAR only").  i915 is import-and-scan-out.

So the ported bridge is exactly: **nouveau renders -> exports a dma-buf ->
i915 imports it as a LINEAR scan-out framebuffer.**  That is "dGPU renders, iGPU
scans out", which is both the G3 per-app upgrade (mode b) and reverse-PRIME for
the whole desktop (mode c).  The maintainer's goal #2 lands squarely on the
direction that is already ported.

Note what is *not* ported: the reverse of this bridge (i915 exports, nouveau
imports) does not exist, and neither does a dGPU-direct-scanout-of-the-eDP
path, because the eDP is not wired to the dGPU.  We never need either for this
hardware: the only useful hybrid directions are dGPU-render->iGPU-scanout (the
ported bridge) and dGPU-render->dGPU-scanout-to-HDMI (dGPU-only, no bridge).

### The Wayland consumer side: can cosmic-comp use the imported buffer?

The kernel bridge puts a dGPU-rendered frame into an i915 scan-out framebuffer.
Two consumer questions remain, and they are the real mode-(c) gaps:

1. **Can cosmic-comp be told to render on the dGPU?**  The compositor's render
   device is `COSMIC_RENDER_DEVICE` (= `cfg.drmDevice`, today card0/i915), and
   the cards it may open are `COSMIC_DRM_ALLOW_DEVICES`.  Pointing
   `COSMIC_RENDER_DEVICE` at the nouveau render node and letting the compositor
   scan out on i915 is the smithay "render on one GPU, present on another"
   (multi-GPU) case.  Whether smithay-on-illumos does that cleanly over the
   ported dma-buf path is unproven.  smithay's multi-GPU support exists
   upstream; the gap is whether its dma-buf allocation and import call the
   ported `misc/dmabuf` path (not Mesa's kms_swrast CPU copy, which is what the
   proprietary `extendDesktop` path falls back to).
2. **Does cosmic-comp offer `linux-dmabuf` on lixi?**  On the EC2 compositors it
   did not (gpu-offload-g2.md), which is why G2 uses the wl_shm CPU copy and
   why the dma-buf (G3) path has never run end to end.  lixi is the case EC2
   could not show: a compositor on i915's KMS that _does_ offer the
   `zwp_linux_dmabuf` protocol, where Mesa's EGL takes the drm platform and a
   dma-buf can actually cross.  This must be confirmed on lixi; it is the
   gating unknown for both G3 and mode (c).

### DRM leasing / multi-GPU KMS

No DRM leasing is needed for any mode here.  The iGPU owns KMS for the internal
panel; the dGPU owns KMS for the external HDMI (mode d, modeset=1).  There is no
single surface two drivers modeset at once.  The "multi-GPU" aspect is entirely
render-device selection plus the dma-buf bridge, not shared KMS.

NB the external-monitor DRM master finding (2026-12-15): a standalone
`modetest -s` on the dGPU's HDMI connector returns `Permission denied` on
SETCRTC while cosmic-comp holds DRM master for the session.  This confirms mode
(d)'s remaining step is compositor-driven output (cosmic-comp opens card1 for
its KMS output), not a standalone tool.  The DRM layer is proven; the seam is
the compositor.

### The switch mechanism: no vga_switcheroo, and none is needed

illumos has no vga_switcheroo and no kernel display mux.  On a muxless Wayland
system the "switch iGPU<->dGPU for the internal panel" is not a kernel
operation at all: it is a compositor choice of render device.

- iGPU-render (mode a): `COSMIC_RENDER_DEVICE=card0`, dGPU cut cold.
- dGPU-render (mode c): `COSMIC_RENDER_DEVICE=`card1 (nouveau), dGPU held
  powered, cosmic-comp reverse-PRIMEs each frame to card0 for scan-out.

Because the render device is read from the environment at compositor start, a
switch today means restarting cosmic-comp (log out / log in, or restart the
session) with a different `COSMIC_RENDER_DEVICE`.  A _live_ switch (re-pointing
the render device without a compositor restart) is a smithay feature we would
have to find or add; it is not required for a first working hybrid and should be
deferred.  There is also a coarser switch that fits solnix's model exactly: the
BE.  A nouveau BE (NVK/hybrid) versus the default nvidia/iGPU BE is already a
reboot-to-switch, and the nvidia-vs-nouveau binding is one-driver-per-boot by
hardware and by assertion (gpuprime1 section 2).  So:

- **CUDA <-> NVK/hybrid**: a reboot between BEs (unavoidable; different kernel
  driver bound to the dGPU).
- **iGPU-render <-> dGPU-render within the nouveau/hybrid BE**: a compositor
  restart with a different `COSMIC_RENDER_DEVICE` (feasible first), or a live
  smithay render-device switch (a later nicety).

### Power and thermal for a persistently-on dGPU

Today the dGPU is cut cold at boot by tzmon and powered on on demand through the
shared `_PR3` cold-attach helper (src/drm-port/dgpu-pr3, used by nouveau via
`hardware.graphics.nvidia.pr3` + modules/config/nouveau-up.sh), then parked back
to D3cold 5 s after the last client closes (nouveau N5).  The guard
(site/solnix-nvidia-guard) samples the EC's GPUT every second and SIGSTOPs at
88 C, kills at 91 C, reboots at 93 C; the cold attach is fail-safe (returns the
GPU to cold on any failure, no reboot).

Mode (c) breaks the "park when idle" assumption: if the whole desktop renders on
the dGPU, the dGPU is busy continuously, powered for the length of the session,
and dissipating desktop-render load (not a brief app burst).  This is the
single biggest unproven thermal question in the plan.  The GA103's sustained
thermals under a continuous desktop-render load on this chassis are unmeasured;
the prior crises were a _powered-unmanaged_ GPU (vgatext, no RM), which the cold
attach now avoids, but a _managed, continuously-busy_ GPU is a different load
the EC backstop has never been tested against here.  The power policy for mode
(c) must: keep the GPU in D0 managed by GSP-RM (RM throttles, as on Linux) for
the whole session; keep the guard armed with its SIGSTOP/kill/reboot ladder; and
treat the first mode-(c) session as a supervised thermal bring-up, not a
daily-driver switch.  A sensible default even after it proves out: mode (c) only
on AC, and fall back to mode (a) on battery or at a thermal ceiling.

## 3. The switch, concretely on solnix

There is no single "switch GPU" button to build first.  The switch is layered:

1. **Which dGPU driver (CUDA vs NVK)** -> which BE -> a reboot.  This exists.
2. **Which render device inside the hybrid BE (iGPU vs dGPU)** -> which
   `COSMIC_RENDER_DEVICE` cosmic-comp starts with -> a compositor restart.  This
   is a config/session-env change plus a smithay multi-GPU path that must be
   confirmed on illumos.
3. **External HDMI on the dGPU** -> `nouveauDisplay=true` (modeset=1) in the
   hybrid BE, which is orthogonal to (2): the dGPU scans out its own HDMI
   regardless of which GPU renders the internal panel.

A UX "switch" the maintainer can drive (a Settings toggle or a command) is the
phase-3 deliverable, and it reduces to writing `COSMIC_RENDER_DEVICE` (and the
power policy) and restarting the session, plus arming the dGPU power hold.  Do
not design a kernel mux; there is nothing to mux.

## 4. The phased plan

Each phase states what is done, what is needed, the illumos-specific risks, and
a rough size.  Phases build on proven ground and are independently useful.

### Phase 1 - external monitor on the dGPU (mode d).  DRM layer done.

- **Done**: `_PR3` cold attach (dgpu-pr3) binds nouveau; `nouveauDisplay=true`
  renders modeset=1; the display engine inits; HDMI-A-1 reports connected with a
  valid EDID; dumb-map implemented; the get_modes repopulate fix holds the mode
  list across every probe (29-34 modes incl 3840x2160@60Hz, stable); the modeset
  reaches `setting mode 3840x2160-60.00Hz on connector 46, crtc 64`.
- **Needed**: cosmic-comp must open card1 and treat the dGPU's HDMI connector as
  a desktop output.  A standalone `modetest -s` cannot light it in-session
  (DRM master is held by cosmic-comp: SETCRTC returns Permission denied).  So
  mode (d)'s last step merges into the compositor work: the compositor drives
  the dGPU's KMS output while rendering on whatever device phase 2 settles.
- **illumos risks**: modeset=1 on a mis-probed output can hang the boot (hence
  boot-once); the display engine has run only in the probe, not under a
  compositor; a sleeping monitor reads `unknown` until woken (HPD not asserted),
  a nice-to-have is re-arming HPD on the `_PR3` attach.
- **Size**: small.  The kernel/DRM parts are built; the remaining work is the
  compositor-output wiring (shared with phase 2).

### Phase 2 - reverse-PRIME so the dGPU renders the internal panel (mode c).

- **Done**: the kernel bridge is ported (nouveau export + i915 import +
  i915 LINEAR foreign-fb scan-out, section 2); the G2 per-app copy path is
  proven (dGPU renders, cosmic-comp shows it); NVK, VRAM, GART all work.
- **Needed**:
  1. Prove the G3 zero-copy per-app path on lixi first (it is the same bridge,
     a smaller target than the whole desktop): confirm cosmic-comp offers
     `zwp_linux_dmabuf`, run `nvrun vkcube` _without_ `MESA_VK_WSI_DEBUG=sw` so
     NVK presents a real dma-buf, and confirm i915 imports and composites it with
     no CPU copy.  This closes both runtime gaps (compositor dmabuf, cross-driver
     import) on a single app before trusting the whole desktop to it.
  2. Then the whole-desktop reverse-PRIME: point `COSMIC_RENDER_DEVICE` at the
     nouveau render node and let cosmic-comp scan out on i915, exercising
     smithay's multi-GPU render-on-one / present-on-another over the ported
     `misc/dmabuf` bridge (not the kms_swrast CPU copy).
- **illumos risks** (ranked):
  - The compositor consumer side is the real unknown: smithay's multi-GPU path
    must allocate and import through the ported `misc/dmabuf`, and cosmic-comp
    must offer `linux-dmabuf` on lixi (unproven; EC2 could not show it).  If
    smithay only knows Mesa's GBM import, bridging it to `misc/dmabuf` is extra
    work.
  - LINEAR-only scan-out of the imported buffer: no tiling/compression across
    the bridge, a bandwidth and power cost on a continuously-rendered 4K-class
    desktop.  Measure it; it may bound mode (c) to the internal panel's
    resolution.
  - Implicit sync across drivers: no `dma_resv` crosses; the consumer must wait
    on the export-sync fence (poll(2) / EXPORT_SYNC_FILE) nouveau serves.  A
    missed wait is a tear or a use-before-render.
  - Thermals of a continuously-busy dGPU (section 2), the gating safety question.
- **Size**: medium-to-large.  The kernel bridge is built, so the weight is on
  the compositor/Mesa consumer side and the first end-to-end dma-buf proof,
  plus the supervised thermal bring-up.  Expect the smithay multi-GPU wiring to
  be the bulk of the work.

### Phase 3 - the switch UX and the power policy.

- **Done**: BE-level switch (CUDA vs nouveau) exists; the dGPU power helpers,
  the guard, and the hold mechanism exist.
- **Needed**: a way for the maintainer to switch the internal-panel render
  device within the hybrid BE (first: a command/Setting that rewrites
  `COSMIC_RENDER_DEVICE` and restarts the session; later: a live smithay
  render-device switch with no restart); a power policy for dGPU-render that
  holds the GPU in D0-managed for the session, keeps the guard armed, defaults
  to AC-only, and parks the GPU cold when switched back to iGPU-render.
- **illumos risks**: a live switch depends on smithay support that may not
  exist on this backend; the power hold must not reintroduce a
  powered-unmanaged window (keep RM/GSP managing the whole time).
- **Size**: small-to-medium for the restart-based switch and policy;
  large and deferrable for a live switch.

## 5. NixOS/Linux hybrid, mapped to the solnix/muxless equivalent

How NixOS exposes hybrid graphics, and where illumos lacks the mechanism:

| NixOS / Linux mechanism | What it does | solnix / illumos equivalent | Gap |
|---|---|---|---|
| `hardware.nvidia.prime.offload` (render offload) | per-app: `__NV_PRIME_RENDER_OFFLOAD=1` runs one app on the dGPU, the iGPU composites | `nvrun` on the nouveau BE (G2 today, G3 after phase 2) | the env-var wrapper and the copy path exist; the zero-copy upgrade is the ported dma-buf bridge, unproven on lixi |
| `hardware.nvidia.prime.sync` | the dGPU renders the _whole_ desktop, the iGPU scans out, via DRM PRIME + the proprietary modeset | mode (c): `COSMIC_RENDER_DEVICE`=nouveau + reverse-PRIME over `misc/dmabuf` | the kernel bridge is ported; the compositor multi-GPU consumer and the `linux-dmabuf` offer are the gaps |
| `hardware.nvidia.prime.reverseSync` / reverse-PRIME | dGPU-rendered desktop reaches an iGPU-wired output | the same mode (c); on this board every "dGPU for the internal panel" case is reverse-PRIME | same gaps as sync; there is no separate mux path on a muxless board |
| `vga_switcheroo` / a hardware mux | kernel reroutes a panel between GPUs | none, and not needed (muxless) | no mux exists; "switch" = compositor render-device choice, not a kernel op |
| NixOS `specialisations` (a boot entry per GPU mode) | pick the GPU config at the boot menu | solnix BEs: a CUDA BE and a nouveau/hybrid BE, `beadm activate` | present and arguably cleaner; the direct analog of specialisations |
| `hardware.nvidia.powerManagement` (RTD3, D3cold) | power the idle dGPU off through the root port's `_PR3` | `nvidia.rtd3` (nvidia) and `nvidia.pr3` (nouveau) over the shared dgpu-pr3 helper | present and proven on lixi for the on-demand case; the _continuous_ dGPU-render power policy is new (section 2, phase 3) |
| `nvidia-drm.modeset=1` + the proprietary stack scanning out the dGPU's ports | external monitor on the dGPU | `nouveauDisplay=true` (nouveau modeset=1), phase 1 | present; DRM layer proven.  The proprietary `extendDesktop` path also exists but copies through the CPU and is not the hybrid route |

The honest summary of where illumos lacks a Linux mechanism, and its cost:

- **No vga_switcheroo / mux.**  No cost: the board is muxless, so Linux would not
  use a mux here either.  The switch is a compositor render-device choice on
  both OSes.
- **Cross-driver dma-buf is ported but one-directional and LINEAR-only.**  Linux
  does tiled/compressed cross-driver PRIME; solnix's bridge scans out LINEAR
  only, a bandwidth/power cost to measure.  Widening it (tiling/modifiers across
  the bridge) is real kernel work, deferred until phase 2 shows it is needed.
- **The compositor multi-GPU consumer is the unproven seam, not the kernel.**
  Linux's smithay/Mesa path is mature; on illumos it has never run the dma-buf
  present path (EC2 compositors offered no `linux-dmabuf`).  The cost here is
  confirming and, if needed, wiring smithay's multi-GPU allocation/import to the
  ported `misc/dmabuf` rather than Mesa's kms_swrast CPU fallback.  This is the
  largest uncertain cost in the plan.
- **No live render-device switch yet.**  Linux can re-point PRIME per-app at
  runtime; solnix switches the whole-desktop render device by restarting the
  compositor.  A live switch is a smithay feature to find or add, deferred.

## What this plan commits to, and what it does not

- It commits to the muxless reading of goal #2: "dGPU drives the internal panel"
  = reverse-PRIME (dGPU render -> i915 scan-out), the direction the kernel bridge
  already serves.  It does not promise a mux that the board does not have.
- It sequences external-monitor (mode d, DRM layer done) -> reverse-PRIME
  (mode c, the big piece, gated on the compositor consumer and the thermals) ->
  the switch UX and power policy (phase 3).
- It does not promise mode (c) is safe on the GA103 under continuous
  desktop-render load; that is the gating thermal unknown and the first mode-(c)
  session is a supervised bring-up, not a daily-driver default.
- Every dGPU bring-up remains a supervised boot-once BE with the thermal guard
  and dump armed, per docs/lixi-nvk-first-frame.md and docs/lixi-dgpu-hdmi-probe.md,
  until each phase has run on lixi.
