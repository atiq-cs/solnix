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

## 0. The 2026-12-24 bring-up result, and what it changes (read this first)

> **Correction, 2026-12-26.  Read this before the rest of section 0.**  This section says
> the laptop was hard-powered-off by the EC, faster than a temperature ramp the guard could
> catch, and builds its ranking of options on that.  The laptop's own logs say otherwise.
>
> - /var/adm/messages for 2026-12-22 shows two power-offs, both ORDERLY and both ours:
>   tzmon read `\_TZ_.THM0` at 128 C three times and powered off through init (BE
>   solnix-106 at 11:38:15 EST, 27 s after nouveau's `pr3: on`; BE solnix-105 at 11:39:56,
>   12 s after).  THM0 is the CPU zone, and 128 C is not a temperature: `_TMP` returns
>   `_CRT` when the EC raises its TSL3 alarm level (scripts/patches/0002).
> - The dGPU's own sensor (EC GPUT) never passed 79 C that day (the nvidia-guard log).
> - The same alarm fired, without a dGPU power-on that day, at boot on 11-23, 11-25, and
>   12-11, each time clearing after one or two readings.
> - The laptop was on the `performance` power profile (`cpupm disable`), which holds every
>   core at its top P-state: idle, the CPU package read 92 to 98 C.  On `balanced` the same
>   idle desktop reads 63 to 67 C (measured 2026-12-25 and again 2026-12-26).
> - On 2026-12-26 BE solnix-105 ran with the dGPU powered and the HDMI connector reporting
>   the monitor (connected, output disabled) for 19 minutes with no alarm: GPUT 55 to 64 C,
>   THM0 64 to 69 C once on `balanced`.
>
> - That same boot spent its first 10 minutes with the dGPU powered on the `performance`
>   profile, THM0 at 96 C, and raised no alarm either.  It was a cold start after hours
>   powered off.  Both alarms of 2026-12-22 came on warm reboots, seconds apart.
>
> So what is established: both power-offs were tzmon acting on the EC's CPU-zone alarm,
> within 12 and 27 s of the dGPU powering on, on a machine that was already hot.  A hot CPU
> plus a powered dGPU does not always raise it (the cold start above), so what the EC's
> alarm level actually keys on is not known.  What is NOT established: that the dGPU
> driving a head overheats anything.  Nobody has enabled the
> HDMI output with the CPU cool.  That supervised test comes before the GSP power-limit
> work (option A below), and may make it unnecessary.  The facts in 0.1 about what nouveau
> can and cannot control on a GSP GPU stand; the "EC hard cut" account and the urgency
> drawn from it do not.

The original plan (sections 1-5, written 2026-12-15) sequenced the external
monitor as phase 1 on the dGPU's own HDMI port (mode d), treating the dGPU's
sustained thermals as "the single biggest unproven thermal question" but a
question the thermal guard's SIGSTOP/kill/reboot ladder would hold.  A
supervised bring-up on lixi on 2026-12-24 settled that question, and the answer
changes the ranking: driving a single external head on the dGPU (the
extendDesktopNouveau path, and the proprietary extendDesktop path BE 103/104
used) HARD-POWERED-OFF the laptop the moment the monitor was enabled, and the
laptop would not restart until it had cooled.  This was not the guard's
orderly reboot at 93 C; it was the EC's own hard cut, and it fired faster than
the GPU-junction-temperature ramp the guard was built to catch.

This section characterizes why that happens, re-derives the three real options
from the evidence, ranks them, and names the one cheap probe that decides the
winner.  Sections 1-5 remain the detailed design and are accurate on topology,
the dma-buf bridge, and the compositor seam; read section 0 as the correction
to their phase ORDER and to their optimism about mode (d)'s thermal safety.

### 0.1 The thermal root: the GA103 is a GSP-RM GPU, so nouveau cannot throttle it

The decisive hardware fact, confirmed from the nouveau source this session:
the GA103 is a GSP (GPU System Processor) GPU, and on GSP GPUs the firmware
owns clock, voltage, power and thermal management, not the driver.  In the
nouveau tree this is visible directly.  The per-chip subdev table for the GA103
(nv173_chipset in
src/drm-port/nouveau/linux/drivers/gpu/drm/nouveau/nvkm/engine/device/base.c)
wires .gsp = ga102_gsp_new but has NO .clk, NO .therm, NO .volt, NO .iccsense,
and NO .pmu entry.  The clk subdev tops out at Pascal (clk/ ships gf100 through
gp10b; there is no ga10x, ad10x, tu10x or gv100 clock driver), and the therm
subdev tops out at gp100.  There is no perf subdev in the tree at all.

