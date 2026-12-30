# FIRST-BOOT sheet — Lenovo 100e Chromebook Gen2 MTK (81QB), board hana, MT8173

For the maintainer.  This is the serial-console + dev-mode rig you must set up
to make ANY progress on the 100e bring-up, exactly like the Milk-V: a Chromebook
has no normal console, so without serial you are blind.  Read the honest
expectation at the bottom first.

## Honest expectation (read this first)

This is step 1 of a multi-week new-platform port, NOT an installable image.  No
solnix image boots on the 100e today, and none can until (1) an MT8173 u-boot is
built, (2) an aarch64 build host exists to build it and the FIT, and (3) this
serial rig is in your hands to see what happens.  When those exist, the FIRST
thing you will try to see is **u-boot's own banner on the serial port** after
depthcharge jumps to the packed FIT — NOT a solnix login.  u-boot output =
success for step 1.  A solnix login is many steps away.  See BOOT-PATH-VERDICT.md
for why.

Nothing below boots solnix.  It sets up the rig and the device so that, once the
FIT exists, you can flash it and read the result.

## 1. The serial console (the hard prerequisite)

A Chromebook exposes no UART header.  You have two options; the first is the
reliable one.

### Option A (recommended): SuzyQ / servo (CCD over USB-C)

The 100e's H1/Cr50 security chip exposes the AP and EC consoles over USB-C via
Closed Case Debugging (CCD).  You need a **SuzyQable** (a special USB-C debug
cable; the Sparkfun/Google "SuzyQ" or an equivalent servo).  A normal USB-C
cable will NOT work; the SuzyQ wires the CCD debug pins.

Wiring and bring-up:
1. Plug the SuzyQ into the **left** USB-C port (CCD is usually the left port on
   MT8173 Chromebooks; try the other if nothing enumerates).  The other end goes
   to your Linux host.
2. The host enumerates several CDC-ACM devices: `/dev/ttyUSB0`, `/dev/ttyUSB1`,
   ... (or `/dev/ttyACM*`).  One is the AP (application processor) console, one
   is the EC (cros-ec) console, one is the H1/Cr50 console.  Identify them with
   `dmesg | grep tty` right after plugging in; the AP console is the one you want
   for u-boot / solnix output.
3. CCD may need to be opened first on the Cr50 console (`ccd open`), which can
   require a few hours of "open from USB" or a battery-present power wash; most
   dev-mode devices allow the AP UART to appear without full CCD-open.  If the AP
   console is silent, open CCD from the Cr50 console (`gsctool`/`cr50-verbose`
   docs), then retry.
4. Serial settings: **115200 baud, 8N1, no flow control.**
   `picocom -b 115200 /dev/ttyUSB0`  (or `screen /dev/ttyUSB0 115200`,
   `minicom -D /dev/ttyUSB0 -b 115200`).

### Option B (fallback): headphone-jack UART

Some Chromebooks route the EC/AP UART onto the 3.5 mm headphone jack, gated by a
cros-ec mode.  The common trick: put a specific resistor to ground on the MIC
ring of the jack so the EC detects "debug accessory" and switches the jack from
audio to UART.  The exact resistance is board-specific (commonly ~620 ohm on the
mic pin for the EC console on some ECs; it varies — confirm against this board's
EC source before trusting it).  TX/RX come out on the tip/ring; ground on the
sleeve; feed them to a 1.8 V or 3.3 V USB-UART adapter (check the EC's I/O
voltage; MT8173 EC UART is typically 3.3 V logic — do NOT feed 5 V).  115200 8N1.

This is fiddly and board-dependent; the 2nd-gen MTK 100e may not expose a usable
jack-UART at all.  Use the SuzyQ (Option A) as the primary.  The jack-UART is a
"if you can't get a SuzyQ" fallback, and you must verify the resistor value and
the UART voltage against this device's cros-ec source first.

## 2. Developer mode + boot from external media

1. Enter recovery: hold **Esc + Refresh (F3)** and tap **Power**.  You get the
   recovery screen ("Chrome OS is missing or damaged").
2. Enter developer mode: at the recovery screen press **Ctrl-D**.  Confirm (the
   screen prompts).  The device wipes the stateful partition and reboots into
   dev-mode.  This takes several minutes and repeats a "OS verification is OFF"
   screen at every boot.
3. From the dev-mode desktop open a shell: **Ctrl-Alt-F2** (VT2) and log in as
   `chronos` (or `crosh` -> `shell` if dev-mode shell is enabled), then enable
   external boot:
       sudo crossystem dev_boot_usb=1 dev_boot_signed_only=0
   (`dev_boot_usb=1` allows USB/SD boot; `dev_boot_signed_only=0` allows the
   dev-signed FIT.)  Optionally relax the GBB flags so dev-mode boots faster and
   won't nag, using futility from a working CrOS/Linux (do this ONLY if you have
   a firmware backup first, step 4):
       # 0x19 = force-dev-switch-on + dev-boot-usb + short-dev-screen-delay
       sudo futility gbb --set --flags=0x19 /dev/mtd0   # board-specific device
   GBB flag bits worth knowing: 0x1 dev-screen-short-delay, 0x8 force-dev-switch,
   0x10 force-dev-boot-usb, 0x40 dev-boot-legacy.  Start conservative (0x19) and
   only change flags with a firmware backup in hand.
4. **Back up the stock firmware BEFORE any firmware change** so the device is
   recoverable:
       sudo flashrom -p host -r stock-firmware-hana.bin   # or -p internal
   Keep that file.  If a firmware write ever bricks boot, you re-flash it.

## 3. Boot the packed FIT (once it exists)

When an MT8173 u-boot and the signed FIT exist (see BOOT-PATH-VERDICT.md and
pack-depthcharge-fit.sh), you will:
1. Put the signed FIT into the KERN-A partition of a GPT USB stick with `cgpt`
   (make a KERN-A partition of ChromeOS kernel type, `dd`/`cgpt` the blob in).
2. Insert the stick, boot the device, and at the "OS verification is OFF" dev
   screen press **Ctrl-U** to boot from external USB.  (Ctrl-D would boot
   internal; Ctrl-U boots the USB FIT.)
3. Watch the AP serial console at 115200.  Success for step 1 = u-boot's banner.

## 4. What you need to have on hand

- The 100e (81QB).
- A SuzyQable (primary) or a 1.8/3.3 V USB-UART adapter + the jack resistor mod
  (fallback, verify first).
- A Linux host with picocom/screen and futility/cgpt/flashrom.
- A USB stick for the FIT.
- Patience: this is a port, not an install.
