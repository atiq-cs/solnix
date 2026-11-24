#!/bin/bash
# mkpc.sh: .pc files solnix packages don't ship (shortcut: the nss package installs no nss.pc; add one to the nss
# recipe, as nixpkgs' nss does, and drop this).
set -eu
N=${NSS:-/nix/store/qb3z7xbc70bmxdw8cp2mj9xh9dwcb3gf-nss-3.98}; C3=${C3:-/var/tmp/chr3}
mkdir -p "$C3"/pc/lib/pkgconfig
cat > "$C3"/pc/lib/pkgconfig/nss.pc <<PC
prefix=$N
libdir=\${prefix}/lib/amd64
includedir=\${prefix}/include/nss
Name: NSS
Description: Network Security Services
Version: 3.98
Requires: nspr
Libs: -L\${libdir} -lssl3 -lsmime3 -lnss3 -lnssutil3
Cflags: -I\${includedir}
PC
grep -qx "$C3"/pc "$C3"/pc-pkgs || echo "$C3"/pc >> "$C3"/pc-pkgs
