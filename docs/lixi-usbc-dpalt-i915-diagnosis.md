# lixi USB-C / Type-C DP-alt i915 runtime diagnostic probe set

## Findings (source review, before any on-lixi probe)

The premise that solnix's i915 lacks the Type-C DP-alt bring-up is wrong.  solnix
does not vendor i915; it compiles OpenBSD's inteldrm (sys/dev/pci/drm, pinned rev
37a498de), 391 .c files from files.drm, and that set includes
display/intel_tc.c with the complete Alder Lake-P Type-C DP-alt path:
adlp_tc_phy_ops (selected for display ver 13), the modular-FIA params, the IOM
readiness read (TCSS_DDI_STATUS), the HPD live-status reads (GEN11_DE_HPD_ISR and
SDEISR), the DDI_BUF_CTL PHY-ownership take, and the FIA safe-mode handshake
(PORT_TX_DFLEXDPCSSS).  intel_ddi.c handles alderlake_p + Type-C explicitly.  The
HPD pin tables and the TC HPD detection-enable path are present, and the illumos
MSI interrupt (obsd-compat pci_intr_establish -> ddi_intr_add_handler +
ddi_intr_enable) is the same path eDP-1 already works through.  lixi's iGPU
8086:46a6 is in the PCI id table as Alder Lake-P.

So there is no i915 driver to port.  On Alder Lake-P the USB-C lane mux is switched
by the on-SoC IOM firmware, and i915 drives the FIA ownership/safe-mode handshake
over MMIO; no OS Type-C/UCSI/TCPC driver takes part in the iGPU DP-alt video path
(this holds on Linux i915 too).  The problem is therefore a runtime one, visible
only on lixi: what the live hardware status registers report when the monitor is
on a USB-C port.  The probe set below reads exactly those registers, read-only,
against the running i915, and maps each outcome to a cause (and to whether a code
fix is warranted).  Note also that the solnix i915 build defines no DRMDEBUG, so
__drm_debug is 0 and all drm_dbg output is silent; "i915 logs nothing about TC
ports" is a logging default, not evidence the TC path failed.

--------------------------------------------------------------------------------

For ORCH to run READ-ONLY on lixi (ThinkPad X1E Gen5, i9-12900H, iGPU 8086:46a6
Alder Lake-P, display IP ver 13).  Every probe here is a register READ or a
connector-detect PROBE.  None powers a GPU on/off, none writes a GPU register,
none can wedge the iGPU the way the nouveau dGPU work could.  eDP-1 (the internal
panel) stays up throughout.

Background, already established from source (/scratch/solnix/tcdp1/obsd-drm, the
OpenBSD inteldrm rev 37a498de solnix compiles): the ADL-P Type-C DP-alt code is
present and compiled.  The mux is driven by i915's own FIA MMIO + the on-SoC IOM
firmware; no OS Type-C/UCSI/TCPC driver is involved.  So this is a RUNTIME
question: when the monitor is on a USB-C port, what do the live hardware status
registers say?

IMPORTANT about "i915 logs nothing about TC ports": that is EXPECTED and tells us
nothing.  The solnix i915 build does not define DRMDEBUG, so the global
`__drm_debug` is 0 and EVERY drm_dbg_*/drm_dbg_kms call is suppressed (the TC
connect/ready/TCCOLD messages included).  Do not read silence as "the TC path
didn't run".  The REGISTER READS below (steps 1-2) are the reliable signal;
step 3 raises __drm_debug so the messages appear, but if that write can't resolve
the symbol, the register values alone decide it.

Run the whole set TWICE: once with NOTHING on the USB-C ports, once with the
monitor plugged into the USB-C port the maintainer uses.  Diff the two.  Note
WHICH physical USB-C port (left-rear, left-front, right) the monitor is on.

--------------------------------------------------------------------------------
## 0.  Preconditions / orientation (no monitor needed)

### 0a.  Get the BAR0 register base the driver mapped (the RELIABLE way)

The i915 MMIO probes below read `uncore.regs + offset`, where `uncore.regs` is
the kernel VA i915 bus_space_map'd BAR0 to.  Get it from the driver, do not guess
a physical address.  The softstate `i915_il_state` holds one `struct i915_il` per
instance; its `il_self` member IS the OpenBSD `struct drm_i915_private *`; the
register VA is `dev_priv->uncore.regs`.

