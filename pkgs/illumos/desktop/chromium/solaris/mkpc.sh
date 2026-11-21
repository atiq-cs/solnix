#!/bin/bash
# mkpc.sh: .pc files solnix packages don't ship (shortcut: the nss package installs no nss.pc; add one to the nss
# recipe, as nixpkgs' nss does, and drop this).
set -eu
N=/nix/store/p91rgi133cgxbd26nn6bbxcp9wn6643b-nss-3.98
mkdir -p /var/tmp/chr3/pc/lib/pkgconfig
cat > /var/tmp/chr3/pc/lib/pkgconfig/nss.pc <<PC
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
grep -qx /var/tmp/chr3/pc /var/tmp/chr3/pc-pkgs || echo /var/tmp/chr3/pc >> /var/tmp/chr3/pc-pkgs
