# pkgs.solnix.dmabuf-xtest -- TEST ONLY, in no system closure but a test
# configuration's: the dmabuf_xtest pseudo-driver (src/drm-port/dmabuf-xtest/
# dmabuf_xtest.c), a registered misc/dmabuf importer AND exporter with no drm
# core, and the sources of two userland tests: prime_xtest (exports nouveau
# BOs and has xtest checksum their pinned pages) and prime_i915 (xtest
# exports its own pages and i915 imports and scans them out: arnold's Intel
# sheet).  They build on the test host against its libdrm's drm.h and the
# vendored nouveau_drm.h, $out/share/dmabuf-xtest/src, as nouveau's
# port/test programs are.  Loaded by hand on a test host:
#   cp $out/kernel/drv/amd64/dmabuf_xtest /kernel/drv/amd64/ &&
#   cp $out/share/dmabuf-xtest/dmabuf_xtest.conf /kernel/drv/ &&
#   add_drv -m '* 0600 root sys' dmabuf_xtest
#
# GATE: unresolved = 0 against kernelNd's unix + genunix + pkgs.solnix.
# dmabuf-module's exports; the exported globals are exactly _init, _fini,
# _info and _depends_on; no SIMD or x87 instruction.
#
# The exporter's struct dma_buf is the pinned OpenBSD tree's (obsdDrm), cut
# into xtest_obsd.h here, so its layout is the one i915 and nouveau read.
#
# OUTPUT: $out/kernel/drv/amd64/dmabuf_xtest, $out/share/dmabuf-xtest/
#   {dmabuf_xtest.conf, src/prime_xtest.c, src/prime_i915.c, src/nouveau_drm.h}
{ gate, kernelNd, solnixDev, ld, dmabuf, obsdDrm
, kmodPath ? null
, pathGate ? null
, system ? "x86_64-solaris"
, portSrc ? builtins.path {
    path = ../../src/drm-port;
    name = "solnix-drm-port-dmabuf-xtest-src";
    filter = path: type:
      let
        base = toString ../../src/drm-port;
        rel = builtins.substring (builtins.stringLength base + 1) 1000 (toString path);
        pre = p: rel == p || builtins.substring 0 (builtins.stringLength p + 1) rel == p + "/";
      in pre "dmabuf-xtest" || rel == "dmabuf" || rel == "dmabuf/dmabuf_il.h"
         || (rel == "obsd-compat" || pre "obsd-compat") && builtins.match ".*\\.o" (baseNameOf path) == null
         || rel == "nouveau" || rel == "nouveau/linux" || rel == "nouveau/linux/include"
         || rel == "nouveau/linux/include/uapi" || pre "nouveau/linux/include/uapi/drm";
  }
}:

derivation {
  name = "dmabuf-xtest"; pname = "dmabuf-xtest";
  inherit system gate kernelNd solnixDev ld portSrc dmabuf obsdDrm;
  allowedReferences = [ ];
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;

  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    G="$gate/usr/include"
    LDBIN="$ld/usr/bin/ld"; [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    NM=$(command -v nm || echo /usr/bin/nm)
    W=$(mktemp -d "''${TMPDIR:-/tmp}"/dmabuf-xtest.XXXXXX)
    D=$portSrc/dmabuf; X=$portSrc/dmabuf-xtest; cd "$W"
    F="-m64 -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -D_KERNEL -ffreestanding -nostdinc -std=gnu11 -O2"
    # struct dma_buf and its ops as drm_linux.c lays them out (include/linux/dma-buf.h of the pinned tree)
    L=$obsdDrm/include/linux
    { echo "struct dma_resv;"; echo "struct dma_buf;"
      awk '/^struct list_head \{/,/^\};/' "$L/types.h"
      awk '/^struct dma_buf \{/,/^\};/' "$L/dma-buf.h"
      awk '/^struct dma_buf_ops \{/,/^\};/' "$L/dma-buf.h"; } > xtest_obsd.h
    [ "$(grep -c '^};' xtest_obsd.h)" -eq 3 ] || { cat xtest_obsd.h >&2; echo "FATAL: the dma-buf cut is not 3 structs" >&2; exit 1; }
    gcc $F -Wall -Werror -I$portSrc/obsd-compat -I$D -I. -I$G -c "$X/dmabuf_xtest.c" -o x.o
    "$LDBIN" -r -o dmabuf_xtest x.o
    for k in "$kernelNd/platform/i86pc/kernel/amd64/unix" "$kernelNd/kernel/amd64/genunix" \
             "$dmabuf/kernel/misc/amd64/dmabuf"; do $NM -p "$k"; done | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u > k.txt
    $NM -p dmabuf_xtest | awk '$2=="U" {print $3}' | sort -u | comm -23 - k.txt > unres.txt
    [ ! -s unres.txt ] || { cat unres.txt >&2; echo "FATAL: unresolved symbols" >&2; exit 1; }
    $NM -p dmabuf_xtest | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u > def.txt
    printf '_depends_on\n_fini\n_info\n_init\n' | sort > want.txt
    comm -23 def.txt want.txt | grep -v '^xtest_' > leak.txt || true
    nsimd=$(gobjdump -d --no-show-raw-insn dmabuf_xtest | grep -c -E '%[xyz]mm|%mm[0-7]|%st' || true)
    [ "$nsimd" -eq 0 ] || { echo "FATAL: SIMD in dmabuf_xtest" >&2; exit 1; }
    mkdir -p "$out/kernel/drv/amd64" "$out/share/dmabuf-xtest/src"
    cp "$X/prime_xtest.c" "$X/prime_i915.c" "$portSrc/nouveau/linux/include/uapi/drm/nouveau_drm.h" \
      "$out/share/dmabuf-xtest/src/"
    cp dmabuf_xtest "$out/kernel/drv/amd64/dmabuf_xtest"; chmod 0555 "$out/kernel/drv/amd64/dmabuf_xtest"
    echo 'name="dmabuf_xtest" parent="pseudo" instance=0;' > "$out/share/dmabuf-xtest/dmabuf_xtest.conf"
    echo "unresolved=0 simd=0 leaked-nonxtest=$(grep -c . leak.txt || true)" > "$out/.dmabuf-xtest-gate"
    cd /; find "$W" -depth -delete 2>/dev/null || true
  '' ];
}
