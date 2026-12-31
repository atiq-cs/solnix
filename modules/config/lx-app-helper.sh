#!/usr/bin/ksh93
# lx-app-helper.sh <name> [file|uri ...]   (modules/config/lx-apps.nix)
# Runs the declared Linux app <name> in the lx apps zone as the calling user. It runs as root through pfexec (the RBAC
# profile "solnix LX Apps"), because zlogin needs every privilege. The calling desktop user is NOT read from `id -ru`
# here: the launcher (solnix-lx-app) captured it before pfexec and passed it as SOLNIX_LX_REAL_UID (see section 1 and
# the launcher comment in lx-apps.nix for why pfexec clobbers the real uid for a caller who also holds "Primary
# Administrator").
#
# The app table, zone name, and flatpak-runner store paths are baked in by lx-apps.nix (it fills the three
# TABLE/ZONE/FPRUN values below), so pfexec runs THIS script directly: `pfexec <this> <name> [args]`, one
# authorized exec, one pfexecd lookup against the "solnix LX Apps" exec_attr entry. The entry sets euid 0 (for
# zlogin). The script must stay the final exec under pfexec: nothing may `exec` a bare interpreter after it, because
# the PRIV_PFEXEC flag persists across exec() and a second execve re-enters pfexecd, where a caller who also holds a
# wildcard profile would match again. The kernel's resolution of this script's own #! interpreter is part of the
# single authorized exec, not a new lookup.
# NB: everything from the caller is untrusted. The app is looked up by name in the generation's table (a store file), the
# user is getuid()'s, the environment handed to the zone is rebuilt here from that user's runtime dir, and the extra
# arguments reach the app only as quoted arguments.
# Zone-side setup it does once per zone boot: /dev/shm as tmpfs (lxinit runs no Linux init, so the zone's fstab is never
# applied, and GTK 4's shm_open fallback for the missing memfd_create needs it), and a zone user with the caller's name and
# uid. Per app, on its first launch: apt-get install of its `packages` (from Debian's repos, a vendor apt repo, or a
# direct vendor .deb download), or an attempted flatpak install of its Flathub id (which the lx kernel blocks today, see
# step 4 and docs/lx-apps.md).
set -o pipefail
export PATH=/usr/bin:/usr/sbin:/sbin
TABLE='@TABLE@' ZONE='@ZONE@' FPRUN='@FPRUN@'
NAME=${1:?usage: solnix-lx-app <name> [args]}
shift 1
die() { print -u2 "solnix-lx-app: $*"; exit 1; }

# 1. Who: the caller's real uid, its name, and its session runtime dir.  The launcher (solnix-lx-app) captured the
# real uid with `id -ru` BEFORE pfexec and exported it as SOLNIX_LX_REAL_UID, because pfexec cannot be trusted to leave
# the real uid intact here: a caller who also holds a wildcard profile ("Primary Administrator", uid=0) makes pfexecd set
# the real uid to 0 for the launcher's pfexec, so this helper's own `id -ru` would report 0.  Read the launcher's value
# and validate it (a non-root numeric uid that resolves to a passwd name); refuse an actual root invocation.
uid=${SOLNIX_LX_REAL_UID:?launch lx apps with solnix-lx-app (it sets SOLNIX_LX_REAL_UID); do not run the helper directly}
[[ $uid == +([0-9]) && $uid != 0 ]] || die "run it as a desktop user, not root"
user=$(getent passwd "$uid" | cut -d: -f1)
[[ $user == [a-z_]*([a-z0-9_-]) ]] || die "no passwd name for uid $uid"
rt=/var/run/user/$uid
# shellcheck disable=SC2012  # one known path; ls -n is the portable owner query on illumos
[[ -d $rt && ! -L $rt && $(ls -nd "$rt" | awk '{print $3}') == "$uid" ]] || die "no runtime dir $rt owned by $user"

