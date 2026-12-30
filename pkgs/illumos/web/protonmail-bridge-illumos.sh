#!/usr/bin/bash
# protonmail-bridge-illumos.sh <source dir>: the illumos arms proton-bridge 3.27.2 lacks (./protonmail-bridge.nix). Run once,
# on a fresh tree: every edit is anchored and fails the build when its anchor is missing.
set -eu
cd "$1"
die() { echo "FATAL: $*" >&2; exit 1; }
# 1. Linux-only files whose code is plain POSIX: build them on illumos too.
for f in internal/certs/cert_store_linux.go internal/versioner/remove_linux.go internal/updater/versioncompare/compare_linux.go \
         pkg/keychain/helper_linux.go pkg/keychain/helper_dbus_linux.go; do
  [ -f "$f" ] || die "missing $f"
  n=${f%_linux.go}_illumos.go; [ ! -e "$n" ] || die "$n exists"
  cp "$f" "$n"
  # Files with an explicit linux constraint (beyond the _linux suffix) get it switched too.
  sed -i 's#^//go:build linux$#//go:build illumos#' "$n"
done
# 2. FIDO2 security keys: libfido2 has no illumos port in solnix.  The CLI and gRPC callers get an error instead.
grep -qx '//go:build darwin || linux' internal/fido/fido.go || die "fido build tag anchor"
grep -qx '//go:build linux || darwin' internal/frontend/grpc/fido.go || die "grpc fido build tag anchor"
cat > internal/fido/fido_illumos.go <<'GO'
//go:build illumos

package fido

import (
	"context"
	"errors"

	"github.com/ProtonMail/go-proton-api"
)

// ErrAssertionCancelled matches the darwin/linux arm's.
var ErrAssertionCancelled = errors.New("FIDO assertion cancelled")

// errNoFido2 is what every security-key call returns: solnix has no libfido2.
var errNoFido2 = errors.New("security keys are not supported on illumos: use TOTP two-factor authentication")

func IsPinSupported() (bool, error) { return false, errNoFido2 }

func AuthWithHardwareKeyGUI(_ context.Context, _ *proton.Client, _ proton.Auth, _ chan struct{}, _ chan struct{}, _ string) error {
	return errNoFido2
}

func AuthWithHardwareKeyCLI(_ CLIProvider, _ *proton.Client, _ proton.Auth) error { return errNoFido2 }

// The PIN errors the gRPC frontend matches; never returned here.
var (
	ErrPinAuthBlocked = errors.New("security key PIN code is blocked")
	ErrPinInvalid     = errors.New("security key PIN code is incorrect")
)
GO
# The gRPC frontend's FIDO handler names libfido2's PIN errors: its illumos copy names the stub's instead.
g=internal/frontend/grpc/fido_illumos.go
sed -e 's#^//go:build linux || darwin$#//go:build illumos#' -e '/"github.com\/keys-pub\/go-libfido2"/d' \
    -e 's#libfido2\.ErrPin#fido.ErrPin#' internal/frontend/grpc/fido.go > $g
grep -q libfido2 $g && die "libfido2 left in $g"
# 3. godbus v4's unix transport excludes solaris (GOOS=illumos implies the solaris tag); its SCM_CREDS auth is Linux/BSD only,
#    so illumos takes the openbsd arm: EXTERNAL auth with a plain NUL byte (the bus reads the peer's ucred itself).
d=vendor/github.com/godbus/dbus
head -1 $d/transport_unix.go | grep -qx '//+build !windows,!solaris' || die "godbus transport tag anchor"
sed -i '1s#.*#//+build !windows,!solaris illumos#' $d/transport_unix.go
[ -f $d/transport_unixcred_openbsd.go ] || die "godbus openbsd cred arm"
cp $d/transport_unixcred_openbsd.go $d/transport_unixcred_illumos.go
# 4. docker-credential-helpers' secret-service helper is libsecret over cgo, nothing Linux-specific; solnix builds libsecret.
f=vendor/github.com/docker/docker-credential-helpers/secretservice/secretservice.go
grep -qx '//go:build linux && cgo' $f || die "secretservice tag anchor"
sed -i 's#^//go:build linux && cgo$#//go:build (linux || illumos) \&\& cgo#' $f
