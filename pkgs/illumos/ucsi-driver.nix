# pkgs.solnix.ucsi-driver -- the UCSI (USB Type-C System Interface) ACPI leaf
# driver that enters DisplayPort alt mode so a USB-C external monitor lights up
# (src/ports/ucsi, hardware.usbc.dpAltMode).  Built the tphkey-driver.nix way
# against kernelNdSrcPatched (the tree kernelNd was built from).  Binds by
# _HID "USBC000" (the ACPI device \_SB.UBTC); the firmware + EC own the USB-PD
# negotiation, the driver is a small mailbox client that issues SET_NEW_CAM.
#
# GATE (fail closed): the DP decision-logic + SET_NEW_CAM-encoding unit test
# passes (and its UCSI_DP_SABOTAGE negative control fails); unresolved = 0
# against kernelNd (unix + genunix + misc/acpica, which the module declares as a
# -N dependency so AcpiEvaluateObject/AcpiWalkResources/AcpiOsMapMemory resolve);
# exports exactly _init/_fini/_info; no SIMD/x87; and a negative control (one
# bogus extern must come out as exactly one more unresolved symbol).
#
# OUTPUT: $out/kernel/drv/amd64/ucsi, $out/kernel/drv/ucsi.conf, $out/.ucsi-gate
{ gate, kernelNd, kernelNdSrcPatched, solnixDev, ld, kmodPath ? null, pathGate ? null, system ? "x86_64-solaris"
, src ? builtins.path { path = ../../src/ports; name = "solnix-ucsi-src";
    # ucsi and nothing else under src/ports; no build output
    filter = path: type: let r = builtins.substring (builtins.stringLength (toString ../../src/ports) + 1) (-1) (toString path); in
      r == "ucsi"
      || (type == "regular" && builtins.match "ucsi/[^/]+" r != null
          && builtins.match ".*\\.o" r == null
          && !(builtins.elem r [ "ucsi/ucsi" "ucsi/ucsi_dp_test" "ucsi/ucsi_dp_neg" ])); }
}:

derivation {
  name = "ucsi-driver"; pname = "ucsi-driver";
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
    W=$(mktemp -d "''${TMPDIR:-/tmp}"/ucsi.XXXXXX); cp -r "$src" "$W/s"; chmod -R u+w "$W/s"; cd "$W/s/ucsi"
    mk() { gmake -f Makefile.illumos UTSINC="$gate/usr/include" UTSSRC="$utsSrc" LD="$LDBIN" "$@"; }
    mk test > test.log 2>&1 || { cat test.log >&2; echo "FATAL: ucsi_dp_test" >&2; exit 1; }
    grep -qx 'ucsi_dp_test: all checks passed' test.log && grep -q 'negative control fails' test.log \
      || { cat test.log >&2; echo "FATAL: ucsi_dp_test or its negative control" >&2; exit 1; }
    tail -3 test.log >&2
    mk > build.log 2>&1 || { tail -40 build.log >&2; echo "FATAL: ucsi build" >&2; exit 1; }
    NM=$(command -v nm || echo /usr/bin/nm)
    for d in $kernelNd/platform/i86pc/kernel/amd64/unix $kernelNd/kernel/amd64/genunix $kernelNd/kernel/misc/amd64/acpica; do
      [ -f "$d" ] || { echo "FATAL: reference $d missing" >&2; exit 1; }; $NM -p $d; done | awk '$2 ~ /^[TDBRCW]$/ {print $3}' | sort -u > ks
    unres() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u > u; comm -23 u ks | grep -v '^__dtrace_probe_' | grep -c . || true; }
    nu=$($NM -p ucsi | awk '$2=="U"' | grep -c . || true)
    [ "$nu" -ge 20 ] || { echo "FATAL: only $nu undefined (nm broken?)" >&2; exit 1; }
    [ "$(unres ucsi)" = 0 ] || { comm -23 u ks >&2; echo "FATAL: unresolved symbols" >&2; exit 1; }
    g=$($NM -p ucsi | awk '$2 ~ /^[TDB]$/ {print $3}' | sort | tr '\n' ' ')
    [ "$g" = "_fini _info _init " ] || { echo "FATAL: exports '$g'" >&2; exit 1; }
    n=$(gobjdump -d --no-show-raw-insn ucsi | grep -c -E '%[xyz]mm[0-9]|%mm[0-7]|%st\(' || true)
    [ "$n" = 0 ] || { echo "FATAL: $n SIMD/x87 instructions" >&2; exit 1; }
    printf 'extern int solnix_negctl_no_such_symbol;\nint ucsi_neg(void){return solnix_negctl_no_such_symbol;}\n' > neg.c
    gcc -m64 -O2 -ffreestanding -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -nostdinc -c neg.c -o neg.o
    "$LDBIN" -r -o negmod ucsi neg.o
    [ "$(unres negmod)" = 1 ] || { echo "FATAL: negative control did not count 1 unresolved" >&2; exit 1; }
    mkdir -p "$out/kernel/drv/amd64"
    cp ucsi "$out/kernel/drv/amd64/ucsi"; chmod 0555 "$out/kernel/drv/amd64/ucsi"
    cp ucsi.conf "$out/kernel/drv/ucsi.conf"; chmod 0444 "$out/kernel/drv/ucsi.conf"
    echo "ucsi: $(grep -h 'all checks passed' test.log | tr '\n' ' ')dp-negctl=1; undefined=$nu unresolved=0 exports=$g simd=0 negctl=1 kernel-nd=$kernelNd" > "$out/.ucsi-gate"
    cd /; find "$W" -depth -delete
  '' ];
}
