# solnix-power: UPower and power profiles for COSMIC

COSMIC reads the battery from UPower (org.freedesktop.UPower) and the power mode from power-profiles-daemon
(org.freedesktop.UPower.PowerProfiles). Both are GPL Linux daemons. Without them COSMIC Settings > Power says "Backend not
found" and the battery applet shows nothing. solnix-power (src/solnix-power, MIT) owns both bus names and answers from
illumos's own sources.

Turn it on with `services.solnix-power.enable = true;` (it needs `services.dbus.enable`, which the COSMIC desktop sets,
and svc:/system/power, which is on by default). It is off by default.

## Where the numbers come from

| COSMIC reads | from |
|---|---|
| battery percentage, state, time to empty/full | `kstat -p acpi_drv:0`: `battery BST0` (bst_rem_cap, bst_rate, bst_state: 1 discharging, 2 charging) over `battery BIF0` (bif_last_cap; bif_unit 0 = mWh, 1 = mAh times bif_voltage) |
| on battery, line power online | `acpi_drv:0:power:system power` (AC or battery) |
| model, serial, vendor, technology | bif_model, bif_serial, bif_oem_info, bif_type (LiP = lithium polymer) |
| the display device | the sum of the batteries, as UPower composes it |
| power mode | the `cpupm` line of /etc/power.conf: `disable` = performance, `enable` = balanced (the stock event mode), `enable poll-mode` = power-saver |

The kstats are read every 10 s; a change sends PropertiesChanged for what COSMIC watches (OnBattery, Percentage, State,
TimeToEmpty, Online, IconName). State is 1 charging, 2 discharging, 4 fully charged, or 5 (pending charge) on AC while
not charging below 99%.

## The keyboard light

On a ThinkPad whose firmware has one, tphkey serves the keyboard light as /dev/leds/tpacpi::kbd_backlight/brightness and
max_brightness (Linux's sysfs names; services.thinkpad-hotkeys).  When both nodes are there at start, solnix-power
serves org.freedesktop.UPower.KbdBacklight at /org/freedesktop/UPower/KbdBacklight, the path and interface COSMIC's
battery applet slider and cosmic-osd use: GetMaxBrightness (2), GetBrightness, SetBrightness, and the signals
BrightnessChanged and BrightnessChangedWithSource.  As in UPower, SetBrightness refuses a negative value, clamps the rest
to the maximum, writes the level and announces it with source "external", and anyone on the bus may call it.  A change
made elsewhere (Fn+Space, which the EC handles itself, or thinkpad-kbd-light) is read once a second and announced with
source "internal", which is what brings up cosmic-osd's keyboard OSD.  With no light the object is absent, so COSMIC
hides its keyboard controls, as it does on Linux without one.

## Changing the power mode

Setting ActiveProfile rewrites only the cpupm line of /etc/power.conf (every other line kept, its mode kept) and runs
pmconfig(8). Setting the profile already in force rewrites nothing. Root and members of the `seat` group may change it.
On NixOS, power-profiles-daemon's polkit rule lets any user in an active local session do it, and on solnix the desktop
user is in `seat` (services.seatd). Profile holds (HoldProfile) are not supported.

## Which profile a boot starts in

The profile chosen last is kept in /var/lib/solnix-power/profile (one line, the profile's name) and put back at every
start.  With nothing stored, or a name that is not a profile, solnix-power starts in `balanced`.  That is what
power-profiles-daemon does on NixOS (src/power-profiles-daemon.c at 0.30): its active profile starts as balanced
(main()), the Profile key of /var/lib/power-profiles-daemon/state.ini replaces it at start (load_configuration(),
apply_configuration()), and the file is written each time a user changes the profile (save_configuration(), called
from activate_target_profile()).  NixOS's module has no option for a default profile, and neither does this one.

/etc/power.conf is each boot environment's own copy (install-be's etc_copy), so at start solnix-power rewrites its
cpupm line when it names another profile than the one to start in, and runs pmconfig.  When it already agrees, nothing
is written.  /var/lib is one dataset for every boot environment on a system installed by solnix-install or converted
by solnix-migrate-var (docs/design-var-state.md), so there the choice follows a switch and a rollback.  On a pool with
no `<pool>/var/lib` (an image laid by lib/make-be.nix) /var/lib belongs to the boot environment: a new one inherits
the choice and a rollback reverts it.

Only a choice made through ActiveProfile is stored.  A cpupm line edited by hand is reported as the active profile
within 10 s, as before, and lasts until the next start.  So a host left on `cpupm disable` with nothing stored starts
in balanced the first time this version runs.

A boot environment whose generation predates the stored profile runs its own, older solnix-power, which reads only
that boot environment's power.conf.  A rollback into one gets whatever its cpupm line says.

## Not in this version

The lid state (LidIsClosed is always false; the lid node is acpi_drv's ioctl, not a kstat), charge thresholds,
history and statistics, and devices other than the system battery and AC. Whether power-saver
(poll-mode) saves measurable power on lixi is not yet measured; read bst_rate on battery per profile.

## Tests

- `cargo test` under `dbus-run-session`: the kstat parser on lines from lixi (on AC; discharging; mAh units; no
  battery), the power.conf rewrite, and the D-Bus side with a recorder backend. Every object's GetAll answers and the
  reads match the kstats; a seat member's power-saver rewrites the cpupm line once; a plain user gets AccessDenied and
  power.conf is unchanged. Sabotaging the caller check fails the last test.
- The stored profile, with the recorder's power.conf as one boot environment's copy and its stored name as /var/lib:
  a seat member's choice is stored, and a start over another copy that still has the stock line comes up in it;
  stored performance over a balanced copy rewrites the cpupm line once, and a second start writes nothing; nothing
  stored over `cpupm disable` starts balanced and stores nothing; a torn name is no choice; a refused change and a
  hand-edited cpupm line store nothing.  The real state file round-trips, its directory created.  Each of these fails
  a test when broken: no balanced default, the stored name ignored, the choice not stored or stored only on a
  rewrite, a hand edit stored, a name matched by prefix, no directory made, a rewrite on every start.
- The keyboard light over a fake LED directory (two text files, as tphkey serves them): reads, a set writes "1\n" and
  announces it (both signals, source "external"), a level above the maximum is clamped, a negative one is refused
  and writes nothing, a change written by someone else is announced once as "internal" and an unchanged poll
  announces nothing, and a failed write or read is an error, not a level.  Dropping the clamp, announcing on every
  poll, or a wrong source each fail a test.
- Read-only on lixi (private bus, as root): COSMIC's own client calls (upower_dbus at the rev cosmic-settings pins)
  find the power-profiles backend (balanced), a present battery at 74.3%, pending charge, the
  battery-level-70-charging icon, and AC online; /etc/power.conf is unchanged after. With no daemon the same calls fail
  with ServiceUnknown, which is what COSMIC shows as "Backend not found".  That run predates the stored profile.  A
  daemon started by hand now puts power.conf in the start profile like any other, so to repeat it point
  SOLNIX_POWER_CONF and SOLNIX_POWER_STATE at copies.
