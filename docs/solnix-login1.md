# solnix-login1: suspend, power off, inhibitor locks and the lid for COSMIC

COSMIC asks systemd-logind (org.freedesktop.login1 on the system bus) to suspend, power off and reboot, and listens for
its PrepareForSleep signal. NixOS has logind as part of systemd. illumos has no systemd, and seatd already has the
seat, so solnix-login1 (src/solnix-login1, Rust with zbus, MIT) serves the Manager calls COSMIC makes and nothing else.
It is off by default: `services.logind.enable` (see "Turning it on").

What COSMIC 1.11 calls, as solnix builds it (cosmic-build.sh passes --no-default-features, so the logind features of
cosmic-session, cosmic-greeter and cosmic-comp are off and their calls are not compiled in):

| caller | calls |
|---|---|
| cosmic-applet-power (panel) | Manager.Suspend(true), Reboot(true), PowerOff(true); the lock button: GetUser, User.Sessions, Session.Lock |
| cosmic-osd (restart, shut down dialogs) | Manager.SetRebootToFirmwareSetup (error ignored), Reboot(true), PowerOff(true) |
| cosmic-applet-time, cosmic-settings-daemon | the PrepareForSleep(false) signal: refresh the clock after a resume |
| cosmic-idle, the Suspend key | the system_actions command, `systemctl suspend` upstream; solnix's cosmic-settings-daemon makes it the Manager.Suspend call (dbus-send) |
| cosmic-osd polkit agent, cosmic-settings-daemon backlight | Session /session/auto Id and SetBrightness: unused on solnix (no polkit; the backlight is not udev's) |

| call | answer |
|---|---|
| Suspend | root or the console user; not while a sleep block lock is held (BlockedByInhibitorLock) or another action runs (OperationInProgress); SleepVerbNotSupported when `uadmin 3 21` fails. Then, in the background: PrepareForSleep(true), wait for the sleep delay locks (InhibitDelayMaxSec at most), `uadmin 3 20`, and PrepareForSleep(false) once it returns |
| PowerOff, Reboot | the same checks on shutdown locks; PrepareForShutdown(true), the delay locks, then `init 5` or `init 6` |
| CanSuspend, CanPowerOff, CanReboot | "yes" for root and the console user, "no" for others; CanSuspend is "na" without S3 |
| Inhibit(what, who, why, mode) | a lock held until every copy of the returned fd is closed. Delay locks (sleep, shutdown) for anyone; block locks for root and the console user, except idle |
| ListInhibitors, BlockInhibited, DelayInhibited, InhibitDelayMaxUSec, HandleLidSwitch, LidClosed, PreparingForSleep, PreparingForShutdown | as logind |

The lid: acpi_drv's lid node (/devices/pseudo/acpi_drv@0:lid, ACPI_DRV_IOC_LID_STATUS) is read once a second. A close
(open, then closed) suspends unless `HandleLidSwitch=ignore` or a handle-lid-switch block lock is held, as logind's
LidSwitchIgnoreInhibited=yes does it: a sleep block lock does not stop a lid suspend. A lid that is already closed
when the service starts does nothing.

Departures from NixOS, and why:
- No polkit. The caller's uid and pid come from the bus (GetConnectionCredentials: dbus-daemon has them from
  getpeerucred), as solnix-power and solnix-timedate do. "The active session" is the console user, the owner of
  /dev/vt/console_user, which greetd gives the session user at login (VT_SET_CONSUSER, then di_devperm_login, as
  login(1) does). That stands in for polkit's allow_active, which is what logind's policy gives these actions.
- No sessions, seats or users. seatd has the seat. The panel's lock button reads User and Session objects, but on
  solnix nothing locks (the greeter's locker is not started: desktop-cosmic.nix), so a Lock that answered would lie.
- Only HandleLidSwitch (suspend or ignore) and InhibitDelayMaxSec are read; any other logind.conf key is refused at
  start, so a setting the service can't honour is not silently dropped.
- Suspend is `uadmin 3 20`, which audits the freeze and the thaw. PowerOff and Reboot are init's runlevels 5 and 6,
  which stop SMF services in order, as logind starts poweroff.target and reboot.target.

## Turning it on

`services.logind.enable = true;` needs `services.dbus.enable`. It stays off by default until the cpr fixes that let
an x86 machine resume from S3 (the S3 kernel batch) are in the running kernel; then desktop-cosmic will default it
on. Until a machine has `S3-support enable` in /etc/power.conf, CanSuspend says "na" and Suspend is refused, so the
service still gives the panel working restart and shut-down buttons and never suspends.

Tests: `cargo test` under dbus-run-session (src/solnix-login1/src/tests.rs), with a recorder in place of uadmin and
init: the signal and lock order of a suspend, the InhibitDelayMaxSec cap, another user refused with nothing run (the
negative control), a block lock refusing the suspend, no S3, and the lid. Mutants (no delay wait, no caller check, no
block check, no lid edge) each fail a test. SOLNIX_LOGIN1_HOOK runs a program in place of uadmin, init and the lid
read, for an end-to-end test of the built binary on the system bus without a real suspend (src/solnix-login1/src/sys.rs).
