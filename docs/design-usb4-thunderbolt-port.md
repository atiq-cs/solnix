# Porting a Thunderbolt 4 / USB4 connection manager to illumos

Status: scope and licensing determination. This document does not commit to the
port; it scopes it so the maintainer can decide whether to fund a multi-week
effort. It ends with a phased plan and a go/no-go gate (the SW-CM-vs-FW-CM probe
and the licensing path).

## 0. The one-paragraph answer

lixi's USB-C dongle is behind the Intel Maple Ridge Thunderbolt 4 / USB4
controller (NHI, PCI 8086,1138). The dongle's USB3 (RTL8153 gigabit ethernet,
and the DP-alt/HDMI lanes) is tunneled over USB4. illumos has no Thunderbolt or
USB4 driver at all, so nothing authorizes the device or builds the USB3 tunnel
through the retimer chain; the tunneled xhci1 root port has no SuperSpeed partner
to train against and parks at SS.Inactive (dongle1, confirmed). Making ethernet
and HDMI work over this dongle requires a USB4 connection manager (CM) on
illumos. On modern laptops the CM is software, driven by the OS over the NHI
mailbox and rings; that is a large, multi-week clean-room driver. The single
biggest unknown that changes the size by roughly 10x is whether lixi runs a
firmware CM (FW-CM) or a software CM (SW-CM): if the platform firmware runs the
CM, the OS role shrinks to a notification handler and a thin xHCI-coordination
layer, and the big tunnel-building driver is not needed. This is not answered by
any local probe and must be measured on lixi before committing. On licensing:
Linux's drivers/thunderbolt is GPL-2.0 and must not be copied into the no-GPL
solnix tree. A clean-room implementation from the USB4 spec and the publicly
documented NHI register interface is the only license-clean path; no mature
BSD-licensed USB4 CM exists to port. The primary deliverable is this scope plus
the licensing call plus the FW/SW probe; the phase-1 NHI skeleton follows only
if the maintainer commits.

## 1. The hardware and the tunneling model

### The PCI chain (dongle1, confirmed)

    /pci@0,0/pci8086,51b0@1d        PCIe root port (CPU side)
      /pci8086,1136@0               TB4 upstream switch port (USB4 router face)
        /pci8086,1136@2             TB4 downstream switch port
          /pci8086,1138@0          Maple Ridge NHI (Native Host Interface)

The NHI (8086,1138) is the host's doorway into the USB4 fabric. It is a PCI
function with DMA rings and a control channel; it is NOT the xHCI. The tunneled
xHCI (xhci1) is a separate PCI function that the CM makes reachable by building a
USB3 tunnel through the routers below the NHI.

### What a USB4 connection manager does, and why the port is dead without it

USB4 is a fabric of routers connected by lanes. The host router sits at the NHI;
each device (the dongle, each retimer) is a router with adapters (lane adapters,
plus protocol adapters for PCIe, USB3, and DisplayPort). A tunnel is a path of
protocol adapters, hop by hop, from the host adapter to the device adapter. A
USB3 device reached over USB4 is NOT a wire to an xHCI root port; it is a USB3
protocol tunnel that the CM builds through the routers between the NHI and the
device. Until the CM:

1. discovers the routers (reads their config spaces over the NHI control channel),
2. authorizes the connected device (TB4 defaults to USER/SECURE authorization),
3. allocates a USB3 adapter path (the tunnel) hop by hop to the dongle,

the xHCI root port that terminates that tunnel has no SuperSpeed partner. That is
exactly the SS.Inactive / SPEED=0 / CCS=0 dongle1 measured. A warm reset cannot
create a tunnel. USB2 works because the dock's USB2 reaches a real USB2 hub over
a direct wire, not a tunnel.

So the gap illumos has is precisely "no CM, so no tunnel, so a dead xHCI port."

### SW-CM versus FW-CM: the scope-defining unknown

The CM can live in two places:

