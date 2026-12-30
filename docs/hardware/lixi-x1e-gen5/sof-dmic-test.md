# lixi test sheet: audiohd DSP microphones (0018)

For the maintainer to run on lixi.  No agent has touched lixi.  Everything
below uses a boot-once BE, so a hang or a panic falls back to the running BE
on the next power cycle.  The current state, and the exact lines to expect
from sof-adl.ri v2.2, are in sof-dmic-status.md.

## What goes into the test BE

- The kernel of the current lixi BE, with only `kernel/drv/amd64/audiohd`
  replaced by kernelNdSof's (`nix build .#packages.x86_64-solaris.kernelNdSof`;
  hardware.audio.sofDmic.enable does the swap).  The module that reads the
  mailbox windows from the firmware's extended manifest has sha256
  07d32a4c...; the older 089843d6... stops at "FW_READY has no mailbox
  windows".  It must match the BE's kernel: wave11 4a5822399e (`uname -v` =
  solnix-4a5822399e3f).  On an older BE kernel, build kernelNdSof's whole
  tree instead.
- `kernel/firmware/audiohd/sof-adl.ri` (sha256 294e5a51...cb30) and
  `kernel/firmware/audiohd/sof-hda-generic-2ch.tplg` (sha256 7896ab52...3c53)
  from `pkgs.solnix.sof-firmware`.
- `kernel/drv/audiohd.conf` with `sof-enable=1;` (the shipped file has 0).
- `hardware.audio.hdaIds = [ "pci8086,51c8" ]` already binds audiohd on lixi.

## Steps

1. `beadm create sof-try; beadm mount sof-try /mnt`; copy the four files above
   into `/mnt`; `bootadm update-archive -f -R /mnt`; `beadm unmount sof-try`;
   `beadm activate -t sof-try`; reboot.
2. After login, collect: `grep 'sof:' /var/adm/messages`, `ls -l /dev/sound`,
   `audioctl list-devices`, `modinfo | grep audiohd`.

## Expected log lines, in order (each has the registers to diagnose a stop)

1. `sof: DSP found: PP cap 0x..., SPIB cap 0x..., ADSPCS 0x..., rom 0x...`
2. `sof: firmware 2.2.0 ABI 0x3016001 up: hostbox 0xa0000/8192 dspbox 0x81000/4096`
3. `sof: DMIC pipeline 10 up: 18 messages, host comp 100`
4. `sof: DMIC capture ready (audio device instance 101)` (instance = audiohd's + 100; audiohd is 1 on lixi)

A stop prints one `sof: ...` warning, then `sof: DSP path off; plain HDA
continues`.  Speakers and the headset jack must work in every case: check
with `audioplay` on the first device.

| Last line | Meaning, first thing to try |
|---|---|
| no `sof:` line at all | the property did not reach audiohd (`prtconf -v` for sof-enable) |
| `no processing-pipe capability` | firmware/BIOS has the DSP off (BIOS audio DSP setting) |
| `core 0 power-up timed out` | gating: check PCI 0x44/0x48 writes landed |
| `no ROM ack` / `ROM not INIT_DONE` | ROM handshake; the rom/error values decode by hda.h FSR_* |
| `firmware not entered (... DPIB a of b)` | DPIB 0 = DSP DMA never ran (IOMMU arm below); DPIB = b = signature refused |
| `no FW_READY` / `bad FW_READY` | firmware crashed or ABI != 3 |
| `bad extended manifest` / `no mailbox windows in the extended manifest or FW_READY` | the .ri is not sof-adl.ri v2.2 (check its sha256) |
| `pipeline message i of n (cmd 0x...) failed: error e` | the topology message the firmware refused |

## Recording

```sh
# D = the /dev/sound entry `audioctl list-devices` shows for
# "Intel DSP digital microphones": /dev/sound/audiohd:101 on lixi
audiorecord -d "$D" -c 2 -s 48000 -e linear -t 5 -T wav /var/tmp/mic.wav
audioplay /var/tmp/mic.wav
# PipeWire (oss source on the second device):
pw-record --target <the DMIC node> --rate 48000 --channels 2 /tmp/mic-pw.wav
```

Speak during the 5 s; silence everywhere means the DMA runs but the PDM
config is off (dmic tokens in the topology); a file of zeros of the right
length means the host stream ran and the DSP side did not.

## Arms

- A (normal): IOMMU off, as every lixi BE today (rootnex.conf immu-enable="false").
- B (only if A stops at "firmware not entered" with DPIB 0): nothing to change
  on illumos, since the IOMMU is already off; report the line instead.

## Rollback

Nothing to do: `-t` is boot-once.  To make sure, `beadm activate <previous BE>`
and reboot.  If the system hangs during boot, a power cycle returns to the
previous BE.  `beadm destroy sof-try` when done.

## Already tested off lixi

Under QEMU 8.2.2 (KVM, `-device intel-hda -device hda-duplex`) on the wave11
kernel, 2026-11-20: with `sof-enable=0` the module attaches exactly as the
stock audiohd does (the same /dev/sound entries and `audioctl list-devices`,
`audioplay` works, no `sof:` lines).  With `sof-enable=1` on a controller
with no DSP it logs `sof: no processing-pipe capability: no audio DSP here`
and `sof: DSP path off; plain HDA continues`, and plain HDA keeps working.
Evidence: werk /scratch/solnix-bank/sof4-20261120/.  Nothing has run on a
DSP yet: the boot, firmware, and capture steps below are first proven here.

Note that stock QEMU needs a one-line fix for any audiohd to attach: audiohd
leaves RINTCNT at 0, which the HDA spec reads as 256 responses and QEMU
reads as 0, so QEMU never runs the command ring.

## Not covered yet

Suspend/resume removes the DSP device (it does not come back until the next
boot).  Mute LED, volume control on the DMIC device, and the 16 kHz pipeline
are not done.
