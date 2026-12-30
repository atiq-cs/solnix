# solnix: keep the session's output. greetd hands the session its VT and there is no journald, so cosmic-session, the
# compositor and every applet wrote into nothing, and a frozen session left no evidence (measured 2026-11-13). Each login
# appends to its own $XDG_STATE_HOME/cosmic-session/session-<time>.log; the newest 5 are kept.
# Each log is capped (journald's SystemMaxUse does this on NixOS): BE 55's panel looped on one protocol error and wrote
# 14.9 GB in 25 min. A watcher checks every 10 s and cuts the log back to its first 64 MiB, where the first errors are,
# then a marker line and the last 1 MiB, so the end of a session (a crash after a flood) is kept too. The writers hold
# the log O_APPEND, so they never block or fail and go on at the new end: it stays below about 65 MiB + 10 s of output.
d="${XDG_STATE_HOME:-$HOME/.local/state}/cosmic-session"
if mkdir -p "$d" 2>/dev/null && [ -w "$d" ]; then
    ls -1t "$d"/session-*.log 2>/dev/null | tail -n +5 | while read -r f; do rm -f "$f"; done
    l="$d/session-$(date +%Y%m%dT%H%M%S).log"
    exec >> "$l" 2>&1
    echo "start-cosmic: $(date -u +%Y-%m-%dT%H:%M:%SZ) pid $$ user $(id -un) display ${WAYLAND_DISPLAY:-unset}"
    # $$ stays this pid after the exec below (dbus-run-session), so the watcher ends with the session.
    ( set +e; trap '' HUP; while kill -0 $$ 2>/dev/null; do
        sleep ${SOLNIX_LOG_CHECK_S:-10}
        # find -size counts 512-byte blocks; dd seek= without conv=notrunc truncates there (POSIX). The two SOLNIX_LOG_*
        # variables are for scripts/test-start-cosmic-log.sh.
        if [ -n "$(find "$l" -size +$((${SOLNIX_LOG_CAP_MB:-64} * 2048)) 2>/dev/null)" ]; then
            tail -c 1048576 "$l" > "$l.tail" 2>/dev/null
            dd if=/dev/null of="$l" bs=1048576 seek=${SOLNIX_LOG_CAP_MB:-64} count=0 2>/dev/null &&
                { echo "start-cosmic: $(date -u +%Y-%m-%dT%H:%M:%SZ) log over ${SOLNIX_LOG_CAP_MB:-64} MiB: output dropped up to the last 1 MiB, which follows"
                  cat "$l.tail"; } >> "$l"
            rm -f "$l.tail"
        fi
      done ) < /dev/null > /dev/null 2>&1 &
fi
export RUST_BACKTRACE="${RUST_BACKTRACE:-1}"   # a panic prints where it happened
# solnix: raise cosmic-comp's log level so the KMS/DRM surface path is diagnosable from the session
# log above (there is no journald, and the compositor otherwise logs at warn in this release build).
# The external-monitor "Enable display" failure lands in cosmic_comp::backend::kms (connector_added,
# apply_config_for_outputs -> initialize_output) and smithay::backend::drm (DrmCompositor::new,
# find_supported_format), so those two targets at debug capture why a secondary head fails to bind a
# CRTC+framebuffer.  Use the module-qualified target cosmic_comp::backend, not bare cosmic_comp: the
# compositor's logger (src/logger/mod.rs) reads RUST_LOG, then add_directive(cosmic_comp=warn), and
# tracing-subscriber's EnvFilter replaces an equal-specificity directive (DirectiveSet::add orders by
# target length, not level), so a bare `cosmic_comp=debug` would be overridden back to warn; a longer
# target is more specific and survives.  A default (:=), so a hand-set RUST_LOG still wins.
export RUST_LOG="${RUST_LOG:-cosmic_comp::backend=debug,smithay::backend::drm=debug}"

