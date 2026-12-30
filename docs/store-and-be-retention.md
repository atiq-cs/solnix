# Bounding the Nix store and the boot environments

A solnix machine that is rebuilt often grows in two places: every `solnix-rebuild switch` or
`boot` adds a system generation, whose closure stays in `/nix/store`, and a boot environment
(BE) `solnix-<N>` for it.  Neither went away by itself; one laptop reached 102 BEs, 107
generations and a 232 G store.  This page says what to set and what it removes.

## What to set

```nix
nix.gc = {
  automatic = true;                       # default false
  dates = "weekly";                       # default [ "03:15" ] (daily at 03:15)
  options = "--delete-older-than 30d";    # default ""
};
```

These are NixOS's options (`services/misc/nix-gc.nix`) with the same meaning:
`svc:/system/nix-gc` runs `nix-collect-garbage <options>` at the given times, as root.

`dates` is one string or a list, in local time.  solnix has no systemd timers, so it accepts
a subset of NixOS's calendar forms: `"hourly"`, `"daily"`, `"weekly"` (Monday 00:00),
`"monthly"` (the first, 00:00), `"HH:MM"` (every day) and `"Mon HH:MM"` (that weekday).
Anything else fails the build with a message that lists these.  A run missed while the
machine was off happens when it next starts.

`options` decides how much goes:

| `options` | generations deleted | store paths deleted |
|---|---|---|
| `""` | none | only what no generation, profile or other GC root refers to |
| `"--delete-older-than 30d"` | of every profile: those older than 30 days, except the current one and the newest of the old ones | theirs, unless something else still refers to them |
| `"-d"` | of every profile: all but the current one | theirs, likewise |

"Every profile" includes each user's profile and home-manager generations, as on NixOS.
Prefer `--delete-older-than`: it always leaves the newest generation, so generation numbers
are never used twice.  After `-d` on a profile that was rolled back, the next generation gets
the number of a deleted one.  If a BE of that number still exists and holds another system,
`solnix-rebuild` stops before it registers the generation and says so, with the ways out:
register what that BE holds as its generation again, destroy the BE, or rename it (below).
With `options = ""` no generation is ever deleted, so no BE is either: the store and the BEs
are bounded only when `options` deletes generations.

## What happens to boot environments