So on this GPU nouveau physically cannot: set a clock, force a pstate, cap a
voltage, read GPU power draw, or drive the fan.  Every one of those is a
GSP-RM firmware operation.  The GSP RPC enumeration
(nvkm/subdev/gsp/rm/r535/nvrm/rpcfn.h) does DEFINE the firmware calls that
would set a limit (CTRL_PERF_LIMITS_SET_STATUS_V2 = 172, CTRL_PERF_BOOST = 92,
CTRL_PERF_RATED_TDP_SET_CONTROL = 152), but stock nouveau NEVER INVOKES any of
them: they appear only in the enum header, with no caller anywhere in the
driver.  nouveau brings the GSP up with firmware defaults and lets it manage
itself; it never asks the GSP to run at a lower limit.  (The thermal guard's
own comment states this correctly: "GA103 under nouveau has no therm or clk
subdev: the GSP firmware throttles by itself, as it does under nvidia's RM.")

Two consequences follow, and they are the crux of the whole design:

1. The dGPU's only two OS-reachable power states on this hardware are D3cold
   (slot cut, 0 W, the tzmon/rtd3 park) and D0-GSP-managed (the GPU running at
   whatever the GSP firmware's default limits allow).  There is no
   OS-controllable in-between: no "D0 at a 300 MHz display clock with the 3D
   engines gated."  The headless D3cold park works beautifully (kstat
   nouveau:0:pm shows offs 12 / ons 11 / d3cold 1 this session; the GPU draws
   nothing when no client holds it) precisely because it is the slot-cut path,
   not a low-power-but-on path.

2. GSP self-throttling targets the GPU JUNCTION temperature (RM's Linux target
   on this exact chassis is 87 C, per nvidia-smi 2026-11-17), on the GPU's own
   thermal time constant.  It does NOT know, and does not manage to, the
   LAPTOP's shared power and skin-temperature budget.

### 0.2 Why one external head shuts the laptop down when idle-D3cold is fine

The hard power-off is not a GPU-overtemperature event on the junction sensor;
if it were, the guard (sampling dgputemp:0:ec:gput_C at 1 Hz, with its
88/91/93 C ladder below the ~95 C EC cut) would have caught the ramp.  It is a
chassis-level trip by the embedded controller (EC), and three facts explain it:

- The GA103 in D0 with its display engine lit is drawing tens of watts
  CONTINUOUSLY (the display engine, the memory interface at full clock to feed
  a 4K scanout, and the GSP, none of which the OS can downclock).  That load
  stacks on top of an i9-12900H whose package alone can pull 45-115 W.  lixi
  runs on AC this session (kstat acpi_drv:0:power "system power AC"), but the
  X1E Gen5's chassis cooling and its EC power budget are sized for ONE of
  {sustained CPU turbo, sustained dGPU}, not both at once plus a cold-start
  display bring-up surge.

- The EC enforces that shared budget itself, in firmware, with a hard cut.  The
  OS cannot see the trip coming: there is NO skin-temperature, package-power,
  or VRM-current kstat exposed on lixi (the only EC sensor the OS reads is
  gput_C, the GPU junction temp, which reads -1/unreadable through a slot
  power-cycle).  The guard was designed around a GRADUAL junction-temp ramp
  (it measured ~4 C/min unmanaged, and 1.0-1.6 C/s after an RM shutdown); a
  power/skin-budget trip is effectively instantaneous and junction-temp
  independent, so the guard's ladder never gets a sample to act on.

- GSP self-throttling cannot prevent it either: the GSP throttles to keep the
  GPU junction under ~87 C on the GPU's own time constant, which is the wrong
  variable and the wrong clock.  The chassis can trip on combined power or skin
  temperature while the GPU junction is still well under 87 C.

The honest conclusion: on the X1E Gen5, continuously powering the dGPU to scan
out a display is a CHASSIS-POWER problem, not a GPU-junction-temperature
problem, and neither the GSP nor any OS-side guard nouveau can build today has
a lever that reaches it.  The one lever that would, a hard cap on the dGPU's
sustained power (an RM CTRL_PERF_RATED_TDP_SET / CTRL_PERF_LIMITS_SET RPC to
the GSP, forcing a low power state the moment the GPU comes up), is unbuilt and
unvalidated code against undocumented NVIDIA control structures.  See option A.

### 0.3 The three options, re-derived and ranked

Three architectures can put pixels on an external monitor on this board.  Rank
them by (thermal safety x achievability x effort):

**Option A - dGPU scanout, power-capped via a new GSP RPC.**  Drive the
external head on the dGPU (mode d), but force the GSP to hold the GPU at a low
power/clock state for the whole session so the chassis budget is never
exceeded.  THERMAL SAFETY: unknown and unlikely to be sufficient (even a
power-capped GPU scanning out 4K draws more than D3cold's 0 W, and the surge at
display bring-up is what tripped the EC; a cap set after the engine is already
lit may be too late).  ACHIEVABILITY: requires writing and validating new GSP
perf-limit RPC code (CTRL_PERF_RATED_TDP_SET_CONTROL /
CTRL_PERF_LIMITS_SET_STATUS_V2) from scratch, against NVIDIA control structs
nouveau does not currently marshal, with the only test rig being the daily
driver that hard-cuts on error.  EFFORT: high and high-risk.  VERDICT: not
achievable with the current nouveau port, and even if built, thermally
unproven and possibly insufficient.  NOT recommended as a path to a working
external monitor; it is at best a research spike.

**Option B - reverse-PRIME, dGPU renders the internal panel (mode c).**  This
is the maintainer's goal #2 and the subject of sections 2-4; it does NOT light
an external monitor (the external port is on the dGPU and reverse-PRIME feeds
the iGPU's eDP).  It carries the SAME chassis-power exposure as option A: the
dGPU is powered and busy continuously for the session, rendering the whole
desktop, which is a HEAVIER sustained load than option A's scanout-only.  So
reverse-PRIME is thermally at least as dangerous as mode (d) and is gated on
the same unsolved chassis-power problem.  It remains a worthwhile long-term
goal (and the dma-buf bridge for it is already ported, section 2), but it is
NOT the external-monitor answer and it is NOT safe to bring up until the
chassis-power question is solved.  Deferred behind option C.

**Option C - external monitor on the iGPU via USB-C DP-alt.**  If one of lixi's
USB-C ports presents DisplayPort-alt-mode DIRECTLY to the Intel iGPU's Type-C
DDI (the standard Intel ADL-P path, driven entirely by i915's own FIA/IOM MMIO
handshake, no OS Thunderbolt driver involved in the video path), then the
external head runs ENTIRELY on the iGPU.  THERMAL SAFETY: complete, the dGPU
stays in D3cold the whole time, exactly as it does for the plain internal-only
desktop today.  ACHIEVABILITY: depends on one unverified routing fact (0.4
below); if DP-alt routes to the iGPU, the display path is i915 code that is
already compiled and whose internal panel already works.  EFFORT: low if the
routing is iGPU-sourced (at most an in-tree i915 power-well / connect-sequence
fix; see docs/lixi-usbc-dpalt-i915-diagnosis.md note A); large if it is not
(then the external monitor requires the TB4 DP-tunnel, a multi-week port).
VERDICT: the ONLY thermally-safe external-monitor path, and cheap to pursue IF
the routing cooperates.  This is the recommended path, gated on the 0.4 probe.

Ranking: **C >> A, and C before B**.  C is the only option that is both
thermally safe and potentially cheap; A is unsafe and expensive; B is a
separate (non-external-monitor) goal that shares A's unsolved thermal problem.

### 0.4 THE decider: does lixi's USB-C DP-alt route to the iGPU or the dGPU?

Everything above hangs on one measured fact, and it is NOT yet measured.  The
read-only i915 connector enumeration on lixi this session shows i915 DOES
register the Type-C display outputs:

    eDP-1       connected       (the internal panel)
    HDMI-A-1    disconnected    (a VBT-declared combo port; the native HDMI
                                 jack is dGPU-wired, so this i915 connector is
                                 the phantom one)
    DP-1 .. DP-4 disconnected   (the four ADL-P Type-C DDI ports, TC1-TC4)

The presence of DP-1..DP-4 is the important new data: i915 has four Type-C DDI
connectors ready, and the solnix i915 build already compiles the full ADL-P
DP-alt path (intel_tc.c adlp_tc_phy_ops, the FIA ownership handshake, the TC
HPD live-status reads; see docs/lixi-usbc-dpalt-i915-diagnosis.md).  On Intel
ADL-P the DP-alt VIDEO path is driven by i915's own MMIO handshake with the
on-SoC IOM; no OS Type-C/UCSI/TCPC/Thunderbolt driver takes part in it.  So IF
a USB-C monitor's DP-alt lanes are wired to the iGPU's TC DDI, plugging it in
flips one of DP-1..DP-4 to connected with no new driver at all.

This is distinct from, and must not be confused with, the TB4-tunneled path
that is blocked on the un-ported Maple Ridge controller
(docs/design-usb4-thunderbolt-port.md).  That blockage is about USB DATA and
TB4-TUNNELED DisplayPort, which do need the connection manager.  DP-alt-DIRECT
to the iGPU is a different physical wiring that bypasses the TB4 controller for
video entirely.  On many Intel laptops some USB-C ports are DP-alt-to-iGPU and
others are TB4/TBT-alt; which of lixi's ports are which is the open question.

Prior art tempers the odds of a clean win.  Two earlier sessions (2026-12-12)
plugged a USB-C monitor and found i915 saw NO external sink at all, not even on
the Type-C connectors.  That does not settle the routing (the checks were not
run as a systematic per-port plug/no-plug diff, and a dock in the path can mask
what the IOM sees), but it means the likely outcome is one of two, not a
guaranteed "it just works": either lixi's USB-C ports are NOT DP-alt-to-iGPU
(TBT-alt only, so the external monitor needs the TB4 DP tunnel), or they are but
the solnix i915 is not completing the Type-C detect because the TCSS cold
power-well is not taken (docs/lixi-usbc-dpalt-i915-diagnosis.md note A, an
in-tree fix).  The probe below distinguishes them by reading the TCSS_DDI_STATUS
value: 0xffffffff on the plugged port means TCCOLD (the power-well fix), a valid
value with ALT/READY clear means no DP-alt sink on that port (wiring).

The probe that answers it is already written: run
docs/lixi-usbc-dpalt-i915-diagnosis.md steps 0b, 1, 2 and 4 TWICE (nothing
plugged, then the monitor on each USB-C port in turn), read-only, with the
maintainer at the machine, and diff:

- A USB-C port that flips a DP-N connector to connected, OR sets a DP-alt HPD
  live bit (GEN11_DE_HPD_ISR bit 16-19) / TCSS_DDI_STATUS READY+ALT, is
  DP-alt-to-iGPU => OPTION C IS VIABLE and that port is the thermally-safe
  external-monitor path.  If READY+ALT is set but the connector stays
  disconnected, it is an in-tree i915 connect/EDID or power-well fix
  (lixi-usbc-dpalt-i915-diagnosis.md note A), still cheap.
- If NO USB-C port ever sets a DP-alt bit, and the monitor only ever appears as
  TBT-alt (or not at all until the TB4 controller is driven), then DP-alt is
  NOT iGPU-routed on this board, and the external monitor requires the TB4 DP
  tunnel (option C collapses into the TB4 port, phase (e) of
  docs/design-usb4-thunderbolt-port.md).

This one plug/no-plug register diff is the highest-value next action in the
whole hybrid-graphics effort: it is cheap, read-only, and it decides whether
the external monitor is a near-term in-tree i915 fix (option C viable) or a
multi-week TB4 port (option C collapses to the TB4 track).

### 0.5 The recommended phased order (revising section 4's order)

0. **Run the 0.4 DP-alt routing probe on lixi (with the maintainer).**  Cheap,
   read-only, decides everything downstream.  Deliverable: which USB-C ports,
   if any, are DP-alt-to-iGPU.
1. **If C is viable: land the i915 USB-C DP-alt external monitor.**  Either it
   already works on a forced probe (then wire HPD/connector-poll so it
   auto-detects on hotplug) or it needs the in-tree TCSS power-well / connect
   fix (note A).  Thermally safe, no dGPU.  This is the external-monitor
   SOLUTION for the X1E Gen5 if the routing cooperates.
2. **In parallel, run the TB4 SW-CM-vs-FW-CM go/no-go probe**
   (docs/design-usb4-thunderbolt-port.md section 6).  It is needed for USB-C
   ethernet/data regardless, and it becomes the external-monitor path too if
   step 0 shows DP-alt is NOT iGPU-routed.  Scope is multi-week either way;
   the probe sizes it within ~3-10x.
3. **Defer the dGPU display entirely (options A and B) until the chassis-power
   problem has an answer.**  Neither mode (d) nor reverse-PRIME is safe on this
   chassis today, and nouveau has no power-cap lever to make them safe.  Treat
   a GSP perf-limit RPC (option A) as a research spike, not a product path, and
   only on an EXTERNAL (non-lixi) GSP GPU where a hard-cut does not cost the
   daily driver.  Reverse-PRIME (option B / mode c) stays the long-term goal
   its sections describe, bring it up only after the chassis-power question is
   understood, on AC, supervised.

What each step unblocks: step 0 unblocks the choice between a cheap i915 fix
and the TB4 port; step 1 delivers the external monitor with zero dGPU thermal
risk; step 2 delivers USB-C ethernet (and the external monitor, if step 0
forces it); step 3 is the research track that could eventually make the dGPU
display safe, but is not on the critical path for a working external monitor.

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

NB (2026-12-24): section 0.5 SUPERSEDES the phase ORDER below after the lixi
bring-up.  The phases here remain accurate as descriptions of each piece of
work, but mode (d) first (phase 1) is no longer the recommended order: driving
the dGPU display hard-cut the laptop (section 0.2), so the external monitor now
goes through the iGPU USB-C DP-alt path (option C, section 0.3-0.4) when the
routing allows, and the dGPU-display phases below are deferred behind the
chassis-power question (section 0.5 step 3).  Read sections 0 then 4.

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
