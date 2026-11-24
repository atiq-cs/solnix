# shellcheck shell=bash
# env.sh: sourced by gen.sh, nb.sh and ce.sh.  Build tools first on PATH, and pkg-config over solnix store packages.
export PATH=/var/tmp/chr3/lb/bin:/nix/store/l8g132mvplkvcwi9dikywi6zxlzb1708-python3-3.13.18/bin:/nix/store/c4nlksxcfr5ncrl8aw03x85fwa240cw2-ninja-1.13.2/bin:/nix/store/1ad5gf4b3bx8i7hdxbjzzfnbwbpndkbf-pkg-config-0.29.2/bin:$PATH
# Dawn generates its sources with go (third_party/dawn/tools/generate-sources-gn.py).
export PATH=$PATH:/nix/store/xcnp41wada3wg22d6f9fh90mqadwq96f-go-1.26.10/bin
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