A BE goes when its generation is gone.  `reap-be` (in every toplevel's `bin/`) runs before
every `solnix-rebuild switch` and `boot` makes its new BE, and inside each `nix-gc` run, and
destroys BE `solnix-<N>` when `/nix/var/nix/profiles/system-<N>-link` no longer exists.  This
is what NixOS does with boot menu entries when it installs the bootloader; solnix also does
it right after a collection, because a BE holds disk space and a menu entry does not.

It destroys a BE only if that BE existed, with no flag in `beadm list`, when the machine
booted.  init records the list before it starts SMF (the `be::sysinit` line install-be puts in
every BE's inittab runs `reap-be note`, which writes `/etc/svc/volatile/solnix-be-at-boot`),
when no service runs and nobody is logged in; run at any later time `reap-be note` writes
nothing.  The flags alone are not enough: every rebuild makes its new BE the boot default, and
the BE that was the default until then shows no flag, although it is the one to go back to.
So it never destroys:

- the running BE (`N`), the boot default (`R`), or a BE staged for the next boot only (`T`,
  from `beadm activate -t`), whatever happened to their generations;
- a BE that was running, the default or staged when the machine booted, one that carried a
  flag at any run since, and one made since boot: these wait for the next boot;
- a BE whose name is not exactly `solnix-<N>`: it did not make it;
- a BE with a ZFS snapshot that beadm did not make, on it or as its origin (beadm names its
  own `YYYY-MM-DD-HH:MM:SS`); it never forces an unmount, so a mounted BE stays too;
- anything at all when the system profile is missing (the store dataset is not mounted) or
  `beadm list` does not show exactly one running BE and one boot default.

With no record of the boot environments at boot (the machine booted a BE laid before its inittab
had that line, `beadm list` had not answered after 20 seconds, at which point the boot goes on
without it, or the file was removed), nothing is destroyed until the next boot.

`reap-be -n` prints what it would destroy and changes nothing.

Two consequences.  A machine that is not rebooted keeps every BE made since it booted, and
their closures.  And the BE you boot into and the default you keep are safe from any number
of rebuilds and collections in between.

A BE that stays must still boot, and its programs are in the shared store.  So every BE gets
a GC root, `/nix/var/nix/gcroots/solnix-be/<BE>`, that names its toplevel and lasts until the
BE is destroyed.  This matters when the boot default is older than the newest generation (a
new BE staged boot-once, the old default kept): `nix-collect-garbage` keeps only the
profile's current generation, and without the root it would empty the BE the machine boots
by default.  The cost is that a BE which cannot be destroyed keeps its closure in the store.

## Keeping a boot environment for good

Rename it and its root; a name that is not `solnix-<N>` is never touched:

```sh
pfexec beadm rename solnix-62 known-good
pfexec mv /nix/var/nix/gcroots/solnix-be/solnix-62 /nix/var/nix/gcroots/solnix-be/known-good
```

Do both: the root is found by the BE's name, and a root with no BE of its name is removed.

`beadm rename` does not work on every BE (measured, three runs each, illumos 4a5822399e):

| the BE is | `beadm rename` |
|---|---|
| not flagged, not mounted | works |
| boot-once pending (`T`) | works; the flag follows the new name |
| mounted | reports "Mount failed" (exit 179), yet the BE is renamed and left unmounted: check `beadm list` |
| the boot default (`R`) while another BE runs | "Unmount failed" (exit 200), not renamed |
| the running BE (`N`) | "Renaming the active BE is not supported" (exit 218) |

To rename the boot default, make another BE the default first (`beadm activate <other>`),
rename, and activate it again under its new name if it is to stay the default.  The running
BE can be renamed only from another BE.

A snapshot with a name of your own (`zfs snapshot rpool/ROOT/solnix-62@known-good`) also
keeps the BE it is on, but it does not stay put: `beadm activate` promotes the activated BE,
which moves the older snapshots of the BE it was cloned from onto it.  A snapshot taken by
hand can therefore end up on whichever BE was made the default later, and protect that one.

## A machine like the laptop

With the settings at the top, on the list as it stood on 2026-12-26 (102 BEs, the default
`solnix-105`, the running `solnix-107`), the first run would:

- delete the system generations older than 30 days except the newest of them (by the BEs'
  creation times, 63 are that old), and likewise the old generations of every user profile;
- destroy the BEs of those generations, about 60, at the first run after the machine has
  booted a generation that has this feature.  A BE that holds a snapshot with a name
  of its own stays, with its closure (`solnix-50@desk4ro` keeps `solnix-50`);
- keep `solnix-105` and `solnix-107` and everything they need, whatever their age;
- free the store paths only those generations used.

It will not remove a BE younger than 30 days, or one made since the last boot, so the count
settles at about one month of rebuilds.  There is no limit on the number of BEs as such; `-d` in place of
`--delete-older-than` is the strongest setting, and leaves the current generation, the
default, the running BE and a staged one.

Before turning it on, rename any old BE that must stay (above): `solnix-62` was once marked
known-good with a snapshot, and the two `known-good` snapshots are now on `solnix-105`, which
they keep.


To see what a run would do, as root:

```sh
nix-env -p /nix/var/nix/profiles/system --delete-generations 30d --dry-run
/run/current-system/bin/reap-be -n      # after generations are deleted; prints what is kept, and why
```

To collect now rather than at the next date, as root:

```sh
/run/current-system/bin/reap-be roots && nix-collect-garbage --delete-older-than 30d && /run/current-system/bin/reap-be
```

(`svcadm restart nix-gc` does not start a collection.)  The service logs to
`/var/svc/log/system-nix-gc:default.log`.  If it says a BE "boots next but has no generation
link and no GC root", it collects nothing until that BE has a root (a link in
`/nix/var/nix/gcroots/solnix-be/` named after the BE, to its toplevel) or is no longer the
default: it cannot tell what that BE needs from the store.
