# GNOME keyring auto-unlock on a fingerprint login

**Status:** the solnix side is wired for this, and start-cosmic now pins the
default collection to `login` every session (2026-12-21); the remaining
per-user step is the `login` keyring's empty password.  Two things must be true,
not one: the `login` keyring must have an empty password, AND it must be the
Secret-Service default collection that apps store into.  solnix now guarantees
the second automatically; the first is the maintainer's one-time action below.

## What the maintainer wants

On lixi (the X1 Extreme Gen 5, COSMIC greeter), logging in with a fingerprint
should leave the GNOME keyring that apps use unlocked, so apps that use the
Secret Service (saved web logins, the ProtonMail bridge vault, tokens) work
without a second password prompt.  Today the keyring stays locked after a
fingerprint login, and Chrome raises a keyring-unlock prompt.

## Why it stays locked (the mechanism)

The login keyring is encrypted with the user's login password.
pam_gnome_keyring normally unlocks it by taking the password PAM received at
login.  A fingerprint login provides no password, so there is nothing to
decrypt the keyring with, and it stays locked.  This is identical on
Linux/GNOME and is not a solnix defect.

## How solnix is wired (already correct for the fix)

lixi-cosmic sets, in nix-config `nixos/solnix/lixi.nix`:

    services.gnome.gnome-keyring.enable = true;
    services.fprintd.enable = true;
    security.pam.services.greetd.fprintAuth = true;

`services.gnome.gnome-keyring.enable` makes `modules/config/pam.nix` emit, for
greetd (the one 64-bit PAM client, the COSMIC greeter's login):

    greetd  auth    optional  pam_gnome_keyring.so
    greetd  session optional  pam_gnome_keyring.so auto_start

The `auto_start` argument is what matters here.  In pam_gnome_keyring 50.0
(`pam/gkr-pam-module.c`), `pam_sm_open_session` runs:

    if (args & ARG_AUTO_START || password) {
        ret = unlock_keyring (ph, pwd, password, &need_daemon);
        if (ret != PAM_SUCCESS && need_daemon && (args & ARG_AUTO_START))
            ret = start_daemon (ph, pwd, true, password);
    }

On a fingerprint login `password` is NULL, but `ARG_AUTO_START` is set, so this
block still runs:

  * `unlock_keyring` with a NULL password sends the daemon an UNLOCK operation
    with zero arguments, which is an **empty-password unlock attempt**.
  * If no daemon is running yet, `start_daemon(..., is_user_login=true, NULL)`
    runs `gnome-keyring-daemon --login` and feeds it the empty password on
    stdin; `--login` uses it to unlock (or, on a fresh account, create) the
    login keyring.

So the session always attempts to unlock the login keyring with an **empty
password**, whatever authenticated the login.  If the login keyring's password
is empty, it unlocks on a fingerprint login with no further prompt.  If the
keyring is protected by the user's old login password (the normal case for an
account that was created under password login), the empty unlock is denied and
the keyring stays locked.  That denial is one of two reasons the maintainer
still gets a prompt.

The `gkr-pam: unable to locate daemon control file` line in
`/var/adm/messages` is **not** a defect.  On the first login the daemon is not
up when `unlock_keyring` runs, so `get_control_file` (gkr-pam-module.c:609)
reports no daemon and logs that line (:682) before `pam_sm_open_session`
(:946) calls `start_daemon`, which forks `gnome-keyring-daemon --login
--daemonize` and feeds it the empty password.  `setup_child` (:411-414) puts
`XDG_RUNTIME_DIR` into the daemon's environment before `execve`, so the daemon
writes its control socket to `$XDG_RUNTIME_DIR/keyring/control`, where
gkr-pam and apps look for it.  The message is the expected "no daemon yet, I'll
start one" path, logged every first login.  `XDG_RUNTIME_DIR` is set at PAM
time: greetd's illumos edit makes `/var/run/user/<uid>` and `pam.putenv`s it
(`pkgs/illumos/graphics/greetd-illumos.py`, in `session/worker.rs` after the
environment loop and before `pam.open_session`).  So the daemon-reach is
sound; the keyring stays locked because of the passphrase, not the socket.

## Why it stays locked, part two: the default-collection mismatch

The login keyring is only one of possibly several keyrings under
`~/.local/share/keyrings/`.  The Secret Service has a **default collection**:
the keyring an app stores into when it does not name one.  Chrome and the
ProtonMail bridge store into the default collection.  The file
`~/.local/share/keyrings/default` is a one-line pointer naming that keyring.

pam_gnome_keyring's `auto_start` unlocks only the `login` keyring.  If the
default collection is some other keyring, that keyring stays locked even when
`login` unlocks cleanly, and Chrome prompts for it.  On lixi the `default`
pointer names `Default_keyring` (a 3330-byte passphrase-protected keyring),
not `login`, so the auto-unlock and the keyring Chrome uses are two different
keyrings.  Emptying `login`'s password alone cannot stop the Chrome prompt:
Chrome never touches `login`.

The standard Linux/GNOME arrangement, and what NixOS gets on a fresh account,
is that `login` **is** the default collection.  A separate `Default_keyring`
appears when an app creates a default collection before a `login` keyring is
the default, which is how lixi's home ended up split.  The fix makes `login`
the default collection again.

## The fix: make `login` the empty-password default collection

