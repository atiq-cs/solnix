#!/bin/bash
# setup.sh: apply chr3's whole solaris layer to a fresh mkrepo.sh tree (idempotent), in order.
set -eu
cd /var/tmp/chr2/src || exit 1
python3 /var/tmp/chr3/gnarm.py
bash /var/tmp/chr3/localbase.sh
python3 /var/tmp/chr3/cxxarm.py
bash /var/tmp/chr3/fixinc.sh /var/tmp/chr3/fixinc
bash /var/tmp/chr3/mkpc.sh
# The -lite tarball leaves out third_party/test_fonts/test_fonts (a GCS dep in DEPS; base_unittests needs it).
TF=third_party/test_fonts/test_fonts
if [ ! -e $TF/Ahem.ttf ]; then
  [ -s /var/tmp/chr3/test_fonts.tgz ] || curl -sfL -o /var/tmp/chr3/test_fonts.tgz \
    https://storage.googleapis.com/chromium-fonts/9c07d19d9c5ee1ff94f717e6fb17e0c8c354e6f9
  [ "$(digest -a sha256 /var/tmp/chr3/test_fonts.tgz)" = f0e9628f9e43e3f3476cde06a1849058de460e0e037b7449ce0d42b9a73c37d5 ]
  mkdir -p $TF
  PATH=/nix/store/d6ndx5c75aklxf9skx6nbg8sfz7mnhcv-gzip-1.13/bin:$PATH tar xzf /var/tmp/chr3/test_fonts.tgz -C $TF
fi
# New illumos source files (solaris/new/ mirrors the tree).
(cd /var/tmp/chr3/new && find . -type f) | while read -r f; do
  cmp -s "/var/tmp/chr3/new/$f" "$f" || cp "/var/tmp/chr3/new/$f" "$f"
done