# 2. What: the app's row in this generation's table.
row=$(awk -F'\t' -v n="$NAME" '$1 == n' "$TABLE")
[[ -n $row ]] || die "no lx app named '$NAME' (solnix.lxApps)"
kind=$(print -r -- "$row" | cut -f2) what=$(print -r -- "$row" | cut -f3)
pkgs=$(print -r -- "$row" | cut -f4 | tr ',' ' ') envs=$(print -r -- "$row" | cut -f5)
sources=$(print -r -- "$row" | cut -f6) keyurl=$(print -r -- "$row" | cut -f7)
fpr=$(print -r -- "$row" | cut -f8 | tr -d ' ' | tr 'a-f' 'A-F')
deburl=$(print -r -- "$row" | cut -f9)

# 3. The zone: running, /dev/shm mounted, the user present with the same uid.
[[ $(zoneadm -z "$ZONE" list -p 2> /dev/null | cut -d: -f3) == running ]] || die "zone $ZONE is not running (svcs site/solnix-zones)"
zl() { zlogin "$ZONE" "$@"; }
zl /bin/sh -c 'mountpoint -q /dev/shm || mount -t tmpfs -o mode=1777 tmpfs /dev/shm' || die "mounting /dev/shm in $ZONE"
# Keep systemd out of the lx zone's init.  A hand `apt-get install <app>` that pulls systemd-sysv as
# a recommend makes /sbin/init systemd, and after a reboot systemd's /run tmpfs hides the /run/user
# lofs mount so no lx app gets a Wayland socket.  Our own installs already pass --no-install-recommends;
# hold systemd-sysv so a manual install cannot replace init either.  Harmless if apt-mark is absent.
zl /bin/sh -c 'command -v apt-mark > /dev/null && apt-mark hold systemd-sysv > /dev/null 2>&1 || true'
zl /bin/sh -c "getent passwd $user > /dev/null || useradd -u $uid -m -s /bin/bash $user" || die "adding $user in $ZONE"
[[ $(zl /usr/bin/id -u "$user") == "$uid" ]] || die "zone user $user does not have uid $uid"
# The home must exist and belong to the user.  useradd -m only creates it for a NEW user and never
# chowns a pre-existing /home/$user, so a home made earlier (by an install step or a bind mount as
# root) stays root-owned and every lx app fails to write its config (1Password could not create its
# settings folder).  Create it if missing and force the ownership, idempotently, on every launch.
zl /bin/sh -c "mkdir -p /home/$user && chown $uid:$uid /home/$user" || die "fixing /home/$user ownership in $ZONE"

# 4. First launch: install what the app needs (as root in the zone).
if [[ $kind == flatpak ]]; then
	zl /bin/sh -c "command -v flatpak > /dev/null || { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends flatpak ca-certificates; }" ||
		die "installing flatpak in $ZONE"
	# flatpak install fails on the lx kernel today: libglnx's statx check requires STATX_MNT_ID, which lx statx never
	# reports, so the install aborts before it fetches anything (docs/lx-apps.md, frozen until the next kernel wave).
	# A declared flatpak app therefore cannot self-install on first launch; name that cause rather than a bare
	# "from Flathub", so the failure points at the kernel gap instead of looking like a network or Flathub problem.
	zl /bin/sh -c "flatpak info $what > /dev/null 2>&1 || { flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo && flatpak install -y --noninteractive flathub $what; }" ||
		die "could not install $what: 'flatpak install' needs statx STATX_MNT_ID, which the lx kernel lacks (frozen, next wave; docs/lx-apps.md). Install it in a non-lx environment and run it through lx-flatpak-run, or use the app's web version meanwhile."
	zl /bin/sh -c "cat > /usr/local/sbin/lx-flatpak-run && chmod 0755 /usr/local/sbin/lx-flatpak-run" < "$FPRUN" || die "lx-flatpak-run"
