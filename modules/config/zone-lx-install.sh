#!/usr/bin/ksh93
# zone-lx-install.sh -- the lx brand's install hook (zone-brand-lx/config.xml.in: `<install>`), run by `zoneadm install`
# as root in the global zone:  zone-lx-install.sh <zonename> <zonepath>
# Lays <zonepath>/root for an lx zone declared with solnix.zones.<name>.brand = "lx" (zones.nix): the Linux root file
# system (an uncompressed tar in the store, LX_ROOTFS), then the zone's resolv.conf and hostname. lx_boot and lxinit do
# the rest at boot (/native, the Linux /dev and /proc, the zone's address from allowed-address). The GZ's /nix/store
# comes from the zonecfg lofs ro mount, as for solnix-brand zones; only its mountpoint is made here.
# Its settings come from the zone's solnix-install attr (an env file in the store, read through zonecfg).
# exit 254 (ZONE_SUBPROC_NOTCOMPLETE) makes zoneadm clean the zonepath and leave the zone "configured".
set -o pipefail
export PATH=/usr/bin:/usr/sbin:/sbin
Z=$1 R=$2/root
die() { print -u2 "zone-lx-install $Z: $*"; exit 254; }
E=$(zonecfg -z "$Z" info attr name=solnix-install | sed -n 's/^[[:space:]]*value: //p')
[[ -n $E ]] || die "no solnix-install attr"
# shellcheck disable=SC1090  # the env file is the zone's own store path, named by its attr
. "$E" || die "reading $E"	# LX_ROOTFS LX_RESOLV [LX_NVIDIA]
[[ -f $LX_ROOTFS ]] || die "no rootfs tarball $LX_ROOTFS"
[[ -d $2 ]] || die "no zonepath $2"
mkdir -m 0755 "$R" || die "mkdir $R"
# The tarball is Linux's own tree, so every name in it is relative to the zone root; tar runs in $R and is given
# nothing but the tarball. illumos tar keeps owners and modes as root (xp).
(cd "$R" && tar xpf "$LX_ROOTFS") || die "unpacking $LX_ROOTFS"
chmod 0755 "$R" || die "chmod $R"
# The zone's own files, written only through real directories: the rootfs could hold a link at etc or at these names.
[[ -d $R/etc && ! -h $R/etc ]] || die "the rootfs has no etc directory"
for f in resolv.conf hostname; do
	[[ -h $R/etc/$f ]] && { rm -f "$R/etc/$f" || die "rm etc/$f"; }
done
cp "$LX_RESOLV" "$R/etc/resolv.conf" || die "etc/resolv.conf"
print -r -- "$Z" > "$R/etc/hostname" || die "etc/hostname"
mkdir -p "$R/nix/store" || die "mkdir nix/store"
# nvidia.enable: NVIDIA's userspace (a tree under LX_NVIDIA's usr/), linked file by file into the zone's own /usr, so
# the zone runs the store's copy through its read-only /nix/store and nothing of NVIDIA's is copied.  Every directory
# on the way must be a real one (Debian's /lib is a link to usr/lib, but these paths are all under usr/), and a name
# the rootfs already has is replaced: NVIDIA's libEGL.so.1 is glvnd's, the one the ICD was built against.
if [[ -n ${LX_NVIDIA:-} ]]; then
	[[ -d $LX_NVIDIA/usr ]] || die "no NVIDIA userspace tree $LX_NVIDIA"
	(cd "$LX_NVIDIA" && find usr -type d) | while read -r d; do
		[[ -h $R/$d ]] && die "$d in the rootfs is a link"
		mkdir -p "$R/$d" || die "mkdir $d"
	done || exit 254
	(cd "$LX_NVIDIA" && find usr ! -type d) | while read -r f; do
		rm -f "$R/$f" && ln -s "$LX_NVIDIA/$f" "$R/$f" || die "linking $f"
	done || exit 254
fi
exit 0
