# pkgs.solnix.bhyve -- the gate's bhyve(8) (usr/sbin/bhyve), loadable: the world drops it (mk-proto-world.nix dropUnloadable)
# because the gate links it against libcrypto.so.1.0.0, which the base does not build. bhyve takes exactly two symbols from
# libcrypto, DES_ecb_encrypt and DES_set_key_unchecked (its MD5* come from libmd), with no version need on libcrypto, and
# OpenSSL 3.5.9 exports both with the 1.0 ABI (measured on zones2-b1, 2026-11-16). So this copies the gate's binary and points
# its NEEDED at libcrypto.so.3 and its RUNPATH at the world + openssl. The build fails unless `ldd -r` resolves everything and
# both DES symbols bind to this openssl's libcrypto; the unpatched copy (the negative control) must still fail to resolve them.
# shortcut: binary NEEDED retarget of the gate's bhyve (DES_ecb_encrypt/DES_set_key_unchecked ABI is unchanged 1.0 -> 3); upgrade when the gate itself links bhyve against OpenSSL 3 (wave10)
# Licence: bhyve is BSD-2-Clause (illumos usr/src/cmd/bhyve/THIRDPARTYLICENSE); the gate ships that file beside it.
{ gate, world, openssl, system ? "x86_64-solaris" }:
derivation {
  name = "illumos-bhyve"; pname = "illumos-bhyve";
  inherit system gate world openssl;
  builder = "/usr/bin/bash";
  # world's builder rule: only what illumos ships in /usr/bin and /usr/sbin on an OI host and a solnix host (no /usr/gnu)
  PATH = "/usr/bin:/usr/sbin";
  args = [ "-c" ''
    set -eu
    B=$gate/usr/sbin/bhyve
    [ -f "$B" ] || { echo "FATAL: no usr/sbin/bhyve in the gate proto" >&2; exit 1; }
    mkdir -p "$out/bin" "$out/share/doc/bhyve" "$TMPDIR/neg"
    cp "$B" "$out/bin/bhyve"; cp "$B" "$TMPDIR/neg/bhyve"; chmod u+w "$out/bin/bhyve" "$TMPDIR/neg/bhyve"
    rp="$world/lib-64:$world/usr/lib/scsi/amd64:$openssl/lib/amd64"
    # the one NEEDED entry naming the 1.0 libcrypto: its .dynamic index (elfdump prints [n])
    i=$(elfdump -d "$out/bin/bhyve" | awk '$2=="NEEDED" && $4=="libcrypto.so.1.0.0" {gsub(/[][]/,"",$1); print $1}')
    [ -n "$i" ] || { echo "FATAL: the gate's bhyve no longer NEEDs libcrypto.so.1.0.0 (drop this retarget)" >&2; exit 1; }
    elfedit -e "dyn:runpath $rp" -e "dyn:value -dynndx -s $i libcrypto.so.3" "$out/bin/bhyve"
    elfedit -e "dyn:runpath $rp" "$TMPDIR/neg/bhyve"
    # it must not version-bind libcrypto (a 1.0 version need would not exist in 3)
    if elfdump -v "$out/bin/bhyve" | grep -q libcrypto; then echo "FATAL: bhyve has a version need on libcrypto" >&2; exit 1; fi
    unset LD_LIBRARY_PATH LD_LIBRARY_PATH_64 || true
    # POS: everything resolves, inside the store
    ldd -r "$out/bin/bhyve" > "$TMPDIR/ldd.pos" 2>&1 || true
    if grep -e 'not found' -e 'symbol not found' "$TMPDIR/ldd.pos" >&2; then echo "FATAL: bhyve has unresolved objects or symbols" >&2; exit 1; fi
    if awk '/=>/ && $NF !~ /^\/nix\/store\// {print; bad=1} END {exit !bad}' "$TMPDIR/ldd.pos" >&2; then echo "FATAL: bhyve resolves outside the store" >&2; exit 1; fi
    grep -q "libcrypto.so.3 =>.*$openssl/lib/amd64/libcrypto.so.3" "$TMPDIR/ldd.pos" || { echo "FATAL: libcrypto.so.3 is not $openssl's" >&2; cat "$TMPDIR/ldd.pos" >&2; exit 1; }
    # both DES symbols bind to that libcrypto (the runtime linker's own bindings report)
    LD_DEBUG=bindings LD_DEBUG_OUTPUT="$TMPDIR/bind" LD_BIND_NOW=1 "$out/bin/bhyve" -h > /dev/null 2>&1 || true
    for s in DES_ecb_encrypt DES_set_key_unchecked; do
      grep -h -F "binding file=$out/bin/bhyve to file=$openssl/lib/amd64/libcrypto.so.3: symbol '$s'" "$TMPDIR"/bind* > /dev/null \
        || { echo "FATAL: $s does not bind to $openssl's libcrypto.so.3" >&2; grep -h "symbol '$s'" "$TMPDIR"/bind* | head -2 >&2; exit 1; }
    done
    # NEG: the unpatched copy, same RUNPATH, still misses both (proves the check above can fail)
    ldd -r "$TMPDIR/neg/bhyve" > "$TMPDIR/ldd.neg" 2>&1 || true
    for s in DES_ecb_encrypt DES_set_key_unchecked; do
      grep -q "symbol not found: $s" "$TMPDIR/ldd.neg" || { echo "FATAL: NEG control: the unpatched bhyve resolves $s" >&2; exit 1; }
    done
    "$out/bin/bhyve" -h > "$TMPDIR/h" 2>&1 || true
    grep -q '^Usage: bhyve' "$TMPDIR/h" || { echo "FATAL: bhyve -h did not run" >&2; head -3 "$TMPDIR/h" >&2; exit 1; }
    [ -f "$gate/usr/src/cmd/bhyve/THIRDPARTYLICENSE" ] && cp "$gate/usr/src/cmd/bhyve/THIRDPARTYLICENSE" "$out/share/doc/bhyve/" || :
    echo "bhyve: NEEDED libcrypto.so.3, ldd -r clean, DES_* bind to $openssl; NEG unpatched misses both" >&2
  '' ];
}