- SW-CM (software CM): the OS owns the fabric. It drives the NHI rings and the
  control channel, enumerates routers, authorizes devices, and builds tunnels.
  This is the Linux model (drivers/thunderbolt since ~4.13; the USB4 CM in
  drivers/thunderbolt/usb4.c). It is the large driver.
- FW-CM (firmware CM / ICM, Intel Connection Manager): the platform firmware
  (the TBT controller's own firmware) runs the CM. The OS talks to it over a far
  smaller firmware-mailbox interface: it receives device-arrived notifications,
  approves (or auto-approves, depending on security level) the device, and then
  the firmware builds the tunnels. The OS does NOT walk routers or allocate
  adapter paths. This is the pre-USB4-era Apple/Intel "ICM" model and persists on
  some PC firmware.

The scope difference is roughly 10x. On modern Linux laptops in "native" /
"Thunderbolt(TM) 4" BIOS mode the host is SW-CM and Linux drives the whole fabric;
in legacy / "Assist" firmware modes the host can be FW-CM. Which one lixi runs is
a BIOS/firmware setting and an ACPI/NHI-mailbox fact, and no local probe captures
it. It MUST be measured on lixi before committing (section 6).

## 2. The licensing determination (the possible hard-block)

Rule: solnix ships no GPL code in-tree. This is the project's hard rule and it is
the first gate on feasibility.

- Linux drivers/thunderbolt is GPL-2.0-only. Copying it, or a close
  line-by-line transliteration of it, into solnix is a license violation and is
  forbidden. It may be READ as a reference for the protocol (the facts it
  encodes -- register offsets, packet layouts, the control-channel protocol --
  are not themselves copyrightable, but its _expression_ is), the same way one
  reads a spec. The code that lands in solnix must be independently written.
- FreeBSD: no mature USB4 CM. FreeBSD has no drivers/thunderbolt equivalent in
  the base tree; TB/USB4 on FreeBSD is not a ready port source. (Confirm against
  a current FreeBSD src checkout before relying on this; the determination here
  is "do not assume a BSD CM exists to port.")
- NetBSD / OpenBSD: no mature USB4 CM either. Neither ships a USB4 connection
  manager comparable to Linux's. So there is no BSD-licensed source to port.
- The USB4 specification (USB-IF) and the Thunderbolt/USB4 NHI register
  documentation are the license-clean basis: a clean-room implementation written
  from the spec and from public register documentation, not from Linux source.

CONCLUSION: the only license-clean path is a clean-room SW-CM (or a clean-room
FW-CM shim) written from the USB4 spec. A direct Linux port is a hard-block.
This raises the cost (clean-room is slower than a transliteration) and it makes
the FW-CM question matter even more: a clean-room FW-CM shim is far smaller than
a clean-room SW-CM.

## 3. The phased plan (SW-CM path)

If lixi is SW-CM and the clean-room path is funded, the CM comes up in phases.
Phases (a)-(d) get ethernet; (e) adds display.

### Phase (a) -- NHI nexus driver: bind, map, rings, control channel

- Bind the NHI (8086,1138): a PCI leaf/nexus driver's attach(9E) does
  pci_config_setup, ddi_regs_map_setup for the NHI register BARs, ddi_intr_alloc
  (MSI/MSI-X) for the ring interrupts.
- Set up the TX/RX DMA rings (ddi_dma_alloc_handle / ddi_dma_mem_alloc /
  ddi_dma_addr_bind_handle) and the ring descriptors.
- Bring up ring 0, the control channel: the path that carries config
  read/write packets to routers and receives hotplug/notification packets.
- illumos-specific: this is a from-scratch nexus. The xhci driver is the closest
  in-tree reference for the exact DDI calls (xhci_dma.c for the DMA attr and
  alloc idiom; xhci.c for the intr and PCI-config idiom). Reuse the IDIOM, not
  the code; the ring and packet formats are USB4's, not xHCI's.
- SIZE: ~1.5-2.5k lines. This is the concrete starting point and the deliverable
  if the port is begun.

### Phase (b) -- enumerate the USB4 domain / routers

- Over the control channel, read each router's config space (router registers,
  adapter registers), walk the topology from the host router outward, and build
  the in-kernel router/adapter model.
