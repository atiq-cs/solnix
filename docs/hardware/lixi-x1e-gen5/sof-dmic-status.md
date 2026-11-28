# lixi: the built-in microphones (audiohd DSP path, 0018): status

Updated 2026-11-28.  The test steps are in sof-dmic-test.md next to this file.

## Where it stands

The X1 Extreme Gen 5's built-in microphones are two PDM DMICs on the Alder
Lake-P audio DSP, not on the HDA codec.  With hardware.audio.sofDmic.enable,
audiohd boots that DSP with Sound Open Firmware (sof-adl.ri, SOF 2.2.0, IPC3
ABI 3.22.1), sends the DMIC capture pipeline of sof-hda-generic-2ch.tplg as
IPC3 messages, and registers a second, capture-only audio device.

On lixi (BE 62h, 2026-11-28) the DSP booted: the ROM took the image and the
firmware answered FW_READY.  audiohd then gave up with `sof: FW_READY has no
mailbox windows` and `sof: DSP path off; plain HDA continues`, so no IPC
message was ever sent.

The cause: SOF 2.x cAVS firmware does not put the mailbox windows in
FW_READY.  It writes only struct sof_ipc_fw_ready to the outbox
(src/platform/intel/cavs/platform.c, platform_boot_complete()), after
clearing the windows.  The window table lives in the image's extended
manifest (the "XMan" header at the start of the .ri file), and Linux reads
it there before the boot (sound/soc/sof/ipc3-loader.c,
sof_ipc3_fw_parse_ext_man()).  Linux also reads FW_READY's extended data,
but for this firmware that finds nothing.

The fix (this change): sof_boot() reads the windows from the image's
extended manifest, and sof_fw_ready() uses FW_READY's extended data only
when the image had none.  If both exist and disagree, the manifest wins and
a warning is logged, as in Linux.  For sof-adl.ri v2.2 (sha256 294e5a51...)
the manifest gives:

| region | window | offset | size | BAR4 offset |
|---|---|---|---|---|
| UPBOX (DSP to host) | 0 | 0x1000 | 0x1000 | 0x81000 |
| DOWNBOX (host to DSP) | 1 | 0 | 0x2000 | 0xa0000 |

These match Linux's fixed HDA_DSP_MBOX_UPLINK_OFFSET (0x81000), and the
manifest's IPC message size (384) matches the driver's SOF_IPC3_MSG_MAX.

## What was checked, and where

- The parser runs in userland over the shipped files:
  `gmake test TPLG=sof-hda-generic-2ch.tplg RI=sof-adl.ri` in
  src/ports/audio/sof.  It finds both boxes above, which an independent
  Python dump of the same file also gives.  It refuses truncated
  manifests, a wrong version, an element past the end, too many regions, a
  missing DOWNBOX, and FW_READY data from a cleared window.  On the image
  with the manifest cut off, the windows check fails (7 failures), and so do
  two code mutants.
- kernelNdSof builds on the OI build host as nixbld1, and `--check`
  rebuilds it the same.  Against main's kernelNdSof only
  kernel/drv/amd64/audiohd differs (sha256 07d32a4c..., was 089843d6...).
- Not run: nothing after FW_READY has ever run on a DSP.  EC2 has no SOF
  hardware, so the steps below are code review against Linux only.

## What comes next, in order

Each step names the log line it ends with.  If a step fails, its warning is
the last `sof:` line before `DSP path off`.

1. Windows (this fix): `sof: firmware 2.2.0 ABI 0x3016001 up: hostbox
   0xa0000/8192 dspbox 0x81000/4096`.
2. Topology and pipeline: audiohd parses the topology from the firmware
   directory (nothing is loaded into the DSP) and sends 18 IPC3 messages:
   PIPE_NEW, COMP_NEW and BUFFER_NEW for each widget, DAI_CONFIG for DMIC0,
   the kcontrol values, the COMP_CONNECTs, and PIPE_COMPLETE.  They are
   checked against the topology in the same unit test, but no DSP has
   answered them yet.  The firmware's ABI (3.22) is older than the vendored
   headers (3.23).  The only difference between the two that matters is an
   SSP clock flag (MCLK_AON), which this pipeline doesn't use, so I expect
   the firmware to take the messages.  Success: `sof: DMIC pipeline 10 up:
   18 messages, host comp 100`.  A refusal names the message:
   `sof: pipeline message i of 18 (cmd 0x...) failed: error e`.
3. Registration: `sof: DMIC capture ready (audio device instance 101)`.
   The instance is audiohd's (1 on lixi) plus 100, so the device shows up as
   /dev/sound/audiohd:101.
4. Capture, which runs only when something opens the device: audiohd sends
   PCM_PARAMS (with the page table of the 32 KiB ring), starts the HDA input
   stream, then sends STREAM_TRIG_START, in Linux's order.  The position
   comes from the stream's DPIB register, which is Linux's default on these
   chips (SOF_HDA_POSITION_QUIRK_USE_DPIB_REGISTERS).  What could fail here:
   `PCM_PARAMS failed: error e` (the ring or tag), `stream cmd 0x...: error
   e` (the trigger), or a file of zeros (the host DMA runs but the DSP
   writes nothing).

Not done yet: suspend and resume (the DMIC device goes away until the next
boot), a volume control on it, the 16 kHz pipeline, and the mute LED.

## How to test on lixi

Build a boot-once BE whose kernel slice comes from kernelNdSof at this
commit.  lixi's nix-config already sets hardware.audio.sofDmic.enable and
hardware.audio.hdaIds = [ "pci8086,51c8" ]; the BE only needs the new
solnix rev.  To check the module in the BE:

```sh
digest -a sha256 /kernel/drv/amd64/audiohd   # 07d32a4c19a10943...
```

The DSP path changes nothing else, so the main audio device (speakers and
headset) must keep working whatever the `sof:` lines say.

After boot:

```sh
grep 'sof:' /var/adm/messages | tail -n 8
```

The lines should be, in this order:

```
sof: DSP found: PP cap 0x..., SPIB cap 0x..., ADSPCS 0x..., rom 0x...
sof: firmware 2.2.0 ABI 0x3016001 up: hostbox 0xa0000/8192 dspbox 0x81000/4096
sof: DMIC pipeline 10 up: 18 messages, host comp 100
sof: DMIC capture ready (audio device instance 101)
```

Then a 5 s recording.  Speak during it:

```sh
audioctl list-devices                 # audiohd:1 and the new audiohd:101
ls -l /dev/sound/                     # audiohd:101, audiohd:101ctl
audiorecord -d /dev/sound/audiohd:101 -c 2 -s 48000 -e linear -t 5 -T wav /var/tmp/mic.wav
ls -l /var/tmp/mic.wav                # about 960 KB of 16-bit stereo, plus the header
audioplay /var/tmp/mic.wav            # on the main device: your voice
grep 'sof:' /var/adm/messages | tail -n 3   # no new warnings
```

What the result means:

| result | meaning |
|---|---|
| your voice | done |
| right size, silent or all zeros | the HDA stream ran but the DSP wrote nothing: the DMIC config or the stream tag |
| audiorecord hangs, file stays empty | the DPIB position never moves: the host DMA did not start |
| `PCM_PARAMS failed` or `stream cmd` in the log | the IPC step named in the line |

Send back the `sof:` lines and the recording's size, nothing more.
