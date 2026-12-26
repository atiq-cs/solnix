# Aging /var/tmp

`/var/tmp` is on disk and survives a reboot, and nothing on illumos empties it.  Build logs,
editor swap files, and unpacked source trees stayed there for good; one laptop reached 58 GB.
NixOS removes what has gone unused for 30 days, and solnix now does the same.  (`/tmp` needs
nothing: it is swap-backed and empty at every boot.)

## What to set

Nothing, for the NixOS behavior.  The defaults are:

```nix
solnix.varTmp.prune = {
  enable = true;       # svc:/site/solnix-tmp-age
  maxAgeDays = 30;     # NixOS: tmp.conf, `q /var/tmp 1777 root root 30d`
};
```

NixOS has no option for this age; there one overrides the systemd-tmpfiles rule.  solnix has no
systemd-tmpfiles (`systemd.tmpfiles.rules` is accepted and ignored), so the option is its own.

The service makes its first pass 15 minutes after it starts and then one every 24 hours, which
is the schedule of NixOS's `systemd-tmpfiles-clean.timer`.  Each pass writes one line to
`svcs -L solnix-tmp-age`.  To see what a pass would remove without removing anything:

```sh
perl /path/to/modules/config/tmp-age.pl -n /var/tmp $((30 * 86400))
```

## What is removed and what is kept

The rules are those of systemd-tmpfiles (v261, `dir_cleanup()` in `src/tmpfiles/tmpfiles.c`):

- A regular file, symlink, or FIFO goes when its access, modification, and status-change times
  are _all_ older than the age.  `touch -t` on an old date does not make a file old, because it
  sets the change time to now.  solnix pools have `atime=off`, so the access time is the
  creation time unless something set it.
- A symlink is judged by its own times and removed as itself.  It is never followed, so a link
  to a file elsewhere (a `result` link from `nix-build`, for one) loses only the link.
- A directory goes only when it is empty at the end of the pass and was already old before the
  pass looked inside.
- A file that a process holds a BSD lock on (`flock(3C)`) is kept, however old.  A file that a
  process merely has open is not protected: it is unlinked, and the process keeps its
  descriptor until it closes it.  This is NixOS's behavior too.
- Files with the sticky bit, sockets, doors, and device nodes are kept.
- A file system mounted below `/var/tmp` is not entered.

To keep something in `/var/tmp`, hold a lock on it, or put it somewhere else.

## Where this departs from NixOS

- Directories are aged by modification and change time.  systemd uses access, birth, and
  modification time; illumos `stat(2)` reports no birth time, and without `O_NOATIME` the pass
  itself would refresh every directory's access time on a dataset with `atime=on`.  The change
  time is never older than the birth time, so a directory unpacked with old dates is kept as on
  NixOS.  Two differences follow: a directory that lost a file stays one more age after it
  empties, and listing an empty directory does not keep it (on a pool with `atime=off`, the
  solnix default, listing never did).
- Every socket is kept.  systemd keeps only those listed as live in `/proc/net/unix`; illumos
  has no such list.
- The lock probe takes a shared lock where systemd takes an exclusive one, because illumos
  refuses an exclusive `flock()` on a descriptor opened read-only.  A file whose holder has
  only a shared lock is therefore not seen as locked.
- The pass runs at normal I/O priority; systemd runs it in the idle I/O class.

## Why a perl script and not find

The service runs as root in a directory any user can write to.  illumos `find ... -delete`
turns off its change-directory mode and removes each entry by its full path, and it opens each
directory by full path as well.  A local user who replaces a directory under `/var/tmp` with a
symlink at the right moment makes root delete files somewhere else.  `tmp-age.pl` changes into
each real subdirectory, compares where it arrived with what it saw before (device and inode),
does nothing there if they differ, and removes entries only by single names relative to the
directory it stands in.  `scripts/test-tmp-age.sh` has a case for each rule above, including the
swap, and for each a control in which the rule's line is deleted and the case must fail.
