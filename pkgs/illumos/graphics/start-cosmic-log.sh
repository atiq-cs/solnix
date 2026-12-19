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