- illumos-specific: a new device model (domain -> router -> adapter) with its own
  locking; no analog exists in the gate. SIZE: ~1.5-3k lines.

### Phase (c) -- authorize the connected device

- Implement the security-level handling. TB4 defaults to USER/SECURE auth: the
  device presents a key/UUID; the CM approves it (first plug asks, subsequently
  auto-approves a known device) before any tunnel is built. A policy surface
  (which devices are allowed) and persistence are needed for a daily driver.
- illumos-specific: no existing device-authorization framework; this is new
  policy plus a user-facing approve path. SIZE: ~0.5-1.5k lines plus a small
  userland tool.

### Phase (d) -- build the USB3 tunnel  ->  ethernet works

- Allocate the USB3 protocol adapter path through the routers (host USB3 adapter
  -> ... -> device USB3 adapter), program the adapters, and bring the tunnel up.
- Coordinate with xhci1: today xhci1 attaches but its port is dead. The CM must
  come up and build the tunnel BEFORE the xHCI port can train. This is the hinge
  with dongle1's work: dongle1's bounded one-shot warm reset (xhci patch 0006,
  base 6645eae1) stops a dead TB port from wedging the box; once the CM builds
  the tunnel, the xHCI port has a real SuperSpeed partner and dongle1's
  clear-on-trained path (CCS set && PLS==U0) re-arms correctly. So the two pieces
  compose: the CM makes the port trainable; the xhci patch no longer trips its
  give-up path because training now succeeds. A re-probe/re-enumerate trigger
  from the CM to hubd/xhci1 after tunnel-up is part of this phase.
- illumos-specific: the CM->xHCI handoff (telling the existing xhci1 to re-probe
  the now-live port) and the DMA/adapter programming. SIZE: ~1-2k lines.
- At the end of (d), RTL8153 gigabit ethernet over the dongle works.

### Phase (e) -- DP tunnels (HDMI/DP-alt over the dongle), later

- Build DisplayPort tunnels so the dongle's HDMI/DP-alt output lights. This
  interacts with the i915 DP-alt / FIA ownership handshake
  (docs/lixi-usbc-dpalt-i915-diagnosis.md) and the display stack. PCIe tunnels
  (for TB PCIe devices) are a separate, out-of-scope-for-the-dongle extension.
- SIZE: ~1-2k lines plus display-stack integration; defer until (a)-(d) prove.

### FW-CM path (if lixi is FW-CM) -- much smaller

If lixi runs a firmware CM, phases (b)-(d) collapse: the firmware walks routers
and builds tunnels. The OS needs a firmware-mailbox driver on the NHI that
receives device-arrived notifications, drives the approve handshake per security
level, and signals xhci1 to re-probe once the firmware reports the tunnel up.
That is roughly phase (a) plus a notification/approve handler: ~1.5-3k lines
total, not ~6-11k. This is why the probe in section 6 gates the whole decision.

## 4. The illumos-specific hard parts (ranked)

1. No prior art in the gate. Zero thunderbolt/usb4/nhi source
   (verified: find usr/src for *thunder*/*usb4*/*nhi* returns nothing). Every
   piece is new: the nexus, the router model, the control-channel protocol, the
   authorization policy. The xhci driver and dgpu-pr3 give DDI/ACPI idioms to
   reuse, not CM logic.
2. The CM<->xHCI coordination. The tunneled xhci1 already attaches; its port is
   dead until the CM builds the tunnel. The CM must trigger a re-probe of the
   live port, and must compose with dongle1's bounded warm-reset logic rather
   than fight it. Getting the ordering and the re-enumerate trigger right across
   two drivers is subtle.
3. Clean-room discipline. Writing from the spec (not transliterating Linux) is
   slower and demands care to keep the GPL source as reference-only. Register
   offsets and packet layouts are facts; the implementation must be ours.