elif [[ $kind == aptRepo ]]; then
	# Vendor apt repo (an app in neither Debian nor Flathub). Trust boundary: the signing key is fetched over the
	# network and MUST match the fingerprint pinned in the module, or the install fails closed. We verify, then trust.
	[[ -n $sources && -n $keyurl ]] || die "aptRepo '$NAME': empty sources line or key URL"
	[[ $fpr == +([0-9A-F]) && ${#fpr} == 40 ]] || die "aptRepo '$NAME': fingerprint is not 40 hex chars"
	keyring=/etc/apt/keyrings/solnix-lx-$NAME.gpg
	list=/etc/apt/sources.list.d/solnix-lx-$NAME.sources.list
	# Install curl + gpg (for the fetch and the fingerprint check) once; harmless if already present.
	zl /bin/sh -c 'command -v gpg > /dev/null && command -v curl > /dev/null || { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl gpg ca-certificates; }' ||
		die "installing curl/gpg in $ZONE"
	# Only add the key+repo once: a present keyring means a prior launch already verified and trusted it.
	if ! zl /bin/sh -c "test -s $keyring"; then
		# Fetch to a temp file, verify the pinned fingerprint is a PRIMARY key in the downloaded material (fail closed),
		# then dearmor into the keyring. gpg reads armored or binary; a 'fpr' line after a 'pub' line (not a 'sub') is a
		# primary fingerprint. A key substituted at the URL will not carry the pinned fingerprint, so grep -qx rejects
		# it and set -e aborts before the keyring or the repo is written.
		#
		# NB: feed this script to the zone shell on STDIN, not as `zl /bin/sh -c "..."`.  zlogin joins its arguments into
		# one line that the zone's login shell parses AGAIN (see section 5's comment), which destroys the nested quoting
		# of `trap '...'` and the awk program (the symptom was `trap: rm: bad trap` and `next}: command not found`).  A
		# piped script is read by /bin/sh as a script file, with no second round of word splitting.  $keyurl, $fpr and
		# $keyring are interpolated here, in this trusted helper (keyurl/fpr come from the pinned store table).
		print -r -- "
			set -e
			tmp=\$(mktemp)
			trap 'rm -f \"\$tmp\"' EXIT
			curl -fsSL -o \"\$tmp\" '$keyurl'
			gpg --show-keys --with-colons \"\$tmp\" 2>/dev/null \
				| awk -F: '\$1==\"pub\"{p=1;next} \$1==\"fpr\"&&p{print \$10;p=0}' \
				| grep -qx '$fpr'
			mkdir -p /etc/apt/keyrings
			gpg --dearmor < \"\$tmp\" > '$keyring.new'
			mv '$keyring.new' '$keyring'
			chmod 0644 '$keyring'
		" | zl /bin/sh || die "aptRepo '$NAME': signing key does not match fingerprint $fpr (refusing to add the repo)"
	fi
	# Write the repo with [signed-by] pointing at the verified key, on every launch: the line comes from the pinned
	# table, so rewriting it changes nothing, and it repairs a zone whose keyring exists without its source.  On
	# STDIN, as the script above.  As a `-c` argument, zlogin's second parse ate the quotes and the redirect: the line
	# went to stdout (the stray "debn" a launch printed) and no file was written, so apt never saw a vendor repo.
	print -r -- "printf '%s\n' '${sources/deb /deb [signed-by=$keyring] }' > $list" | zl /bin/sh || die "aptRepo '$NAME': writing $list"
	zl /bin/sh -c "dpkg -s $pkgs > /dev/null 2>&1 || { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs; }" ||
		die "installing $pkgs from the $NAME vendor repo in $ZONE"
elif [[ $kind == debUrl ]]; then
	# Direct vendor .deb (an app Debian and Flathub lack and that ships no apt repo: Discord, Slack, 1Password). Trust
	# boundary: the .deb is fetched over HTTPS from the vendor's own endpoint. Unlike aptRepo there is no fingerprint to
	# pin, because these URLs serve a moving "latest" build; the vendor's TLS is the trust.
	[[ -n $deburl ]] || die "debUrl '$NAME': empty .deb URL"
	# Idempotency anchor: the app's own binary (command[0]).  `packages` lists only EXTRA apt deps the .deb omits (e.g.
	# Slack needs libxkbfile1), never the .deb's own package, so it is never passed to apt as a repo name alongside the
	# local file (apt would then look for it in a repo that does not serve it).  $what is the escaped command; its
	# first word is the binary to probe.
	bin=${what%% *}; bin=${bin#\'}; bin=${bin%\'}
	[[ -n $bin ]] || die "debUrl '$NAME': no command to locate the installed binary"
	# Install curl once for the fetch; harmless if already present.
	zl /bin/sh -c 'command -v curl > /dev/null || { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends curl ca-certificates; }' ||
		die "installing curl in $ZONE"
	# If the binary already resolves, this app is installed. Otherwise fetch the .deb and apt-install it: `apt-get
	# install ./file.deb` runs dpkg and resolves the .deb's declared dependencies (what plain `dpkg -i` cannot do),
	# then install any EXTRA packages the .deb does not declare. Piped on stdin, not `-c "..."`, for the same zlogin
	# re-parse reason as the aptRepo block above.
	if ! zl /bin/sh -c "command -v $bin > /dev/null 2>&1"; then
		print -r -- "
			set -e
			tmp=\$(mktemp --suffix=.deb)
			trap 'rm -f \"\$tmp\"' EXIT
			curl -fsSL -o \"\$tmp\" '$deburl'
			apt-get update
			DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \"\$tmp\"
		" | zl /bin/sh || die "debUrl '$NAME': fetching or installing the .deb from $deburl in $ZONE"
		# Extra runtime libraries the .deb omits (apt is idempotent; nothing to do when $pkgs is empty).
		[[ -z $pkgs ]] || zl /bin/sh -c "DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs" ||
			die "installing extra deps ($pkgs) for $NAME in $ZONE"
	fi
elif [[ -n $pkgs ]]; then
	zl /bin/sh -c "dpkg -s $pkgs > /dev/null 2>&1 || { apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends $pkgs; }" ||
		die "installing $pkgs in $ZONE"
fi

# 5. Run it as the user, with the session's sockets (all under /run/user/<uid>, the zone's view of $rt). zlogin joins its
# arguments into one line that the zone's shell parses again, so every caller-supplied value is checked against a plain
# pattern first and each app argument is shell-quoted.
lang=${LANG:-C.UTF-8}; [[ $lang == +([A-Za-z0-9_.@-]) ]] || lang=C.UTF-8
wd=${WAYLAND_DISPLAY:-wayland-1}; [[ $wd == +([A-Za-z0-9_.-]) ]] || die "bad WAYLAND_DISPLAY"
x=/run/user/$uid
sess="XDG_RUNTIME_DIR=$x HOME=/home/$user USER=$user LANG=$lang $envs"
[[ -S $rt/$wd ]] && sess+=" WAYLAND_DISPLAY=$wd"
[[ -S $rt/bus ]] && sess+=" DBUS_SESSION_BUS_ADDRESS=unix:path=$x/bus"
[[ -S $rt/pulse/native ]] && sess+=" PULSE_SERVER=unix:$x/pulse/native"
[[ -n ${DISPLAY:-} && $DISPLAY == :+([0-9]) ]] && sess+=" DISPLAY=$DISPLAY"
args=""; for a in "$@"; do args+=" $(printf '%q' "$a")"; done
# shellcheck disable=SC2086  # $sess and $what are word lists by design (checked or from the store table); zlogin rejoins them
if [[ $kind == flatpak ]]; then
	# lx-flatpak-run chroots, so it runs as zone root and drops to the user itself
	exec zlogin "$ZONE" /usr/bin/env $sess LXFP_USER=$user /usr/local/sbin/lx-flatpak-run "$what"$args
fi
# shellcheck disable=SC2086  # as above
exec zlogin -l "$user" "$ZONE" /usr/bin/env $sess $what$args
