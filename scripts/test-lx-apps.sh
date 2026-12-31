#!/usr/bin/env bash
# test-lx-apps.sh -- solnix.lxApps / solnix.lxAppsZone (modules/config/lx-apps.nix). Eval checks (floki): the
# solnix-lx-apps-dirs service depends on solnix-create-homes only when a zone user drives that service (createHome =
# true), so a host whose users' homes already exist (createHome = false) does not dead-end the dirs service offline on a
# dependency that was never instantiated.
set -u
F=$(cd "$(dirname "$0")/.." && pwd); bad=0
ok() { echo "ok: $1"; }; fail() { echo "FAIL: $1"; bad=1; }
command -v nix > /dev/null && [ "$(uname -s)" = Linux ] || { echo "not a nix Linux host: skipping"; exit 0; }
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1 | tail -1; }
want() { out=$(ev "$3" "$4"); if echo "$out" | grep -qE "$2"; then ok "$1"; else fail "$1: got: $out"; fi; }

# One app and one zone user whose home already exists (createHome = false): the dirs service must NOT require
# solnix-create-homes (the service is not instantiated, so the dependency would keep it offline).
NOHOME='solnix.lxApps.ed.command = [ "ed" ]; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = false; }'
want "no createHome user: dirs does not require solnix-create-homes" '^false$' \
  'builtins.elem "svc:/site/solnix-create-homes:default" c.smf.services.solnix-lx-apps-dirs.requires' "{ $NOHOME; }"
# Prove the guard is real: the service solnix-create-homes is indeed absent in that config.
want "no createHome user: solnix-create-homes is not instantiated" '^false$' \
  '(c.smf.services ? solnix-create-homes)' "{ $NOHOME; }"
# A zone user with createHome = true: the service exists and the dirs service requires it (ordering preserved).
WITHHOME='solnix.lxApps.ed.command = [ "ed" ]; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = true; }'
want "createHome user: dirs requires solnix-create-homes" '^true$' \
  'builtins.elem "svc:/site/solnix-create-homes:default" c.smf.services.solnix-lx-apps-dirs.requires' "{ $WITHHOME; }"
want "createHome user: solnix-create-homes is instantiated" '^true$' \
  '(c.smf.services ? solnix-create-homes)' "{ $WITHHOME; }"

# The pfexec'd helper must be a single self-contained script, not a wrapper that re-execs an interpreter. A second exec
# under pfexec re-enters pfexecd, and a caller who also holds a wildcard profile ("Primary Administrator", uid=0) then
# matches on that second lookup and gets real uid 0, so the helper's "run it as a desktop user, not root" guard fires
# and every lx app launch fails for that user. Guard both files: the module must not re-exec ksh93 after the helper, and
# the helper script itself must not exec a bare interpreter.
if grep -Eq 'exec +/usr/bin/ksh93 +\$\{\./lx-app-helper\.sh\}' "$F/modules/config/lx-apps.nix"; then
  fail "lx-apps.nix: helper re-execs ksh93 (double-pfexec regression)"
else
  ok "lx-apps.nix: no ksh93 re-exec after the helper"
fi
if grep -Eq '^[[:space:]]*exec +(/usr/bin/)?ksh93' "$F/modules/config/lx-app-helper.sh"; then
  fail "lx-app-helper.sh: execs a bare ksh93 (would re-enter pfexecd)"
else
  ok "lx-app-helper.sh: no bare ksh93 re-exec"
fi

# RBAC two-profile fix: the launcher captures the real uid BEFORE pfexec into SOLNIX_LX_REAL_UID, and the helper reads
# that env var instead of `id -ru` (which pfexecd's "Primary Administrator" wildcard clobbers to 0 for the launcher's
# pfexec, so a user holding both profiles would be wrongly rejected as root).
if grep -Eq 'SOLNIX_LX_REAL_UID=\$\(/usr/xpg4/bin/id -ru\)' "$F/modules/config/lx-apps.nix"; then
  ok "lx-apps.nix: launcher captures the real uid before pfexec"
else
  fail "lx-apps.nix: launcher does not export SOLNIX_LX_REAL_UID from id -ru before pfexec"
