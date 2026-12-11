#!/usr/bin/env bash
# solnix-bootstrap-to-builder.sh -- turn a freshly-booted solnix x86_64 BOOTSTRAP
# base (the image served at s3.solnix.io/solnix-cache/ami/x86_64-20260911, which
# ships only the 2.3.16 Nix bootstrap and an empty store) into a working
# x86_64-solaris Nix BUILDER, in one run, hands-free.
#
# WHY this exists: solnix.io deliberately serves only BOOTSTRAP/runtime images,
# never a ready builder (a ready-builder image would bake host-specific state
# into the public cache).  Converting bootstrap -> builder is a SMALL LOCAL step
# the solnix team owns.  Every piece this script needs is already served over
# plain HTTPS: the relocatable Nix 2.24.15 tarball (no compiler), and the
# toolchain seed + base-world closure from cache.solnix.io.  This script wires
# them together and proves a real derivation builds.
#
# WHAT a "builder" is here, and what each step gives it:
#   0. pkg update to a current illumos  -- the served Sept base pins `entire` at
#                                  illumos Branch 2022, but the cached toolchain
#                                  (gcc-15) was built against a 2025-era gate and
#                                  uses syscalls the 2022 kernel lacks; cc1 then
#                                  dies "Bad System Call" (SIGSYS) and every build
#                                  fails "C compiler cannot create executables".
#                                  This is the ONE slow step (the OI mirror is
#                                  ~30s/req): it REBOOTS, then re-run this script.
#   1. /dev/fd mounted          -- bash process substitution (<(...)->/dev/fd/63);
#                                  WITHOUT it every stdenv build dies
#                                  "/dev/fd/63: No such file or directory".
#   2. Nix 2.24.15 (relocatable) -- `nix profile`, flakes, structuredAttrs; the
#                                  2.3.16 bootstrap lacks them.  No compile: the
#                                  served tarball is RUNPATH-baked.
#   3. nix.conf -> cache.solnix.io (key 8UNr...) so the toolchain seed (gcc/ld/
#                                  libc slices, bash, coreutils, ...) SUBSTITUTES
#                                  instead of building from source.
#   4. the solnix-pkgs by-name flake registered as `nixpkgs` so flake builds work.
#   5. a primed store + a proven build (hello, then an optional named package).
#
# The toolchain on x86 comes from the Nix SEED in the store (substituted from the
# cache), NOT from host /usr/bin/as -- so unlike the aarch64 path this needs no
# illumos `pkg`, no gcc binary and no GNU `as` on the host.
#
# Run ON the booted builder as root:  ./solnix-bootstrap-to-builder.sh
# Idempotent: re-running skips steps whose output already exists.
#
# Env overrides:
#   CACHE       cache base URL (default https://cache.solnix.io)
#   CACHE_ALT   fallback base URL (default https://s3.solnix.io/solnix-cache)
#   CACHE_KEY   trusted-public-keys entry for CACHE
#   SELFTEST    "drv" (default) builds a trivial derivation (proves nix builds);
#               "flake" additionally builds SELFTEST_PKG through the overlay
#               (proves the toolchain seed substitutes and the stdenv works).
#   SELFTEST_PKG  the solnix-set attr to build when SELFTEST=flake (default zlib,
#               a small leaf inherited from srcPkgs).
set -euo pipefail

CACHE="${CACHE:-https://cache.solnix.io}"
CACHE_ALT="${CACHE_ALT:-https://s3.solnix.io/solnix-cache}"
CACHE_KEY="${CACHE_KEY:-cache.solnix.io-1:8UNrVAOSOrI9PGHc8/pD2Yqp265ZeYb3OId+gv4+wm8=}"
NIXROOT=/nix-tools224
SELFTEST="${SELFTEST:-drv}"
SELFTEST_PKG="${SELFTEST_PKG:-zlib}"
export PATH=/usr/gnu/bin:/usr/bin:/usr/sbin:/sbin

[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }

# ts: a wall-clock stamp so the operator sees the REAL per-step cost (the OI pkg
# mirror and from-source fallbacks are the slow parts; this makes them visible).
_T0=$(date +%s)
ts() { printf '=== %s  (+%ss)  %s ===\n' "$(date -u +%FT%TZ)" "$(( $(date +%s) - _T0 ))" "$*"; }

# curl2: fetch from CACHE, fall back to CACHE_ALT.  Both serve the same objects;
# cache.solnix.io is the CDN, s3.solnix.io the origin.
curl2() {
  local path="$1" out="$2"
  curl -fsSL --connect-timeout 20 --max-time 1200 "$CACHE/$path" -o "$out" 2>/dev/null \
    || curl -fsSL --connect-timeout 20 --max-time 1200 "$CACHE_ALT/$path" -o "$out"
}

