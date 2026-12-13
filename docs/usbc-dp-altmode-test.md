# On-lixi test procedure: USB-C DisplayPort alt mode via the UCSI driver

Supervised, read-mostly bring-up for the `ucsi` driver (src/ports/ucsi,
pkgs.solnix.ucsi-driver, hardware.usbc.dpAltMode).  This is the final proof the
driver lights a USB-C monitor.  It is NOT run by the build lane: EC2 has no UCSI
device, no USB-C port and no _PR3 dGPU, so the mux flip can only be seen on
lixi's own hardware and firmware.  Run it with the maintainer at the machine.

The goal: load the driver, confirm it talks to the UCSI firmware, plug the USB-C
monitor, confirm `SET_NEW_CAM` flips the IOM mux, then confirm i915 sees a
connected DisplayPort sink.

lixi is the maintainer's daily driver.  Every step is read-only unless it names
a write.  The only writes are loading a kernel module (step 2) and, if the test
fails, unloading it (abort).  No GPU power changes, no reboot, no `pmap`/`pfiles`.

## 0. Before the session

- A solnix BE built with `hardware.usbc.dpAltMode.enable = true` (the nix-config
  agent wires this into lixi's config; this lane delivers the solnix module and
  the toggle).  That BE lays `kernel/drv/amd64/ucsi`, a `ucsi.conf` with
  `ucsi-dp-alt-mode=1`, and the driver_aliases line binding the UCSI ACPI node.
- A known-good USB-C -> DP or HDMI monitor or dongle on hand.  The multiport
  USB-C dongle whose ethernet already works on lixi (usbecm) is a fine test
  article: its data path is proven, only the video mux is in question.
- The monitor UNPLUGGED at the start (so we see the connector-change Notify
  arrive when it is plugged).

## 1. Confirm the driver bound and read the real compatible name

The one bind open-question is the exact driver_aliases compatible name illumos'
acpinex emits for `_HID "USBC000"` (`ucsiAliases` lists the likely forms).  Read
the node and confirm `ucsi` attached:

    prtconf -v | grep -i -A3 'USBC\|UBTC\|ucsi'
    modinfo | grep -i ucsi

- If `ucsi` shows in `modinfo` and `prtconf` shows it bound to the UBTC node:
  the alias matched.  Note the `compatible` strings `prtconf -v` prints for the
  node; that is the authoritative alias.  If it differs from any in
  `ucsiAliases`, record it so the module's `ucsiAliases` can be corrected.
- If `ucsi` is NOT bound: read the node's `compatible` property from
  `prtconf -v` and bind by hand for the session:
      update_drv -a -i '"<the-compatible-string>"' ucsi
  then re-check `modinfo`.  Record the string.

Read the attach messages (the driver logs version + connector count):

    dmesg | grep -i ucsi
    # expect:  UCSI version X.Y
    #          UCSI: N connector(s)

A sane version and connector count prove the whole transport round-trips
(CONTROL write, _DSM WRITE, Notify, _DSM READ, MESSAGE_IN read, ACK).  If the
version line is absent or GET_CAPABILITY timed out, STOP (see Abort A).

## 2. Baseline register read (monitor still unplugged)

Read the Type-C mux registers before plugging anything.  These are read-only
GPU MMIO reads via pcitool (the method tcdp1/ucsi1 used); they touch no state.

    # i915's BAR0; the offsets are from the earlier USB-C diagnosis.
    # DFLEXDPPMS: Type-C lane in DisplayPort mode.  Expect 0x0 (no DP lane).
    pcitool <i915-bdf> -r ... 0x163890    # DFLEXDPPMS
    # TCSS DP-alt-live (bit 0 per connector): expect 0 (no DP-alt live).

Record the baseline (expected DFLEXDPPMS = 0x0).  The exact pcitool invocation
and BAR mapping are in the earlier USB-C diagnosis notes (the DFLEXDPPMS=0x0
read that confirmed the gap).

## 3. Plug the monitor; watch the connector-change path

Plug the USB-C monitor.  The firmware raises a connector-change Notify(0x80);
the driver's taskq runs GET_CONNECTOR_STATUS -> GET_ALTERNATE_MODES ->
SET_NEW_CAM enter.

    dmesg | grep -i ucsi
    # success path logs:
    #   UCSI: entered DisplayPort alt mode on connector <N> (cam <c>, pins 0x<p>)

- If that line appears: the driver found a DP-alt partner and issued
  SET_NEW_CAM.  Go to step 4.
- If no connector-change line appears at all: the Notify did not fire, or the
  partner reported no alt mode.  Read GET_CONNECTOR_STATUS by re-plugging once
  more and re-checking dmesg.  If still nothing, STOP (Abort B): the Notify/EC
  query wiring on illumos is the suspect (SCOPE.md risk 4).
- If "GET_... failed" appears: the _DSM/EC round-trip or the CCI handshake is
  wrong (SCOPE.md risk 2).  Record the exact command and errno.  STOP (Abort C).

## 4. Confirm the mux flipped

Re-read the Type-C mux registers:

    pcitool <i915-bdf> -r ... 0x163890    # DFLEXDPPMS: expect NONZERO now
    # TCSS DP-alt-live bit 0 for this connector: expect 1 now

- DFLEXDPPMS nonzero AND DP-alt-live bit0 = 1: the IOM muxed the USB-C lanes to
  DisplayPort.  This is the step that never happened before.  Go to step 5.
- Still 0x0: SET_NEW_CAM returned success but the mux did not switch.  Record
  the cam/pins the driver logged; the pin assignment may be wrong for this
  partner (try the other assignments, C/E, by noting the partner's DP VDO).
  This is a real finding, not a code failure to hide; record it.

## 5. Confirm i915 sees the DisplayPort sink

With the mux on DP, i915's Type-C DP code should surface the sink.  The open
question (SCOPE.md risk 3) is whether i915 fires Type-C hotplug on the mux flip
or needs a poke.

    modetest -M i915 -c      # list connectors + their connection state
    # or the solnix libdrm-tests modetest; look for a DP connector now "connected"

- A DP connector shows "connected" with modes: SUCCESS.  The monitor should
  light (or be enable-able with modetest -s).  This is first light.
- The DP connector stays "disconnected" though DFLEXDPPMS flipped: i915 needs a
  hotplug poke after the mux flip.  Record this precisely; it is the documented
  risk, and the fix is a small i915/drm-port hotplug-detect kick after
  SET_NEW_CAM, scoped as follow-on work (not this lane).

## Abort / hard-stop conditions

- Abort A (no GET_CAPABILITY): the transport does not round-trip.  Unload the
  driver (`modunload -i $(modinfo | awk '/ucsi/{print $1}')`) and stop.  Do not
  retry with a longer timeout; record which _DSM/mailbox step stalled.
- Abort B (no Notify): the connector-change Notify never arrives.  Unload and
  stop; the EC-query/GPE wiring is the suspect, investigate off-hardware.
- Abort C (a UCSI command errors): record the command, the CCI, and the errno;
  unload and stop.
- Any kernel panic, hang, or the machine misbehaving: this is the maintainer's
  daily driver.  Stop immediately, capture the dump if one was taken, and do not
  continue without his say-so.

## What a clean pass proves

The driver binds the UCSI ACPI node, round-trips the mailbox, and on a USB-C
DisplayPort partner issues SET_NEW_CAM that flips the IOM mux (DFLEXDPPMS and
DP-alt-live confirm it) so i915 sees the sink.  Whether i915 needs a hotplug
poke after the flip is the one remaining question; a clean step 5 answers it.