# solnix: publish the session bus at the well-known path $XDG_RUNTIME_DIR/bus, as NixOS's systemd
# user instance does, instead of the ephemeral /tmp/dbus-<random> that the upstream start-cosmic's
# `dbus-run-session` creates.  illumos has no systemd user session and no pam-created session bus, so
# session daemons that cannot inherit this process's environment have no way to find the bus: the
# ProtonMail Bridge autostart (a nix-config .desktop whose wrapper re-execs with a clean env) could
# not reach gnome-keyring's Secret Service and never unlocked its vault, and the lx-apps launcher
# already looks for exactly $XDG_RUNTIME_DIR/bus (modules/config/lx-app-helper.sh) and silently ran
# without the bus because nothing created it.  Start a session dbus-daemon bound to that path and
# export DBUS_SESSION_BUS_ADDRESS; the upstream tail below then runs cosmic-session directly on this
# bus (its `[ -z DBUS_SESSION_BUS_ADDRESS ]` check skips dbus-run-session), so the whole session
# tree and every session service share one discoverable bus.  Guarded so it is a no-op when a bus is
# already set (a nested or re-entered session) or XDG_RUNTIME_DIR is missing.
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -n "${XDG_RUNTIME_DIR:-}" ] && [ -d "$XDG_RUNTIME_DIR" ] \
    && command -v dbus-daemon >/dev/null 2>&1; then
    bus_sock="$XDG_RUNTIME_DIR/bus"
    # A stale socket from a crashed session: dbus-daemon refuses to bind over it, so clear it first.
    [ -S "$bus_sock" ] && rm -f "$bus_sock" 2>/dev/null
    # --fork daemonizes (the parent returns at once) and --print-address writes the address before
    # forking, so the daemon lives for the session (reparented to init, not killed when this shell
    # execs cosmic-session below) and exits on its own when the last client disconnects at session
    # end.  Bind it to the well-known path so every session client finds the same bus.
    if dbus-daemon --session --address="unix:path=$bus_sock" --fork --print-address >/dev/null 2>&1 \
        && [ -S "$bus_sock" ]; then
        export DBUS_SESSION_BUS_ADDRESS="unix:path=$bus_sock"
        echo "start-cosmic: session bus at $bus_sock"
    else
        echo "start-cosmic: could not start a session bus at $bus_sock; falling back to dbus-run-session" >&2
    fi
fi

# solnix: pin the GNOME-keyring default collection to `login` every session, before the
# upstream tail below runs `gnome-keyring-daemon --start --components=...,secrets,...` and
# before any app resolves the Secret Service "default" alias.
#
# Why this is here and not left to per-user state: the Secret Service's default collection
# (the keyring an app stores into when it names none) is chosen by the one-line pointer file
# $XDG_DATA_HOME/keyrings/default.  pam_gnome_keyring's auto_start unlocks the `login` keyring
# (./pam.nix), so `login` must BE the default for a fingerprint login to leave the apps'
# keyring unlocked (docs/fingerprint-keyring-unlock.md).  A gnome-keyring kr2 migration can
# rewrite that pointer: on one laptop (2026-12-17 08:58) a migration flipped it from `login` back to
# `Default_keyring`, so the ProtonMail Bridge's libsecret helper then stored and read its vault
# key in a collection pam did not unlock; a startup that read the wrong collection could not
# decrypt vault.enc, the Bridge wiped the vault, the account was lost, and every Hylki login got
# "no such user".  Rewriting the pointer at each session start makes `login` the deterministic
# default no migration can undo, so a pointer flip can never again send the Bridge to the wrong
# collection.  This touches only WHICH collection is default, never a keyring's contents.
keyringdir="${XDG_DATA_HOME:-$HOME/.local/share}/keyrings"
if [ -n "${HOME:-}" ] && mkdir -p "$keyringdir" 2>/dev/null && [ -w "$keyringdir" ]; then
    want=login
    cur=$(cat "$keyringdir/default" 2>/dev/null) || cur=
    if [ "$cur" != "$want" ]; then
        # Keep the pointer we are replacing (first change of a session) so the maintainer can
        # see what it was and revert by hand if a future default ever needs to differ.
        [ -f "$keyringdir/default" ] \
            && cp -p "$keyringdir/default" "$keyringdir/default.start-cosmic-bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null
        printf '%s' "$want" > "$keyringdir/default" \
            && echo "start-cosmic: pinned keyring default collection to '$want' (was '${cur:-unset}')"
    fi
fi