fi
if grep -Eq 'uid=\$\{SOLNIX_LX_REAL_UID' "$F/modules/config/lx-app-helper.sh"; then
  ok "lx-app-helper.sh: reads the real uid from SOLNIX_LX_REAL_UID"
else
  fail "lx-app-helper.sh: still trusts id -ru for the real uid (two-profile bug)"
fi
if grep -Eq 'uid=\$\(/usr/xpg4/bin/id -ru\)' "$F/modules/config/lx-app-helper.sh"; then
  fail "lx-app-helper.sh: helper reads id -ru for the real uid (pfexec clobbers it to 0)"
else
  ok "lx-app-helper.sh: helper does not read id -ru for the guard"
fi

# Icons: /share/icons is linked into the system profile so a shipped hicolor icon reaches COSMIC's launcher.
if grep -Eq '"/share/icons"' "$F/modules/config/lx-apps.nix"; then
  ok "lx-apps.nix: pathsToLink includes /share/icons"
else
  fail "lx-apps.nix: pathsToLink does not link /share/icons (shipped app icons would not resolve)"
fi

# Filesystem widening: shareHomeFull mounts the WHOLE home, extraDirs mounts /tmp, both read-write.
FS='solnix.lxApps.ed.command = [ "ed" ]; solnix.lxAppsZone = { users = [ "u" ]; shareHomeFull = true; extraDirs = [ "/tmp" ]; }; users.users.u = { uid = 1000; home = "/home/u"; createHome = false; }'
want "shareHomeFull: whole home mounted at /home/u" '"/home/u"' \
  'builtins.attrNames c.solnix.zones.lxapps.bindMounts' "{ $FS; }"
want "shareHomeFull: home mount is read-write" '^false$' \
  'c.solnix.zones.lxapps.bindMounts."/home/u".isReadOnly' "{ $FS; }"
want "extraDirs: /tmp mounted read-write" '^false$' \
  'c.solnix.zones.lxapps.bindMounts."/tmp".isReadOnly' "{ $FS; }"
# shareHome is a no-op while shareHomeFull is on (no per-subdirectory mount for that user).
want "shareHomeFull supersedes shareHome subdirs" '^false$' \
  '(c.solnix.zones.lxapps.bindMounts ? "/home/u/Documents")' \
  "{ solnix.lxApps.ed.command = [ \"ed\" ]; solnix.lxAppsZone = { users = [ \"u\" ]; shareHome = [ \"Documents\" ]; shareHomeFull = true; }; users.users.u = { uid = 1000; home = \"/home/u\"; createHome = false; }; }"

# debUrl install kind: a direct vendor .deb (Discord, Slack, 1Password) must evaluate (command + packages + debUrl),
# pass the assertions, and generate a launcher desktop entry.  The install mechanism is grep-checked below.
DEBURL='solnix.lxApps.disc = { command = [ "discord" "--no-sandbox" ]; packages = [ "discord" ]; debUrl = "https://discord.com/api/download?platform=linux&format=deb"; }; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = false; }'
want "debUrl app evaluates and ships a launcher desktop set" 'solnix-lx-apps-desktop' \
  '(builtins.map (p: p.name or "") c.environment.systemPackages)' "{ $DEBURL; }"

# debUrl install branch + column: the helper must handle the debUrl kind, read the .deb URL from the table's column 9,
# and apt-install the fetched file so dependencies are resolved (plain dpkg -i would not).
if grep -q 'kind == debUrl' "$F/modules/config/lx-app-helper.sh"; then
  ok "lx-app-helper.sh: handles the debUrl install kind"
else
  fail "lx-app-helper.sh: no debUrl install branch (direct .deb apps would be phantoms)"
fi
# shellcheck disable=SC2016  # literal grep pattern: match the helper's column-9 read verbatim, no expansion wanted
if grep -q 'deburl=$(print -r -- "$row" | cut -f9)' "$F/modules/config/lx-app-helper.sh"; then
  ok "lx-app-helper.sh: reads the .deb URL from table column 9"
else
  fail "lx-app-helper.sh: does not read deburl from column 9"
fi

