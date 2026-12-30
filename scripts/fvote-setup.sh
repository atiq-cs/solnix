#!/usr/bin/bash
# fvote-setup.sh <builder-id>: set up an (f) kernel-leak voter (docs/repro-exception-categories.md,
# Independence).  Run it ON the voter as root, detached, with fvote.sh in the same directory.  The
# host is a stock OpenIndiana x86 image (the lx6 OI AMI), and its kernel stays the image's (no pkg
# update): that different kernel is the point of the voter.
#
# It sets the nodename, turns off the image's IMDS metadata agent, installs Nix 2.24.15 from
# cache.solnix.io's bootstrap tarball, makes the nixbld build users as on the x86 builders, writes
# their nix.conf (unsandboxed, require-sigs, cache.solnix.io and its key only), roots the builders'
# own Nix store path, and installs fvote.sh as /usr/local/bin/fvote with <builder-id> in
# /var/lib/fvote/builder-id.  No signing, submit or bearer keys: a voter never uploads.
#
# It is re-runnable.  A re-run with a different builder id is refused, since the id names the host.
# Log /root/setup-nix.log, rc /root/setup-nix.rc.
[ $# -eq 1 ] || { echo "usage: fvote-setup.sh <builder-id>" >&2; exit 2; }
ID=$1
KIT=$(cd "$(dirname "$0")" && pwd)
[ -s "$KIT/fvote.sh" ] || { echo "fvote-setup.sh: $KIT/fvote.sh missing" >&2; exit 2; }
exec > /root/setup-nix.log 2>&1; set -x; date -u; cd /root
trap 'echo $? > /root/setup-nix.rc' EXIT
set -eu
uname -a; uname -v; head -1 /etc/release

# The image's metadata agent loops on tokenless IMDS (the instances require IMDSv2).
svcadm disable -s svc:/system/illumos/metadata:default || true

# identity-node takes the name from the DHCP lease's Hostname (option 12) and reads /etc/nodename
# only when the lease has none, so EC2's ip-<addr> name would come back at every boot.  dhcpagent
# drops an ignored option from dhcpinfo.
echo fvote-oi-x86 > /etc/nodename; hostname fvote-oi-x86
DA=/etc/default/dhcpagent
sed 's/^PARAM_IGNORE_LIST=$/PARAM_IGNORE_LIST=12/' $DA > $DA.new
cat $DA.new > $DA; rm $DA.new
grep -q '^PARAM_IGNORE_LIST=12$' $DA

# The bootstrap Nix, checked against its pinned sha256.
zfs list rpool/nix >/dev/null 2>&1 || zfs create -o mountpoint=/nix rpool/nix
mkdir -p /root/nixboot; cd /root/nixboot
T=https://cache.solnix.io/bootstrap/nix-illumos-2.24.15.tar.zst
TSHA=ced9cf5e5fed64e3deaa8847f5c70fc1e8cd3541d84bbe64c785d0c00a24ec7f
[ -s n.tar.zst ] || curl -fsS --retry 5 -o n.tar.zst "$T"
[ "$(digest -a sha256 n.tar.zst)" = "$TSHA" ] || { echo NIX_TARBALL_SHA_MISMATCH; exit 1; }
zstd -dc n.tar.zst | tar xf -
mkdir -p /nix-tools224/runtime-lib; cp -f runtime-lib/* /nix-tools224/runtime-lib/
LD_LIBRARY_PATH=/nix-tools224/runtime-lib:/nix-tools224/lib bash ./bootstrap-register.sh || true
# The tarball's libexec/nix/build-remote is a dangling symlink, so cp reports an error for it.
cp -R nix-tools224/. /nix-tools224/ || ls -la /nix-tools224/bin/nix
cp -f runtime-lib/* /nix-tools224/runtime-lib/
cp -f ca-bundle.crt /nix-tools224/ca-bundle.crt

# Build users as on the x86 builders (group nixbld gid 30000, nixbld<n> uid 30000+n), 8 for 8 CPUs.
getent group nixbld >/dev/null || groupadd -g 30000 nixbld
for n in 1 2 3 4 5 6 7 8; do
  getent passwd nixbld$n >/dev/null ||
    useradd -u $((30000 + n)) -g nixbld -G nixbld -d /var/empty -s /bin/false \
      -c "Nix build user $n" nixbld$n
done
# Nix reads the group's member list ("group has no members" otherwise), and illumos useradd -G with
# the primary group leaves it empty, so write the list explicitly.
m=$(for n in 1 2 3 4 5 6 7 8; do printf nixbld%s, $n; done); m=${m%,}
if grep -q "^nixbld::30000:$" /etc/group; then
  sed "s/^nixbld::30000:$/nixbld::30000:$m/" /etc/group > /etc/group.new
  cat /etc/group.new > /etc/group; rm /etc/group.new
fi
grep -q "^nixbld::30000:$m$" /etc/group
mkdir -p /var/empty

mkdir -p /nix/store /nix/var/nix /etc/nix /nix-tools224/etc/nix
cat > /etc/nix/nix.conf <<'NC'
# fvote-oi-x86: the (f) voter.  Settings as the x86 builders' nix.conf, except ssl-cert-file and
# substituters (cache.solnix.io only: cache.nixos.org serves no x86_64-solaris paths).
allowed-users = *
auto-optimise-store = false
build-users-group = nixbld
builders =
cores = 0
download-buffer-size = 524288000
experimental-features = nix-command flakes
keep-derivations = true
keep-outputs = true
max-free = 1073741824
max-jobs = auto
min-free = 134217728
require-sigs = true
sandbox = false
ssl-cert-file = /nix-tools224/ca-bundle.crt
substituters = https://cache.solnix.io
trusted-public-keys = cache.solnix.io-1:8UNrVAOSOrI9PGHc8/pD2Yqp265ZeYb3OId+gv4+wm8=
trusted-users = root
warn-dirty = false
NC
cp /etc/nix/nix.conf /nix-tools224/etc/nix/nix.conf
export PATH=/nix-tools224/bin:/usr/bin:/usr/sbin NIX_CONF_DIR=/nix-tools224/etc/nix
export LD_LIBRARY_PATH=/nix-tools224/runtime-lib:/nix-tools224/lib
nix-store --init
nix --version
curl -s -o /dev/null -w 'cache %{http_code}\n' https://cache.solnix.io/nix-cache-info

# The builders' own Nix (the x86 builders run this store path), rooted, so votes use the same Nix
# binary. It links the solnix libc.  With LD_LIBRARY_PATH (the bootstrap's runtime-lib) it loads OI
# libraries too and crashes in OPENSSL_cpuid_setup, so the profile puts it first and unsets
# LD_LIBRARY_PATH.
N=/nix/store/bi4q4526irbakyi26a7nj2g6zi5hkdrq-nix-2.24.15
nix-store --add-root /nix/var/nix/gcroots/fvote-nix -r $N
mkdir -p /etc/profile.d /nix/var/nix/gcroots/fvote
{
  echo '# fvote: the builders Nix (store path, solnix libc); no LD_LIBRARY_PATH'
  echo "export PATH=$N/bin:\$PATH"
  echo 'unset LD_LIBRARY_PATH NIX_CONF_DIR'
} > /etc/profile.d/nix-illumos.sh
unset LD_LIBRARY_PATH NIX_CONF_DIR
$N/bin/nix --version

# The vote script and the host's builder id.
mkdir -p /usr/local/bin /var/lib/fvote
if [ -s /var/lib/fvote/builder-id ] && [ "$(cat /var/lib/fvote/builder-id)" != "$ID" ]; then
  echo "BUILDER_ID_MISMATCH: this host is $(cat /var/lib/fvote/builder-id)"; exit 1
fi
echo "$ID" > /var/lib/fvote/builder-id
cp "$KIT/fvote.sh" /usr/local/bin/fvote; chmod 755 /usr/local/bin/fvote
date -u; echo SETUP_DONE

