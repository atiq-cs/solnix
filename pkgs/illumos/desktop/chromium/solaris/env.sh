# shellcheck shell=bash
# env.sh: sourced by gen.sh, nb.sh and ce.sh.  Build tools first on PATH, and pkg-config over solnix store packages.
export PATH=/var/tmp/chr3/lb/bin:/nix/store/lamwk20ndz2wp83m0x56crcbnivlsrrn-python3-3.13.18/bin:/nix/store/w77iqlm174x3z7f93m0b67m3b2l49s0g-ninja-1.13.2/bin:/nix/store/5pvnljz8rhxhhlbgvwq9klkvk5gylhfb-pkg-config-0.29.2/bin:$PATH
export RUSTC_BOOTSTRAP=1
PKG_CONFIG_PATH=""
while read -r p; do
  for d in "$p/lib/amd64/pkgconfig" "$p/lib/pkgconfig" "$p/share/pkgconfig"; do
    if [ -d "$d" ]; then PKG_CONFIG_PATH=$PKG_CONFIG_PATH${PKG_CONFIG_PATH:+:}$d; fi
  done
done < /var/tmp/chr3/pc-pkgs
export PKG_CONFIG_PATH