```
mdb -k
> *i915_il_state::walk softstate | ::print struct i915_il il_self
```
Take the il_self pointer (call it $SELF) and read the uncore regs VA:
```
> $SELF::print struct drm_i915_private uncore.regs
```
Call that VA $REGS.  If mdb lacks the i915 CTF (no struct members), fall back to
the physical BAR0:
```
prtconf -v | sed -n '/pciex8086,46a6/,/^$/p' | grep -iE 'assigned-addresses|reg'
```
The 16 MB memory BAR at function 0 is BAR0/GTTMMADR.  Record its 64-bit physical
base as $BAR0 (arnold had 0x60_4a000000; lixi's WILL differ -- read it).  Then
read device memory physically with mdb's physical-space modifier:
```
> <phys-addr>::print -p    # or the 'p' space: e.g.  604a044470::X ,p
```
Use whichever your mdb supports; prefer the $REGS VA path -- it is a plain kernel
read and always works.  Below, each probe gives the offset; the absolute read is
`<$REGS + offset>/X` (VA path) or `<$BAR0 + offset>` in physical space (fallback).

### 0b.  Enumerate the i915 connectors and map DP-N -> port -> TC index
```
modetest -M i915 -c | sed -n '/Connectors:/,/Encoders:/p'
```
Record every connector id/name and its "connected/disconnected" + encoder.
eDP-1 should be connected.  DP-2, DP-3, DP-4 are the four TC DDI ports (TC1..TC4).
NB: the DRM "DP-N" number is a global counter, NOT the TC index.  To get the TC
index per connector, walk the driver (see 0c); or just read all four
TCSS_DDI_STATUS slots in step 2 and match by which one changes when you plug in.

### 0c.  (optional, firmer mapping) which encoder/port each DP-N connector is
```
modetest -M i915 -c | awk '/^[0-9]+/{print}'   # connector -> encoder id
modetest -M i915 -e | awk '/^[0-9]+/{print}'    # encoder id -> crtc/possible
```
The port letter is in the kernel; if you have mdb with the i915 CTF, you can also:
```
mdb -k
> ::walk softstate i915 | ::print struct i915_il   (confirm instance)
```
If the driver struct walk is awkward, skip it -- step 2 reads all four TC slots,
so the mapping falls out of the data.

--------------------------------------------------------------------------------
## 1.  HPD live status in the interrupt status registers (is the sink seen?)

These are the exact registers adlp_tc_phy_hpd_live_status reads.  All offsets are
ADL-P-correct (from intel_display_regs.h at the pinned rev).  TC1..TC4 map to
_HPD_PIN_TC index 0..3.

Read (VA path: `<$REGS + offset>/X`; the absolute offsets are what matter):

```
mdb -k
> <$REGS+0x44470>/X      # GEN11_DE_HPD_ISR  -- CPU-side TC + TBT HPD live
> <$REGS+0xc4000>/X      # SDEISR            -- PCH-side (ICP) TC + combo HPD live
```
(If using the physical fallback, the absolute address is $BAR0+0x44470 etc.,
read in mdb's physical space.)

### Bit layout of GEN11_DE_HPD_ISR (0x44470):
- bit 16 = TC1 DP-alt HPD live,  bit 17 = TC2,  bit 18 = TC3,  bit 19 = TC4
  (GEN11_TC_HOTPLUG = REG_BIT(16 + idx))
- bit 0  = TC1 TBT HPD live,      bit 1 = TC2,   bit 2 = TC3,   bit 3 = TC4
  (GEN11_TBT_HOTPLUG = REG_BIT(0 + idx))

### Bit layout of SDEISR (0xc4000), ICP PCH:
- bit 24 = TC1 HPD,  bit 25 = TC2,  bit 26 = TC3,  bit 27 = TC4
  (SDE_TC_HOTPLUG_ICP = REG_BIT(24 + idx))
- bit 16..19 = combo DDI A..D HPD (eDP etc.; a sanity anchor)

### MEANING:
- Plugged, DP-alt bit SET (e.g. DE_HPD_ISR bit 16/17/18/19 == 1, OR SDEISR bit
  24..27 == 1) => **the hardware sees a DP-alt sink on that TC port.  HPD fires.**
  The problem is then downstream (detect/EDID/connect), go to step 2+3.
- Plugged, ALL TC DP-alt bits CLEAR (unchanged from the unplugged read) =>
  **the sink is NOT seen by the display engine.**  Either the physical port is
  not DP-alt-wired to the iGPU (step 4), or the IOM hasn't switched the mux (step
  2 TCSS_DDI_STATUS will show TCCOLD / not-ready), or TC HPD detection was never
  enabled (step 1b).
- If the TBT bit is set but the DP-alt bit is not: the sink came up as a
  Thunderbolt-alt sink, not DP-alt -- different path, and it means the port is a
  TBT port.

### 1b.  Is TC HPD detection even enabled? (rules out "setup never ran")
```
> <$REGS+0x44038>/X      # GEN11_TC_HOTPLUG_CTL  -- TC HPD enable bits
> <$REGS+0x4447c>/X      # GEN11_DE_HPD_IER      -- TC/TBT HPD IRQ enable
> <$REGS+0x44474>/X      # GEN11_DE_HPD_IMR      -- 0 = unmasked (enabled)
```
GEN11_HOTPLUG_CTL_ENABLE(pin) = (8 << (idx*4)); so each TC port's enable nibble is
at bits [idx*4 .. idx*4+3], value 0x8 when enabled.  TC1 nibble = bits 0-3, TC2 =
4-7, TC3 = 8-11, TC4 = 12-15.
MEANING: if GEN11_TC_HOTPLUG_CTL reads 0 (no enable nibbles) => gen11_hpd_irq_setup
never ran on this i915 => a solnix init-ordering bug (code fix: call the hpd setup
/ intel_hpd_init on attach or resume).  If the enable nibbles are 0x8 and IER has
the TC bits set and IMR has them clear => detection IS enabled; a clear live bit
then means the sink genuinely isn't presented.

--------------------------------------------------------------------------------
## 2.  TCSS_DDI_STATUS -- IOM mux/PHY readiness (the decisive register)

This is what adlp_tc_phy_is_ready reads.  There is one per TC port; read all four:
```
> <$REGS+0x161500>/X     # TCSS_DDI_STATUS(TC1)
> <$REGS+0x161504>/X     # TCSS_DDI_STATUS(TC2)
> <$REGS+0x161508>/X     # TCSS_DDI_STATUS(TC3)
> <$REGS+0x16150c>/X     # TCSS_DDI_STATUS(TC4)
```
(address = 0x161500 + tc*4, tc = 0..3, from _PICK_EVEN.)

### Bit layout:
- bit 0  = HPD_LIVE_STATUS_ALT  (DP-alt sink live)
- bit 1  = HPD_LIVE_STATUS_TBT  (TBT-alt sink live)
- bit 2  = READY                (IOM says display may take PHY ownership)
- bits 25-28 = PIN_ASSIGNMENT   (the DP-alt pin assignment the IOM selected)

### MEANING (per slot):
- value == 0xffffffff  => **TCCOLD**: the whole TCSS/IOM block is powered down.
  adlp_tc_phy_is_ready returns false ("PHY in TCCOLD, assuming not ready").  This
  is the prime suspect for a code gap: the TC-cold power well is not being taken
  on solnix, so the detect path reads 0xffffffff and bails before ever looking at
  the sink.  ROOT CAUSE X -> a power-well / tc_cold_block omission in the solnix
  obsd port (fixable in-tree: ensure intel_display_power_get on the cold-off
  domain actually powers the TCSS well; see note A below).
- READY set (bit2=1) AND HPD_LIVE_STATUS_ALT set (bit0=1) => the IOM switched the
  mux, a DP-alt sink is present, and display may own the PHY.  If the connector is
  STILL disconnected in modetest, the bug is in the connect/ownership/EDID steps
  (step 3), not the mux.
- READY set, HPD_LIVE_STATUS_ALT clear, TBT clear, pin-assignment 0 => the port is
  powered and the IOM is ready but NO sink is on it (wrong physical port, step 4).
- READY clear but not 0xffffffff => the IOM has not finished / won't switch;
  suspect the physical port isn't DP-alt (step 4) or a firmware/port issue.

Also read the FIA copies (what read_pin_configuration / tc_phy_load_fia_params use).
ADL-P uses MODULAR FIA: 2 TC ports per FIA instance.  TC1+TC2 live on FIA1
(base 0x163000, idx 0 and 1); TC3+TC4 live on FIA2 (base 0x16E000, idx 0 and 1).
So read BOTH FIA instances:

```
# FIA1 (TC1 = idx0, TC2 = idx1):
> <$REGS+0x1638a0>/X     # PORT_TX_DFLEXDPSP(FIA1)   0x163000 + 0x008A0
> <$REGS+0x163894>/X     # PORT_TX_DFLEXDPCSSS(FIA1) (NOT_SAFE / safe-mode bits)
> <$REGS+0x163890>/X     # PORT_TX_DFLEXDPPMS(FIA1)  (PHY mux status)
# FIA2 (TC3 = idx0, TC4 = idx1):
> <$REGS+0x16e8a0>/X     # PORT_TX_DFLEXDPSP(FIA2)   0x16E000 + 0x008A0
> <$REGS+0x16e894>/X     # PORT_TX_DFLEXDPCSSS(FIA2)
> <$REGS+0x16e890>/X     # PORT_TX_DFLEXDPPMS(FIA2)
```
Per-register bit index is the phy_fia_idx (0 for TC1/TC3, 1 for TC2/TC4), NOT the
tc_port number:
- DFLEXDPSP: DP_PIN_ASSIGNMENT nibble at bits [idx*4 .. idx*4+3]; DP_LANE_ASSIGNMENT
  at bits [idx*8 .. idx*8+3].  A nonzero DP lane/pin nibble => the FIA has a DP-alt
  lane assignment for that TC phy (sink wired through).
- DFLEXDPCSSS: DP_PHY_MODE_STATUS_NOT_SAFE = bit idx (bit0 for TC1/TC3, bit1 for
  TC2/TC4).  Set = PHY out of safe mode (display owns it).
DFLEXDPSP == 0xffffffff => TCCOLD (whole FIA block powered down).

--------------------------------------------------------------------------------
## 3.  Force a connector detect + EDID read (does the connect sequence succeed?)

With the monitor plugged, force a probe of each TC connector.  modetest's -c
already triggers a detect; to force a re-detect that runs the full connect
sequence and an EDID read:
```
modetest -M i915 -c                       # re-probe all; watch DP-2/3/4 status
# force the kernel to re-detect (any connector read does; a second -c after
# plugging is enough on illumos since there is no sysfs 'status' force node)
```
Then dump kernel log lines from the i915/drm KMS debug path.  These drm_dbg_kms
messages print only when the KMS debug category is enabled.  `__drm_debug`
defaults to CORE|DRIVER (= 0x3), which does NOT include KMS, so the TC messages
are silent by default -- THIS is very likely why "i915 logs nothing about TC
ports".  Raise it to include KMS.

NB: the i915 build (i915.mapfile -Breduce) scopes every module global LOCAL
except _init/_fini/_info/_depends_on, so `__drm_debug` is NOT a bare global in
/dev/ksyms.  Address it module-qualified (mdb resolves a module's local symbols
with the `module`symbol` form):
```
> i915`__drm_debug/J          # read current value (expect 3 = CORE|DRIVER)
> i915`__drm_debug/Z 0x3f     # set CORE|DRIVER|KMS|PRIME|ATOMIC|VBL|STATE (all low cats); /Z = write 64-bit
```
If the module-qualified name does not resolve (symbol fully stripped), skip the
debug raise: steps 1+2 register reads already give the decisive answer without
the log, and step 3's connected/EDID outcome stands on its own.  Then re-probe:
```
modetest -M i915 -c
dmesg | tail -80    # or the solnix console log
```
Look for the exact drm_dbg_kms strings from intel_tc.c:
- "Port X/TC#n: PHY in TCCOLD, assuming not ready"   => step 2 TCCOLD confirmed.
- "Port X/TC#n: PHY not ready"                        => TCSS_DDI_STATUS READY never set.
- "Port X/TC#n: can't take PHY ownership"             => DDI_BUF_CTL ownership write ignored.
- "Port X/TC#n: PHY sudden disconnect"                => live status dropped mid-connect.
- "Port X/TC#n: timeout waiting for PHY ready"        => poll_timeout expired (500 ms).
- NOTHING about the TC port at all, even at KMS debug => the detect path isn't
  reaching intel_tc_port_connected (connector never probed, or encoder not TC).

### MEANING:
- EDID appears / connector flips to connected => IT WORKS after a forced probe =>
  the only gap is that HPD-driven auto-detect didn't fire (step 1b); the fix is to
  make the hotplug IRQ -> work -> detect chain run (or enable connector polling).
- Connector stays disconnected with a specific drm_dbg_kms above => that message
  names the exact failing step; pair it with step 2's register value for the root
  cause.

--------------------------------------------------------------------------------
## 4.  Physical port wiring (is this USB-C port DP-alt-wired to the iGPU?)

Not all USB-C ports on an X1E route DP-alt to the iGPU; some are USB-only, and the
Thunderbolt ports route through the TBT controller (TBT-alt, not DP-alt).

- Confirm the USB data side still enumerates on this port (it did before):
```
cfgadm -la | grep -i usb
```
- Try the monitor on EACH USB-C port in turn, re-running step 1+2 each time.
  The port whose TCSS_DDI_STATUS[slot] flips to READY+ALT (or whose DE_HPD_ISR TC
  bit sets) is the DP-alt-to-iGPU port.  If NO USB-C port ever sets a DP-alt bit
  but one sets a TBT bit, that port is Thunderbolt => DP would come via the TBT
  controller (a different, larger problem).
- If a dock/hub is in the path, test the monitor DIRECT into the laptop USB-C
  first: a dock can present DP over USB-C to the laptop as its own sink and mux
  internally, which changes what the IOM sees.

### MEANING:
- Exactly one USB-C port sets DP-alt + READY with the monitor on it => THAT is the
  path; use it.  If it also shows a connected connector + EDID, the feature works;
  if READY+ALT but disconnected, it's a step-3 connect-sequence bug to fix in-tree.
- No USB-C port ever sets a DP-alt bit, all stay 0xffffffff or READY-clear =>
  either every port is powered-down TCSS (a global TC-cold power-well gap, note A)
  or the monitor/cable is DP-alt-incapable, or the ports are TBT-only.

--------------------------------------------------------------------------------
## Note A: the single most likely in-tree code gap

If step 2 shows TCSS_DDI_STATUS == 0xffffffff (TCCOLD) on the plugged port while
step 1b shows HPD detection IS enabled, the runtime cause is that the TCSS / TC-
cold power well is not powered when the detect runs.  On ADL-P the detect path
takes the power via intel_display_power_get on adlp_tc_phy_cold_off_domain (the
legacy-aux domain for DP-alt) and tc_cold_block.  If solnix's obsd power-well
tables or the DC-state handling leave that well off (or the well's "enable" is a
no-op in the port), every TC read returns 0xffffffff and the port looks dead.
That would be the concrete, testable code fix: make the cold-off/aux power-well
get actually power the TCSS well on ADL-P.  CONFIRM with the register values
before writing any such patch -- do not patch on suspicion.

## Note B: what each outcome tells us about a code fix vs a wiring fix
- TCCOLD everywhere + detection enabled      -> IN-TREE power-well fix (note A).
- HPD enable nibbles all 0 (step 1b)         -> IN-TREE init-ordering fix (run hpd setup).
- READY+ALT set but connector disconnected   -> IN-TREE connect/EDID fix (step 3 msg names it).
- READY+ALT set, connector connected, EDID    -> WORKS on forced probe; fix auto-HPD or enable polling.
- No DP-alt bit on any port, only TBT         -> port is Thunderbolt; different track.
- No DP-alt bit, USB enumerates, no TBT       -> that USB-C port is not DP-alt-wired to iGPU (use another).

## Note C: which rows are a-priori likely, and which are nearly ruled out

The HPD enable nibbles being 0 (the "init-ordering" row) is UNLIKELY: TC HPD
detection is enabled by intel_hpd_init -> intel_hpd_irq_setup ->
gen11_hpd_irq_setup -> gen11_tc_hpd_detection_setup, called from
intel_display_driver_probe (and again on resume).  That probe is the SAME one that
brings eDP-1 up, and eDP-1 works on lixi, so the display driver probe ran to
completion.  Confirm the enable nibbles in step 1b anyway (it is one read), but
expect them set.

The two a-priori-likely outcomes are therefore (a) TCSS in TCCOLD (note A: a TC-
cold / aux power-well not taken on the solnix port, the one plausible in-tree
fix), or (b) no DP-alt sink presented on the port the maintainer used (a wiring /
port-choice outcome, no code fix).  Step 2's TCSS_DDI_STATUS value distinguishes
them directly: 0xffffffff => (a); a valid value with ALT/READY clear => (b).  Run
the port sweep in step 4 to settle (b) before concluding anything needs a patch.