4. DMA and MSI plumbing on a from-scratch nexus. The ddi_dma attributes for the
   NHI rings, MSI/MSI-X allocation, and the descriptor formats are all new; bugs
   here are hard DMA-corruption / missed-interrupt faults.
5. Security-level and device-authorization policy, persisted, with a user
   approve path, on a platform with no existing framework for it.
6. ACPI/firmware mode detection and the _OSC handshake. Telling the firmware the
   OS will drive the CM (SW-CM) versus letting firmware keep it (FW-CM) is an
   ACPI _OSC negotiation that must be got exactly right or the fabric is in an
   undefined ownership state.

## 5. Size estimate and effort

- SW-CM, clean-room, phases (a)-(d) (ethernet): ~5-9k lines of new kernel C plus
  a small userland approve tool, several weeks of focused work, with on-lixi
  bring-up (supervised, because a wrong NHI/ring program can hang or storm the
  bus). Phase (e) (display) adds ~1-2k lines plus display integration.
- FW-CM, clean-room (ethernet): ~1.5-3k lines, roughly 1-2 weeks, if lixi is
  FW-CM.
- Reference scale: the in-tree xhci driver is ~11.7k lines for a mature,
  multi-year HCD. A first-working USB4 SW-CM for ONE host (Maple Ridge) targeting
  ONE device class (USB3 tunnels) is smaller than a full CM but is still a
  multi-week driver, not a patch.

This is a multi-week effort either way, and a SW-CM clean-room is the larger end.
Say so plainly: this is its own project, gated on the FW/SW probe and the
maintainer's commitment.

## 6. The go/no-go gate: the on-lixi SW-CM-vs-FW-CM probe

Before committing to the SW-CM driver, measure lixi. The probe (maintainer-run,
read-only, no reboot risk beyond a BIOS inspection):

1. BIOS/firmware: note the Thunderbolt setting (e.g. "Thunderbolt BIOS Assist
   Mode" vs native/"Thunderbolt(TM) 4"). Assist-mode / legacy generally means
   FW-CM; native generally means SW-CM.
2. ACPI: dump the NHI's ACPI scope and look for the USB4/_OSC method and the
   _DSM that negotiate CM ownership (the "USB4 host router" _OSC UUID). The
   presence and result of the _OSC "OS is the connection manager" bit tells
   which side owns the CM. The dgpu-pr3 driver's acpica_get_handle /
   AcpiEvaluateObjectTyped idiom is exactly how a small probe reads this.
3. NHI firmware CM capability: the NHI exposes whether a firmware CM is present
   (an ICM mailbox). A tiny read-only probe module that maps the NHI BAR and
   reads the firmware-CM capability/status answers it directly; it is a safe
   subset of phase (a) (map registers, read, no ring programming).

If FW-CM: scope the small firmware-mailbox shim (~1.5-3k lines). If SW-CM: the
decision is whether to fund the full clean-room SW-CM (~5-9k lines for
ethernet). Either way, the probe is cheap and it is the honest first step; do not
start the big driver until it answers.

## 7. Recommendation

1. Run the section-6 probe on lixi first. It is cheap and it determines the
   scope within a factor of ~3-10x.
2. The licensing path is clean-room-from-spec only; a Linux port is a hard-block.
   Budget for clean-room speed, and keep the GPL source reference-only.
3. If FW-CM: the firmware-mailbox shim is a reasonable multi-week project with a
   concrete payoff (dongle ethernet, then display).
4. If SW-CM: this is a several-week clean-room driver. It is the real path to the
   dongle's ethernet and HDMI, but it is a project to commit to deliberately, not
   to start on spec.
5. The phase-1 NHI nexus skeleton (bind 8086,1138, map registers, set up the
   control-channel ring) is a license-clean, useful starting point that doubles
   as the section-6 register probe. It is the right first code IF the maintainer
   wants to begin; it is written against the clean-room constraint from line one.

The scope and the FW/SW + licensing calls are the deliverable the maintainer
needs to decide. A clear "this needs a clean-room USB4 CM, N weeks, here is the
plan, and here is the one probe that halves or tenths the size" is the honest
outcome.
