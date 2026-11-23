#!/bin/sh
# lx-flatpak-run <app-id> [args] (inside an lx zone, as root; modules/config/lx-apps.nix): run an installed Flatpak app
# WITHOUT bubblewrap, as LXFP_USER. The lx brand
# has no mount/user namespaces or seccomp (bwrap: clone(CLONE_NEWNS) = EPERM), so the zone is the sandbox and this only
# rebuilds the file layout bwrap would: runtime files at /usr, the app at /app, plus the brand's /native and /nix/store
# (the kernel execs /native/usr/lib/amd64/lx_brand.so.1, a store link), then chroot to LXFP_USER's uid. /app/lib goes on LD_LIBRARY_PATH:
# flatpak adds it through the runtime's ld.so.conf include, which needs flatpak's own ld.so.cache. Mounts live under /run/lxfp/<app>.
set -eu
app=$1; shift
u=${LXFP_USER:?LXFP_USER: the user to run as}
uid=$(id -u "$u"); gid=$(id -g "$u")
A=$(flatpak info --show-location "$app")/files
rt=$(flatpak info --show-runtime "$app")
R=$(flatpak info --show-location "runtime/$rt")/files
cmd=$(sed -n 's/^command=//p' "$A/../metadata")
N=/run/lxfp/$app
bind() { mkdir -p "$N$2"; mountpoint -q "$N$2" || mount --bind "$1" "$N$2"; [ "${3:-}" = ro ] && mount -o remount,bind,ro "$N$2" || true; }
mkdir -p "$N"
mountpoint -q "$N" || mount -t tmpfs -o mode=0755 tmpfs "$N"
bind "$R" /usr ro
bind "$A" /app ro
for d in bin sbin lib lib64; do [ -e "$N/$d" ] || ln -s "usr/$d" "$N/$d"; done
mkdir -p "$N/etc"
# the runtime's etc, then the zone's host-identity files (as flatpak's --ro-bind of /etc/{passwd,group,resolv.conf,...})
cp -a "$R/etc/." "$N/etc/" 2>/dev/null || true
for f in passwd group hosts resolv.conf localtime machine-id; do
	[ -e "/etc/$f" ] && { rm -f "$N/etc/$f"; cp -L "/etc/$f" "$N/etc/$f"; } || true
done
for d in /native/usr /native/lib /native/etc /nix/store /dev /dev/shm /proc /sys /tmp /run/user "/home/$u"; do
	[ -e "$d" ] && bind "$d" "$d" || true
done
mkdir -p "$N/var/tmp" "$N/run/user"
exec chroot --userspec="$uid:$gid" "$N" /usr/bin/env -i HOME="/home/$u" USER="$u" XDG_RUNTIME_DIR="$XDG_RUNTIME_DIR" \
	${WAYLAND_DISPLAY:+WAYLAND_DISPLAY=$WAYLAND_DISPLAY} ${PULSE_SERVER:+PULSE_SERVER=$PULSE_SERVER} \
	${DISPLAY:+DISPLAY=$DISPLAY} ${DBUS_SESSION_BUS_ADDRESS:+DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS} \
	PATH=/app/bin:/usr/bin LD_LIBRARY_PATH=/app/lib XDG_DATA_DIRS=/app/share:/usr/share FLATPAK_ID="$app" LANG="${LANG:-C.UTF-8}" \
	GSK_RENDERER="${GSK_RENDERER:-cairo}" "$cmd" "$@"
