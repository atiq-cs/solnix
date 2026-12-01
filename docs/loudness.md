# Loudness leveller and limiter (services.pipewire.loudness)

A quiet podcast after a loud film, or a soft scene between explosions, makes you reach for the volume.  This option
adds an output, "Built-in Audio (loudness)", that does that reaching for you.  It raises quiet audio and lowers
loud audio towards one target loudness, and a limiter keeps the peaks under a ceiling, so a sudden click or a raised
passage can't clip the speakers.

It's solnix's own LADSPA plugin, pkgs.solnix.solnix-loudness, written from the public standards: ITU-R BS.1770-5
for the loudness measure and the true-peak meter, and EBU Tech 3341 for the 400 ms momentary window.
src/solnix-loudness/solnix_loudness.c describes the design in its header comment.

## What it does

- **Leveller.**  It measures the momentary loudness (BS.1770 K-weighting, 400 ms, updated every 100 ms) of what you
  play, and moves its gain towards `target - loudness`.  The gain is at most `maxBoost` up and 20 dB down.  It
  rises over `release` seconds and falls over 0.5 s (both 10 % to 90 %).  Below -70 LUFS (silence, a noise floor)
  it holds the gain, so a pause never gets boosted.
- **Limiter.**  A 6 ms look-ahead limiter holds the true peak (the 4x-oversampled peak of BS.1770 Annex 2) at or
  under `ceiling`.  The look-ahead lets it lower the gain before a click arrives, so the gain moves no more than
  0.05 dB a sample at the defaults and the click doesn't thump.
- **Latency.**  The output is 6 ms (288 samples at 48 kHz) behind the input.  The plugin reports it, so PipeWire
  counts it in the stream's latency and video stays in sync.

It doesn't change the tone.  It's one gain for both channels, and it never touches the stock output: that output is
still there, unlevelled, for when you want it.

## Turn it on

In the system configuration, next to services.pipewire:

```nix
services.pipewire.loudness.enable = true;
# The defaults; each option's range is in modules/config/pipewire.nix.
# services.pipewire.loudness.target = -16;    # LUFS, -32 to 0
# services.pipewire.loudness.maxBoost = 12;   # dB, 0 to 24
# services.pipewire.loudness.release = 4;     # seconds, 0.5 to 7.5
# services.pipewire.loudness.ceiling = -1;    # dBTP, -4 to 0
```

Rebuild (`solnix-rebuild switch`), then log out and back in.  The session gets a second output, "Built-in Audio
(loudness)" (node `solnix_loudness`), which feeds the normal speaker output.  It becomes the default unless you've
already picked a default output.  If you have, pick it once in the sound settings, or run `wpctl set-default <id>`
with the id from `wpctl status`.

```sh
pactl get-default-sink                                   # solnix_loudness
```

To compare, switch between the two outputs while the same thing plays:

```sh
pactl set-default-sink solnix_loudness                   # levelled
pactl set-default-sink oss_output._dev_dsp               # as it was
```

Turning the option off and rebuilding removes the autostart entry.  Nothing is left behind.

## With the speaker tuning

If services.pipewire.speakerTuning is set too (docs/speaker-tuning-dax3.md), you get one output, not two: "Built-in
Audio (speaker tuning)", whose chain runs the speaker EQ first and the leveller and limiter last.  The leveller
makes up the quiet that the tuning's pregain leaves behind, and the limiter is the last thing before the speakers.
If the tuning file can't be read, the session falls back to the loudness output alone.

## How it was tested

The plugin's build runs its unit tests at 48 kHz and 44.1 kHz.  They check the K-weighted loudness, the boost, the
ceiling, the click's gain steps, silence, the gate, and that the plugin turned off is bit-exact.  Three deliberately
broken builds (no limiter, no gate, a 5 ms look-ahead) must each fail their own test, or the build fails.

There is no sound hardware on EC2, so the end-to-end test (lane loud5, 2026-12-01) ran the session as an ordinary
user with a null sink named like the speaker output.  pipewire-pulse played a test signal to the default output, and
the null sink's monitor was recorded:

- Option off: the recording equals the input, bit for bit.
- Option on, the defaults: a -40 dBFS tone rose by 11.97 dB within the 4 s release (90 % of the boost after 4.27 s),
  to -28.03 LUFS.  A 0 dBFS click on top of that boosted tone came out at -1.010 dBTP.  A -6 dBFS passage came out
  at -16.00 LUFS.
- Option on with other values (target -20, maxBoost 6.5, release 2, ceiling -2): +6.50 dB, -20.00 LUFS, -2.010 dBTP.
- PipeWire carried the plugin's latency: both chain nodes report a process latency of 288 samples.

- Both options on (lane loud5): the session ran one chain, the tuning's 48 builtin filters and then the plugin, fed
  by both channels' last filter.  Judged against the EQ-only output of the same signal, its loud passage came out at
  -16.00 LUFS; with the leveller ahead of the EQ it would have been -28.25 LUFS.  The click stayed at -1.010 dBTP.
  With the tuning file moved away, the loudness output came up alone and levelled as above.

Nobody has listened to it on real speakers yet.