# The shell-bug fix: the aptRepo key-verification and the debUrl install scripts reach the zone shell on STDIN (piped
# into `zl /bin/sh`), never as `zl /bin/sh -c "<multiline nested-quoted script>"`.  zlogin re-joins its arguments and
# the zone shell re-parses them, which destroyed the nested `trap '...'` and awk quoting (the 107 symptoms
# `trap: rm: bad trap` and `next}: command not found`).
if grep -q '| zl /bin/sh' "$F/modules/config/lx-app-helper.sh"; then
  ok "lx-app-helper.sh: pipes the key-verify/.deb scripts to the zone shell on stdin"
else
  fail "lx-app-helper.sh: still passes a multiline script as a zl /bin/sh -c argument (zlogin re-parse bug)"
fi
# No trap-bearing line may ride inside a zl /bin/sh -c "..." argument (the exact re-parse regression).
if grep 'trap ' "$F/modules/config/lx-app-helper.sh" | grep -q 'zl /bin/sh -c'; then
  fail "lx-app-helper.sh: a trap is on a zl /bin/sh -c line (re-parse bug not fixed)"
else
  ok "lx-app-helper.sh: no trap on a zl /bin/sh -c line"
fi

# No `zl /bin/sh -c "..."` argument may hold a single-quoted string.  zlogin joins its arguments and the zone shell
# parses the line again, which eats the quotes and loses a redirect after them: the aptRepo source line was printed
# instead of written, so no aptRepo app ever got its repo (measured on the X1, 2026-12-30).  Such a line goes on stdin.
quoted_c() { grep -c "zl /bin/sh -c \".*'" "$1"; }
if [ "$(quoted_c "$F/modules/config/lx-app-helper.sh")" = 0 ]; then
  ok "lx-app-helper.sh: no single-quoted string inside a zl /bin/sh -c argument"
else
  fail "lx-app-helper.sh: a single-quoted string inside a zl /bin/sh -c argument (zlogin re-parse eats it)"
fi
neg=$(mktemp); printf '%s\n' "	zl /bin/sh -c \"printf '%s\\n' 'deb x' > \$list\" || die" > "$neg"
if [ "$(quoted_c "$neg")" = 1 ]; then ok "NEG: the old source-line form is caught"; else fail "NEG: the old source-line form is not caught"; fi
rm -f "$neg"
if grep -q "print -r -- \"printf '%s\\\\n' '\${sources/deb /deb \[signed-by=\$keyring\] }' > \$list\" | zl /bin/sh" "$F/modules/config/lx-app-helper.sh"; then
  ok "lx-app-helper.sh: the aptRepo source line is written through stdin, outside the keyring check"
else
  fail "lx-app-helper.sh: the aptRepo source line is not written through stdin"
fi

# startupWMClass ties the running window to its entry; an app without it gets no such line. The entry's text is the derivation's
# build script, so read it there.
ENTRY='builtins.concatStringsSep "" (map (p: toString p.args) (builtins.filter (p: (p.name or "") == "solnix-lx-apps-desktop") c.environment.systemPackages))'
want "startupWMClass is written to the entry" 'StartupWMClass=org\.x' "$ENTRY" \
  '{ solnix.lxApps.x = { command = [ "x" ]; desktopEntry.startupWMClass = "org.x"; }; }'
want "no startupWMClass, no StartupWMClass line" '^false$' "builtins.match \".*StartupWMClass.*\" (builtins.replaceStrings [ \"\\n\" ] [ \" \" ] ($ENTRY)) != null" \
  '{ solnix.lxApps.x = { command = [ "x" ]; }; }'

# debUrl and aptRepo are mutually exclusive install sources (one command app, one source): the assertion must fire.
BOTH='solnix.lxApps.x = { command = [ "x" ]; packages = [ "x" ]; debUrl = "https://e/x.deb"; aptRepo = { sourcesLine = "deb https://e/ s/"; keyUrl = "https://e/k"; keyFingerprint = "1EDDE2CDFC025D17F6DA9EC0ADAE6AD28A8F901A"; }; }; solnix.lxAppsZone.users = [ "u" ]; users.users.u = { uid = 1000; createHome = false; }'
want "debUrl excludes aptRepo (assertion present and false)" 'at most one of' \
  '(builtins.head (builtins.filter (a: !a.assertion) c.assertions)).message' "{ $BOTH; }"
exit $bad
