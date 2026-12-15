# GNOME keyring auto-unlock on a fingerprint login

**Status:** the solnix side is already wired for this; the remaining step is
per-user keyring state (2026-12-15).

## What the maintainer wants

On lixi (the X1 Extreme Gen 5, COSMIC greeter), logging in with a fingerprint
should leave the GNOME login keyring unlocked, so apps that use the Secret
Service (saved web logins, the ProtonMail bridge vault, tokens) work without a
second password prompt.  Today the keyring stays locked after a fingerprint
login.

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
the keyring stays locked.  That denial is today's symptom.

## The fix (option 1: empty the login-keyring password)

Give the user's login keyring an **empty password**.  Then the auto_start
unlock above succeeds on every login path, fingerprint included.  This is the
GNOME-documented behavior for passwordless/auto-login and fingerprint-only
setups.

No solnix module change and no BE rebuild are needed: the PAM/daemon wiring is
already in place.  The action is entirely per-user keyring state under
`~/.local/share/keyrings/`.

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

`keyring-inspect.py` (lane keyring1) reads a `login.keyring` file's cleartext
header without unlocking it and reports the keyring name, whether it is
passphrase-protected (hash_iterations > 0), the item count, and each item's
attribute names.  Only the secrets themselves are encrypted, so the count and
the item names are readable without the password.  Use it to decide
delete-vs-keep before blanking the keyring.

## The maintainer test

After the keyring has an empty password, log in with a fingerprint, then in the
COSMIC session:

    secret-tool store --label=test svc keyring1-test user gburd   # type anything
    secret-tool lookup svc keyring1-test user gburd               # prints it, NO keyring-password prompt

A lookup that returns the value with no "unlock keyring" prompt confirms the
login keyring is unlocked.  Any Secret-Service app (the ProtonMail bridge,
saved browser logins) is then usable without a second password prompt.