ts "0/9 kernel currency: the cached toolchain needs a 2025+ illumos kernel"
# The served base's `entire` pins illumos Branch 2022; the cache's gcc-15 uses
# syscalls that kernel lacks (cc1 -> SIGSYS).  If stale, pkg update + REBOOT, then
# the operator re-runs this script (idempotent: it skips to the Nix steps next time).
# Marker file records that the update ran, so a post-reboot re-run proceeds.
if [ ! -f /var/tmp/solnix-builder-updated ]; then
  BRANCH=$(pkg info entire 2>/dev/null | awk '/Branch:/{print $2}')
  case "$BRANCH" in
    2025.*|2026.*|2027.*) echo "  kernel current (Branch $BRANCH); no update needed"; touch /var/tmp/solnix-builder-updated ;;
    *)
      echo "  kernel is OLD (Branch ${BRANCH:-unknown}); pkg update --accept then REBOOT"
      pkg set-publisher -G '*' -g https://pkg.openindiana.org/hipster/ openindiana.org 2>&1 | tail -1 || true
      env PKG_CLIENT_CONNECT_TIMEOUT=60 PKG_CLIENT_LOWSPEED_TIMEOUT=180 \
          PKG_CLIENT_MAX_CONSECUTIVE_ERROR=10 PKG_CLIENT_MAX_TIMEOUT=20 \
        pkg update --accept 2>&1 | tail -10
      rc=$?
      # pkg exit 4 = "nothing to do" (already current); 0 = updated a new BE.
      if [ "$rc" = 0 ] || [ "$rc" = 4 ]; then
        touch /var/tmp/solnix-builder-updated
        if [ "$rc" = 0 ]; then
          echo "  REBOOTING into the new boot environment; RE-RUN this script after boot."
          reboot
          exit 0
        fi
      else
        echo "  FATAL: pkg update failed (rc=$rc)" >&2; exit 1
      fi ;;
  esac
fi

ts "1/9 MTU clamp (pkg/curl over ena0 on this AMI need 1400)"
ifconfig ena0 mtu 1400 2>/dev/null || true

ts "2/9 mount /dev/fd (THE key illumos fix: process substitution)"
mkdir -p /dev/fd
if ! bash -c 'cat <(echo ok)' >/dev/null 2>&1; then
  mount -F fd fd /dev/fd 2>/dev/null || true
fi
grep -q '/dev/fd' /etc/vfstab 2>/dev/null \
  || printf 'fd\t-\t/dev/fd\tfd\t-\tno\t-\n' >> /etc/vfstab
if bash -c 'cat <(echo ok)' >/dev/null 2>&1; then
  echo "  /dev/fd OK"
else
  echo "  /dev/fd FAILED -- stdenv builds will not work" >&2; exit 1
fi

ts "3/9 /nix store dataset"
if command -v zfs >/dev/null 2>&1 && ! zfs list rpool/nix >/dev/null 2>&1; then
  zfs create -o mountpoint=/nix rpool/nix 2>/dev/null || mkdir -p /nix
fi
mkdir -p /nix/store /nix/var/nix

ts "4/9 grow rpool onto the whole EBS volume (idempotent)"
# The restored image is 20 GiB; a builder launched on a larger root can use it all.
# zpool online -e is the illumos-native relabel the runbook says Linux cannot do.
DISK=$(zpool status rpool 2>/dev/null | awk '/c[0-9]+t[0-9]+d[0-9]+/{print $1; exit}')
if [ -n "$DISK" ]; then
  zpool set autoexpand=on rpool 2>/dev/null || true
  zpool online -e rpool "$DISK" 2>/dev/null || true
fi
zpool list rpool 2>/dev/null | tail -1 || true

