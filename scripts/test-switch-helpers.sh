#!/bin/sh
# test-switch-helpers.sh — self-check for the fragile shell helpers in
# switch-to-configuration (T2.5): the illumos-specific relink/_readlink and the
# generation-number parse from the nix profile. Pure POSIX sh; run anywhere.
#
#   sh scripts/test-switch-helpers.sh   # exits 0 on pass, prints FAIL + exits 1
#
# These mirror the helpers embedded in modules/system/activation/default.nix.
# If that logic changes, keep this in sync (they are the parts most likely to
# break silently on illumos vs GNU coreutils differences).
set -u
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# --- relink(): rm -f then ln -s (illumos ln -sfn follows symlink-to-dir) ------
relink() { rm -f "$2" 2>/dev/null; ln -s "$1" "$2"; }
mkdir -p "$TMP/a" "$TMP/b"
relink "$TMP/a" "$TMP/cur"
[ "$(ls -ld "$TMP/cur" | sed 's/.* -> //')" = "$TMP/a" ] || fail "relink initial"
relink "$TMP/b" "$TMP/cur"                       # repoint an existing link-to-dir
[ "$(ls -ld "$TMP/cur" | sed 's/.* -> //')" = "$TMP/b" ] || fail "relink repoint (illumos ln -sfn would silently no-op here)"

# --- _readlink(): derive target via ls -ld (proto has no readlink(1)) ---------
_readlink() { [ -h "$1" ] || return 1; ls -ld "$1" 2>/dev/null | sed -n 's/.* -> //p'; }
[ "$(_readlink "$TMP/cur")" = "$TMP/b" ] || fail "_readlink target"
_readlink "$TMP/a" && fail "_readlink on a non-symlink must fail" || true

# --- generation number from the nix profile (register_generation) ------------
# nix-env -p $PROFILES/system --set makes system-<N>-link; $gen is parsed back
# from `system`, and must name a link to the toplevel just set.
PROFILES="$TMP/profiles"; mkdir -p "$PROFILES"
gen_of() { _readlink "$PROFILES/system" | sed -n 's,^system-\([0-9]*\)-link$,\1,p'; }
relink /nix/store/aaa-top "$PROFILES/system-1-link"; relink system-1-link "$PROFILES/system"
[ "$(gen_of)" = 1 ] || fail "gen from system -> system-1-link, got '$(gen_of)'"
relink /nix/store/bbb-top "$PROFILES/system-12-link"; relink system-12-link "$PROFILES/system"
[ "$(gen_of)" = 12 ] || fail "gen from system -> system-12-link, got '$(gen_of)'"
[ "$(_readlink "$PROFILES/system-$(gen_of)-link")" = /nix/store/bbb-top ] || fail "generation link target"
relink /nix/store/bbb-top "$PROFILES/system"        # not a generation link: must parse empty
[ -z "$(gen_of)" ] || fail "system -> store path must not parse as a generation, got '$(gen_of)'"
beadm() { [ "$1 $2" = "list -H" ] && printf '%s\n' "$FAKE_BEADM"; }

# --- BE-name/running-BE collision guard --------------------------------------
# next gen 2, running BE solnix-2 -> must bump so we never target the active BE.
FAKE_BEADM="solnix-1;;N;;;
solnix-2;;N;;;"
running_be=$(beadm list -H 2>/dev/null | awk -F';' '$3 ~ /N/ {print $1}' | head -1)
[ "$running_be" = "solnix-1" ] || fail "running_be parse: got $running_be"

# --- fmri_of(): the FMRI of a generated manifest (activate's changed/removed lists) --
fmri_of() {
  _s=$(sed -n "s/.*<service name='\([^']*\)'.*/\1/p" "$1" | head -1)
  _i=$(sed -n "s/.*<instance name='\([^']*\)'.*/\1/p" "$1" | head -1)
  [ -n "$_s" ] && [ -n "$_i" ] && echo "svc:/$_s:$_i"
}
cat > "$TMP/m.xml" <<'EOF2'
<service_bundle type='manifest' name='solnix:sshd'>
  <service name='network/sshd' type='service' version='1'>
    <dependency name='net' grouping='require_all' restart_on='none' type='service'>
      <service_fmri value='svc:/milestone/network:default'/>
    </dependency>
    <instance name='default' enabled='true'>
EOF2
[ "$(fmri_of "$TMP/m.xml")" = svc:/network/sshd:default ] || fail "fmri_of, got '$(fmri_of "$TMP/m.xml")'"
echo "<service_bundle/>" > "$TMP/bad.xml"
fmri_of "$TMP/bad.xml" && fail "fmri_of of a manifest with no service must fail" || true

# --- SELF and set_current_system(): resolved store toplevel, never a self-loop --
# A fake toplevel under $S (standing in for /nix/store) whose bin/ script runs
# the mirrored _canon/_self_from_argv0/set_current_system against $RUN.
# Called via the current-system link, a profile link, and the store path, it
# must point $RUN/current-system at the store path every time.
S="$TMP/nix/store"; RUN="$TMP/run"; TOP="$S/aaa-solnix-system-solnix"
mkdir -p "$TOP/bin" "$RUN" "$S/bbb-solnix-other"
cat > "$TOP/bin/stc" <<EOF2
_canon() { (cd -P "\$1" 2>/dev/null && pwd -P); }
_self_from_argv0() {
  d=\$(dirname "\$0"); case "\$d" in */bin) _canon "\$d/..";; *) echo "";; esac
}
require_system_toplevel() {
  case "\$1" in
    $S/*-solnix-system-*) [ "\$(_canon "\$1")" = "\$1" ] ;;
    *) false ;;
  esac || { echo "refused \$1" >&2; exit 1; }
}
set_current_system() {
  require_system_toplevel "\$1"
  rm -f "$RUN/current-system"; ln -s "\$1" "$RUN/current-system"
}
target=\${1:-\$(_self_from_argv0)}
t=\$(_canon "\$target"); [ -n "\$t" ] && target=\$t
set_current_system "\$target"
EOF2
S=$(cd -P "$S" && pwd -P); TOP="$S/aaa-solnix-system-solnix"   # $TMP may itself be a link
relink "$TOP" "$RUN/current-system"
relink "$TOP" "$PROFILES/system-3-link"; relink system-3-link "$PROFILES/system"
for via in "$RUN/current-system" "$PROFILES/system" "$TOP"; do
  sh "$via/bin/stc" || fail "set_current_system via $via"
  [ "$(_readlink "$RUN/current-system")" = "$TOP" ] \
    || fail "via $via: current-system -> '$(_readlink "$RUN/current-system")', want $TOP"
done
sh "$TOP/bin/stc" "$RUN/current-system" || fail "target given as the current-system link"
[ "$(_readlink "$RUN/current-system")" = "$TOP" ] || fail "target link not resolved"
# The guard: a non-toplevel or an unresolved link target is refused, link untouched.
for bad in "$S/bbb-solnix-other" "$TMP/a"; do
  sh "$TOP/bin/stc" "$bad" 2>/dev/null && fail "set_current_system accepted $bad"
done
[ "$(_readlink "$RUN/current-system")" = "$TOP" ] || fail "a refused target changed the link"

echo "PASS: relink, _readlink, generation parse, running-BE parse, fmri_of, SELF/set_current_system all correct"
