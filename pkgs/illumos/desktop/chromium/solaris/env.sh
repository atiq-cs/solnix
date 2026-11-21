# shellcheck shell=bash
# env.sh: sourced by gen.sh, nb.sh and ce.sh.  Build tools first on PATH, and pkg-config over solnix store packages.
export PATH=/var/tmp/chr3/lb/bin:/nix/store/lamwk20ndz2wp83m0x56crcbnivlsrrn-python3-3.13.18/bin:/nix/store/w77iqlm174x3z7f93m0b67m3b2l49s0g-ninja-1.13.2/bin:/nix/store/5pvnljz8rhxhhlbgvwq9klkvk5gylhfb-pkg-config-0.29.2/bin:$PATH
# Dawn generates its sources with go (third_party/dawn/tools/generate-sources-gn.py).
export PATH=$PATH:/nix/store/a9h5ppab3z6iw6mf43x4ib4fh0dn93fy-go-1.26.10/bin
# shortcut: its modules come from the host module cache (filled offline from vendor tarballs); S6 vendors them.
export GOCACHE=/var/tmp/chr7/gocache GOPATH=/var/tmp/chr7/gopath GOPROXY=off
export RUSTC_BOOTSTRAP=1
PKG_CONFIG_PATH=""
while read -r p; do
  for d in "$p/lib/amd64/pkgconfig" "$p/lib/pkgconfig" "$p/share/pkgconfig"; do
    if [ -d "$d" ]; then PKG_CONFIG_PATH=$PKG_CONFIG_PATH${PKG_CONFIG_PATH:+:}$d; fi
  done
done < /var/tmp/chr3/pc-pkgs
export PKG_CONFIG_PATH