The default-collection pointer is now handled by solnix: start-cosmic
(`pkgs/illumos/graphics/start-cosmic-log.sh`, spliced into the session's
start-cosmic) writes `login` into `$XDG_DATA_HOME/keyrings/default` every
session start, before `gnome-keyring-daemon --start` and before any app
resolves the default alias.  A gnome-keyring kr2 migration can still rewrite
that pointer (on lixi, 2026-12-17 08:58, one flipped it from `login` back to
`Default_keyring`, which sent the ProtonMail Bridge's vault key to a collection
pam did not unlock and cost the Bridge its vault), but start-cosmic rewrites it
back on the next login, so the flip cannot persist.  This leaves one per-user
step for the maintainer, the standard Linux/GNOME state for a fingerprint-only
laptop:

1. **The default collection points at `login`.**  Done by start-cosmic (above);
   nothing to do by hand.  Now the keyring Chrome and the bridge store into is
   the one `auto_start` unlocks.

2. **Give `login` an empty password.**  Then the `auto_start` unlock succeeds
   on every login path, fingerprint included.  This is the GNOME-documented
   behavior for passwordless/auto-login and fingerprint-only setups.  This step
   is per-user state (a keyring's password is its own content); solnix never
   reads or sets it.

The secrets previously in `Default_keyring` do not move: gnome-keyring has no
headless way to migrate items between collections, and we deliberately never
read a keyring's contents.  After the switch the maintainer re-enters those
secrets once (Chrome re-offers to save a login; the ProtonMail bridge logs in
once more and writes its vault to the now-default `login` keyring).  Inspect
both keyrings' item counts first (below) so the maintainer knows what he is
re-entering.

### The security tradeoff (at rest)

An empty keyring password means the login keyring is **not encrypted with a
separate passphrase**.  At rest the keyring file is protected only by its
filesystem permissions (mode 0600, owned by the user) and by whatever full-disk
encryption the pool provides.  Anyone who can read the file while the machine is
unlocked and booted can read the stored secrets.

This changes only the keyring's **at-rest** protection.  It does **not** weaken
login authentication: logging in still requires a valid fingerprint (or the
password).  For a single-user laptop with full-disk encryption this is the
common, reasonable choice, and it is the only way to get an auto-unlocking
keyring on a fingerprint-only login, since a fingerprint yields no key material
to decrypt a passphrase-protected keyring.

## Doing it headlessly (no Seahorse)

Seahorse is a GUI and is not packaged on solnix.  There is no CLI to change a
keyring password to empty (`secret-tool` has no change-password; the daemon has
no headless change-password).  The non-interactive path is delete-and-recreate:
move the existing `login.keyring` aside, and the next fingerprint login's
auto_start creates a fresh **empty-password** login keyring.  This destroys the
secrets stored in the old keyring (the user re-enters them once), so check what
it holds first.

`keyring-inspect.py` (lane keyring1) reads any keyring file's cleartext header
without unlocking it and reports the keyring name, whether it is
passphrase-protected (hash_iterations > 0), the item count, and each item's
attribute names.  Only the secrets themselves are encrypted, so the count and
the item names are readable without the password; the secrets are never read.
Run it on both `login.keyring` and `Default_keyring` to decide what the
maintainer re-enters.

### The runbook (over ssh to lixi, as the session user; no secret is read)

Log the maintainer out of the COSMIC session first so no daemon holds the
keyring files open (or run this from a text login).

1. Inspect, to report counts to the maintainer (read-only, no secret):

       cd ~/.local/share/keyrings
       cat default                                        # shows the current default (Default_keyring)
       python3 /var/tmp/keyring-inspect.py login.keyring
       python3 /var/tmp/keyring-inspect.py Default_keyring

2. The default collection pointer is pinned to `login` by start-cosmic on every
   login (above), so there is nothing to set by hand.  To apply it before the
   next login (e.g. from a text login), write it directly, backing up the old
   pointer:

       cd ~/.local/share/keyrings
       ts=$(date +%Y%m%d-%H%M%S)
       [ -f default ] && cp -p default "default.bak-$ts"
       printf login > default

3. Empty `login`'s password by delete-and-recreate (backs up the old file):

       cd ~/.local/share/keyrings
       ts=$(date +%Y%m%d-%H%M%S)
       [ -f login.keyring ] && cp -p login.keyring "login.keyring.bak-$ts" \
         && mv login.keyring "removed-login.keyring.$ts"
       ls -la

   The next fingerprint login's `auto_start` runs `gnome-keyring-daemon
   --login` with the empty password, which creates a fresh empty-password
   `login` keyring; the `default` pointer now names it, so apps store there.

To revert: restore `default.bak-*` to `default` and the
`removed-login.keyring.*` backup to `login.keyring` before the next login.

## The maintainer test

After the keyring has an empty password, log in with a fingerprint, then in the
COSMIC session:

    secret-tool store --label=test svc keyring1-test user gburd   # type anything
    secret-tool lookup svc keyring1-test user gburd               # prints it, NO keyring-password prompt

A lookup that returns the value with no "unlock keyring" prompt confirms the
default collection (now `login`) is unlocked.  Then the two end-to-end checks
the maintainer reported as broken:

  * Open Chrome; it must not raise a GNOME keyring unlock prompt.
  * The ProtonMail bridge's CPU use must settle to idle.  The bridge hot-spins
    while its Secret-Service vault access keeps failing (see pmbridge1); once
    `org.freedesktop.secrets` answers and the vault reads succeed, that retry
    stops.  If the bridge still spins after the keyring works, the follow-up is
    a backoff in `pkgs/illumos/web/protonmail-bridge.nix` so a mail bridge
    never burns CPU on a persistent credential-store error.

Clean up the test item: `secret-tool clear svc keyring1-test user gburd`.