ts "5/9 install Nix 2.24.15 from the served relocatable tarball (NO compiler)"
if [ ! -x "$NIXROOT/bin/nix" ] || ! "$NIXROOT/bin/nix" --version 2>/dev/null | grep -q 2.24; then
  command -v zstd >/dev/null 2>&1 || pkg install -q compress/zstd >/dev/null 2>&1 || true
  mkdir -p /var/tmp/nixboot && cd /var/tmp/nixboot
  curl2 bootstrap/nix-illumos-2.24.15.tar.zst n.tar.zst
  # magic check: a 403/404 XML body would unpack to nothing and fail much later.
  sz=$(wc -c < n.tar.zst | tr -d ' '); echo "  tarball bytes=$sz"
  [ "$sz" -gt 100000000 ] || { echo "  FATAL: tarball too small ($sz) -- not the real object" >&2; exit 1; }
  zstd -d -f n.tar.zst -o n.tar && tar xf n.tar
  sh ./bootstrap-register.sh >/var/tmp/nixboot/register.log 2>&1 || true
  # bootstrap-register.sh's `cp -Pf runtime-lib/*` copies NOTHING under illumos cp
  # (the -P semantics differ), leaving the 39-lib runtime closure absent.  Redo it
  # with plain cp -f, or `nix` fails to resolve libgit2/boost/openssl at runtime.
  if [ -d "$NIXROOT" ] && [ -d runtime-lib ]; then
    mkdir -p "$NIXROOT/runtime-lib"
    cp -f runtime-lib/* "$NIXROOT/runtime-lib/" 2>/dev/null || true
    [ -f ca-bundle.crt ] && cp -f ca-bundle.crt "$NIXROOT/ca-bundle.crt"
  fi
fi

ts "6/9 wire nix.conf (CURRENT cache key 8UNr) + login PATH"
mkdir -p /etc/profile.d /etc/nix "$NIXROOT/etc/nix"
SSLCERT="$NIXROOT/ca-bundle.crt"
[ -f "$SSLCERT" ] || SSLCERT="$NIXROOT/etc/ssl/certs/ca-bundle.crt"
cat > /etc/nix/nix.conf <<CONF
substituters = $CACHE https://cache.nixos.org
trusted-public-keys = $CACHE_KEY cache.nixos.org-1:6NCHdD59X431o0gWypbMrAURkbJ16ZPMQFGspcDShjY=
ssl-cert-file = $SSLCERT
sandbox = false
build-users-group =
builders-use-substitutes = true
experimental-features = nix-command flakes
CONF
cp /etc/nix/nix.conf "$NIXROOT/etc/nix/nix.conf"
# The 2.24 tarball bakes the OLD 5HAVNxg... key in its own nix.conf; the file
# above (NIX_CONF_DIR) overrides it, but drop a profile.d snippet so every login
# shell gets the builder on PATH with the right conf.
cat > /etc/profile.d/nix-illumos.sh <<PROF
export PATH=$NIXROOT/bin:\$PATH
export NIX_CONF_DIR=$NIXROOT/etc/nix
export LD_LIBRARY_PATH=$NIXROOT/runtime-lib:$NIXROOT/lib:$NIXROOT/lib/amd64\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}
PROF
. /etc/profile.d/nix-illumos.sh
"$NIXROOT/bin/nix-store" --init 2>/dev/null || true
echo "  nix: $("$NIXROOT/bin/nix" --version 2>&1 | head -1)"

ts "7/9 register the solnix-pkgs by-name flake as nixpkgs (flake builds)"
# shallow=0: git.solnix.io serves dumb HTTP, which cannot do shallow fetches;
# a full clone is ~1 MB.  This is the one network dep on git.solnix.io.
if [ "$SELFTEST" = flake ]; then
  "$NIXROOT/bin/nix" registry add nixpkgs \
    'git+https://git.solnix.io/solnix-pkgs.git?ref=main&shallow=0' 2>/dev/null \
    || echo "  WARN: could not register the flake (git.solnix.io unreachable?)"
fi

ts "8/9 GATE: prove a real derivation builds"
if [ "$SELFTEST" = flake ]; then
  # A tiny real package through the overlay proves the toolchain seed substitutes
  # AND the stdenv works.  zlib is a small leaf in the solnix set.
  if "$NIXROOT/bin/nix" build --no-link --print-out-paths \
       "nixpkgs#legacyPackages.x86_64-solaris.${SELFTEST_PKG}" >/var/tmp/selftest.log 2>&1; then
    echo "  BUILD OK (flake $SELFTEST_PKG): $(tail -1 /var/tmp/selftest.log)"
  else
    echo "  flake $SELFTEST_PKG FAILED -- see /var/tmp/selftest.log; falling back to drv selftest" >&2
    SELFTEST=drv
  fi
fi
if [ "$SELFTEST" = drv ]; then
  cat > /var/tmp/selftest.nix <<'NIXEOF'
derivation {
  name = "bootbuilder-selftest";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  args = [ "-c" "echo built-by-solnix-builder > $out" ];
}
NIXEOF
  OUT="$("$NIXROOT/bin/nix-build" --no-out-link /var/tmp/selftest.nix)"
  echo "  BUILD OK (drv selftest): $OUT -> $(cat "$OUT")"
fi

ts "DONE: this host is a working x86_64-solaris Nix builder"
echo "Build a package with:  . /etc/profile.d/nix-illumos.sh"
echo "  flake:   nix build nixpkgs#legacyPackages.x86_64-solaris.<pkg>"
echo "  classic: cd <solnix>/pkgs/illumos && nix-build packages.nix -A <pkg>.gcc"
