# Speaker tuning from a Dolby DAX3 file (services.pipewire.speakerTuning)

On Windows, Lenovo laptops run their speakers through Dolby's DAX3 processing, with a tuning made for each model's
speakers.  Under solnix the same speakers play untuned, which is why they sound thin.  This option rebuilds the
static part of that tuning (the speaker EQ) as a PipeWire filter chain made only of PipeWire's builtin filters.

The tuning is Lenovo/Dolby data with no licence to redistribute it, so solnix doesn't ship it.  It isn't in this
repository, in any package, or in the binary cache.  You download Lenovo's driver yourself, take the one XML for your
laptop out of it, and give the option its path.  The file stays on your machine: the converter reads it at each
login and writes the generated filter chain to $XDG_RUNTIME_DIR, which is cleared when you log out.

## What it does and doesn't do

It applies:

- the 20-band speaker correction (`audio-optimizer-bands`, per channel);
- the profile's IEQ voicing (`ieq-bands-set` at `ieq-amount` percent, the reading of
  stte/speaker-tuning-to-easyeffects);
- the speaker's own PEQ filters (bells, shelves, and the high-pass that keeps bass out of small drivers).

Then it attenuates the whole chain by its highest boost, so it can't clip.

It skips Dolby's dynamic stages: the volume leveler, the regulator (a limiter), the virtualizer, and the
adaptive part of the IEQ.  PipeWire has no builtin equivalent.  Because of the attenuation, the tuned output is
quieter than untuned at the same volume setting.  Raise the volume to compare at equal loudness, or turn on
services.pipewire.loudness as well (docs/loudness.md): solnix's own leveller and limiter then run at the end of
this chain and make up the difference.

## 1. Get the XML (on any machine with innoextract)

lixi's codec is the Realtek ALC287 with subsystem 17AA22F9.  Lenovo's audio driver for the ThinkPad X1 Extreme
Gen 5 is n3ga127w.exe (Lenovo support document DS557051).  Its file for this codec is
`DEV_0287_SUBSYS_17AA22F9_PCI_SUBSYS_22F917AA.xml`.  For another model, the name carries the codec (DEV_) and the
laptop's audio subsystem id (SUBSYS_); Linux shows the latter as the codec's "Subsystem Id".

```sh
nix shell solnix#innoextract      # or add pkgs.solnix.innoextract to your packages
mkdir -p ~/dolby && cd ~/dolby
curl -LO https://download.lenovo.com/pccbbs/mobiles/n3ga127w.exe
innoextract --list n3ga127w.exe | grep -i 'dax3.*SUBSYS_17AA22F9'   # the file is in this installer
innoextract -d x n3ga127w.exe                                          # unpacks everything into ./x
find x -name 'DEV_0287_SUBSYS_17AA22F9_*.xml' -path '*dax3*' -exec cp {} ~/dolby/ \;
dax2pipewire ~/dolby/DEV_0287_SUBSYS_17AA22F9_PCI_SUBSYS_22F917AA.xml --dump   # needs pkgs.solnix.dax2pipewire
```

innoextract unpacks the installer without running it.  `--dump` prints what the profile enables, the 20-band target,
the band gains that reach it, and the PEQ filters.  Keep the XML and the .exe in your home directory: don't commit
them to a repository, and don't copy them anywhere the public can read.

## 2. Turn it on

In the system configuration (the same place as services.pipewire):

```nix
services.pipewire.speakerTuning.dax3Xml = "/home/gburd/dolby/DEV_0287_SUBSYS_17AA22F9_PCI_SUBSYS_22F917AA.xml";
# services.pipewire.speakerTuning.profile = "music";   # the default; the file also has dynamic, movie, game, voice
```

Write it as a quoted string.  An unquoted Nix path would copy the vendor's file into the world-readable store.
The option only accepts an absolute path string.

Rebuild (`solnix-rebuild switch`), then log out and back in.  The session gets a second output, "Built-in Audio
(speaker tuning)" (node `dolby_speakers`), which feeds the normal speaker output.  It becomes the default unless
you've already picked a default output.  If you have, choose it once in the sound settings, or run
`wpctl set-default <id>` with the id from `wpctl status`.

Check it:

```sh
pactl get-default-sink                                   # dolby_speakers
ls $XDG_RUNTIME_DIR/solnix-speaker-tuning/filter-chain.conf.d/   # 60-dax3.conf, generated at login
```

If the file is missing or unreadable, the converter says so and nothing else changes: you keep the untuned output.
Turning the option off (back to null) and rebuilding removes the autostart entry.  Nothing is left behind.

## 3. Listen (A/B)

Switch between the two outputs while the same music plays.  Use the sound settings, or:

```sh
pactl set-default-sink dolby_speakers                    # tuned
pactl set-default-sink oss_output._dev_dsp               # untuned
```

The tuned output is quieter by its pregain (the generated file's header says how much, typically 6 to 12 dB), so
raise its volume until both sound equally loud before you judge them.  Expect more body in the low mids and a more
even top end, no deeper bass than the drivers can play (the high-pass is part of the tuning), and no loudness
"punch" (that is the leveler and regulator, which aren't reproduced; services.pipewire.loudness is solnix's own).  Try `profile = "dynamic"` or `"voice"`
if music doesn't suit.

## How it was tested

There is no sound hardware on EC2, so the test (lane eq1, 2026-11-30) used a null sink with the same name as the
speaker output, a synthetic DAX3 file whose every value was invented (pkgs/illumos/audio/tests/synthetic-dax3.xml),
and a 43-tone multisine played through pipewire-pulse to the default output.  The capture's measured response
matched the curve computed from the XML within 0.034 dB at all 20 band centres, and matched the converter's own
filter model within 0.03 dB at every tone.  With the option off, the output was flat (0.000 dB) and the untuned
output stayed the default.  Upstream's unmodified converter missed the same curve by 20 dB: it has no PEQ or IEQ,
and its band gains overshoot.  Nobody has listened to it on real speakers yet.
