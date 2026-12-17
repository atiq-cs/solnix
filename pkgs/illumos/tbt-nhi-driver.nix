# pkgs.solnix.tbt-nhi-driver -- the Thunderbolt/USB4 NHI probe (phase 1), a
# read-only PCI leaf driver that binds the Intel Maple Ridge NHI (8086,1138),
# maps BAR0 read-only, and logs SW-CM vs FW-CM in one line at attach
# (src/thunderbolt, hardware.thunderbolt.probe).  Built the tphkey-driver.nix
# way against kernelNdSrcPatched (the tree kernelNd was built from).
#
# Unlike ucsi/tphkey this binds a PCI device the PCI nexus already enumerates
# (pci8086,1138) and uses only core DDI primitives (ddi_regs_map_setup,
# ddi_get32, ddi_soft_state_*), all in unix/genunix, so it needs NO -N
# misc/acpica dependency at link and NO kernel-nd source patch: the
# driver_aliases line in the DB is all that binds it.
#
# GATE (fail closed): the CM-mode decode unit test passes (and its
# TBT_CM_SABOTAGE negative control fails); unresolved = 0 against kernelNd
# (unix + genunix); exports exactly _init/_fini/_info; no SIMD/x87; and a
# negative control (one bogus extern must come out as exactly one more
# unresolved symbol).
#
# OUTPUT: $out/kernel/drv/amd64/tbt_nhi, $out/kernel/drv/tbt_nhi.conf,
# $out/.tbt-nhi-gate
{ gate, kernelNd, kernelNdSrcPatched, solnixDev, ld, kmodPath ? null, pathGate ? null, system ? "x86_64-solaris"
, src ? builtins.path { path = ../../src/thunderbolt; name = "solnix-tbt-nhi-src";
    # the thunderbolt driver sources and nothing built; no object/linked output
    filter = path: type: let r = builtins.substring (builtins.stringLength (toString ../../src/thunderbolt) + 1) (-1) (toString path); in
      type == "regular"
      && builtins.match ".*\\.o" r == null
      && !(builtins.elem r [ "tbt_nhi" "tbt_nhi_test" "tbt_nhi_neg" ]); }
}:

derivation {
  name = "tbt-nhi-driver"; pname = "tbt-nhi-driver";
  inherit system gate kernelNd solnixDev ld src;
  utsSrc = "${kernelNdSrcPatched}/usr/src/uts";
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;
  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    LDBIN="$ld/usr/bin/ld"; [ -x "$LDBIN" ] || LDBIN="$ld/bin/ld"; [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    W=$(mktemp -d "''${TMPDIR:-/tmp}"/tbtnhi.XXXXXX); cp -r "$src" "$W/s"; chmod -R u+w "$W/s"; cd "$W/s"
    mk() { gmake -f Makefile.illumos UTSINC="$gate/usr/include" UTSSRC="$utsSrc" LD="$LDBIN" "$@"; }
    mk test > test.log 2>&1 || { cat test.log >&2; echo "FATAL: tbt_nhi CM-mode test" >&2; exit 1; }
    grep -qx 'tbt_nhi_test: all checks passed' test.log && grep -q 'negative control fails' test.log \
      || { cat test.log >&2; echo "FATAL: tbt_nhi test or its negative control" >&2; exit 1; }
    tail -3 test.log >&2
    mk > build.log 2>&1 || { tail -30 build.log >&2; echo "FATAL: tbt_nhi build" >&2; exit 1; }
    NM=$(command -v nm || echo /usr/bin/nm)
    for d in $kernelNd/platform/i86pc/kernel/amd64/unix $kernelNd/kernel/amd64/genunix; do
      [ -f "$d" ] || { echo "FATAL: reference $d missing" >&2; exit 1; }; $NM -p $d; done | awk '$2 ~ /^[TDBRCW]$/ {print $3}' | sort -u > ks
    unres() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u > u; comm -23 u ks | grep -v '^__dtrace_probe_' | grep -c . || true; }
    nu=$($NM -p tbt_nhi | awk '$2=="U"' | grep -c . || true)
    [ "$nu" -ge 10 ] || { echo "FATAL: only $nu undefined (nm broken?)" >&2; exit 1; }
    [ "$(unres tbt_nhi)" = 0 ] || { comm -23 u ks >&2; echo "FATAL: unresolved symbols" >&2; exit 1; }
    g=$($NM -p tbt_nhi | awk '$2 ~ /^[TDB]$/ {print $3}' | sort | tr '\n' ' ')
    [ "$g" = "_fini _info _init " ] || { echo "FATAL: exports '$g'" >&2; exit 1; }
    n=$(gobjdump -d --no-show-raw-insn tbt_nhi | grep -c -E '%[xyz]mm[0-9]|%mm[0-7]|%st\(' || true)
    [ "$n" = 0 ] || { echo "FATAL: $n SIMD/x87 instructions" >&2; exit 1; }
    printf 'extern int solnix_negctl_no_such_symbol;\nint tbt_neg(void){return solnix_negctl_no_such_symbol;}\n' > neg.c
    gcc -m64 -O2 -ffreestanding -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -nostdinc -c neg.c -o neg.o
    "$LDBIN" -r -o negmod tbt_nhi neg.o
    [ "$(unres negmod)" = 1 ] || { echo "FATAL: negative control did not count 1 unresolved" >&2; exit 1; }
    mkdir -p "$out/kernel/drv/amd64"
    cp tbt_nhi "$out/kernel/drv/amd64/tbt_nhi"; chmod 0555 "$out/kernel/drv/amd64/tbt_nhi"
    cp tbt_nhi.conf "$out/kernel/drv/tbt_nhi.conf"; chmod 0444 "$out/kernel/drv/tbt_nhi.conf"
    echo "tbt_nhi: $(grep -h 'all checks passed' test.log | tr '\n' ' ')cm-negctl=1; undefined=$nu unresolved=0 exports=$g simd=0 negctl=1 kernel-nd=$kernelNd" > "$out/.tbt-nhi-gate"
    cd /; find "$W" -depth -delete
  '' ];
}
