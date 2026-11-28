# pkgs.solnix.tphkey-driver -- ThinkPad HKEY hotkeys (mic-mute, brightness, display, airplane, F9-F12,
# Fn+PrtSc) as an evdev keyboard, src/ports/tphkey, built the dgputemp.nix / touchpad-driver.nix way
# against kernelNdSrcPatched (the tree kernelNd was built from; its own build runs kernel-layout-check.sh).
# GATE (fail closed): the key-map and attribute unit tests pass (and the attribute test's negative control fails); unresolved = 0 against kernelNd (unix + genunix +
# misc/acpica); exports exactly _init/_fini/_info; no SIMD/x87; and a negative control (one bogus extern
# must come out as exactly one more unresolved symbol).
# OUTPUT: $out/kernel/drv/amd64/tphkey, $out/kernel/drv/tphkey.conf, $out/.tphkey-gate
{ gate, kernelNd, kernelNdSrcPatched, solnixDev, ld, kmodPath ? null, pathGate ? null, system ? "x86_64-solaris"
, src ? builtins.path { path = ../../src/ports; name = "solnix-tphkey-src";
    # tphkey and the evdev headers it shares with the touchpad driver; no build output
    filter = path: type: let r = builtins.substring (builtins.stringLength (toString ../../src/ports) + 1) (-1) (toString path); in
      builtins.elem r [ "tphkey" "touchpad" "touchpad/evdev" ]
      || (type == "regular" && builtins.match "(tphkey|touchpad/evdev)/[^/]+" r != null
          && builtins.match ".*\\.o" r == null && !(builtins.elem r [ "tphkey/tphkey" "tphkey/tphkey_map_test" "tphkey/tphkey_attr_test" "tphkey/tphkey_attr_neg" ])); }
}:

derivation {
  name = "tphkey-driver"; pname = "tphkey-driver";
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
    W=$(mktemp -d "''${TMPDIR:-/tmp}"/tphkey.XXXXXX); cp -r "$src" "$W/s"; chmod -R u+w "$W/s"; cd "$W/s/tphkey"
    mk() { gmake -f Makefile.illumos UTSINC="$gate/usr/include" UTSSRC="$utsSrc" LD="$LDBIN" "$@"; }
    mk test > test.log 2>&1 || { cat test.log >&2; echo "FATAL: tphkey key-map test" >&2; exit 1; }
    grep -qx 'tphkey_attr_test: all checks passed' test.log && grep -q 'negative control fails' test.log \
      || { cat test.log >&2; echo "FATAL: tphkey attribute test or its negative control" >&2; exit 1; }
    tail -3 test.log >&2
    mk > build.log 2>&1 || { tail -30 build.log >&2; echo "FATAL: tphkey build" >&2; exit 1; }
    NM=$(command -v nm || echo /usr/bin/nm)
    for d in $kernelNd/platform/i86pc/kernel/amd64/unix $kernelNd/kernel/amd64/genunix $kernelNd/kernel/misc/amd64/acpica; do
      [ -f "$d" ] || { echo "FATAL: reference $d missing" >&2; exit 1; }; $NM -p $d; done | awk '$2 ~ /^[TDBRCW]$/ {print $3}' | sort -u > ks
    unres() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u > u; comm -23 u ks | grep -v '^__dtrace_probe_' | grep -c . || true; }
    nu=$($NM -p tphkey | awk '$2=="U"' | grep -c . || true)
    [ "$nu" -ge 30 ] || { echo "FATAL: only $nu undefined (nm broken?)" >&2; exit 1; }
    [ "$(unres tphkey)" = 0 ] || { comm -23 u ks >&2; echo "FATAL: unresolved symbols" >&2; exit 1; }
    g=$($NM -p tphkey | awk '$2 ~ /^[TDB]$/ {print $3}' | sort | tr '\n' ' ')
    [ "$g" = "_fini _info _init " ] || { echo "FATAL: exports '$g'" >&2; exit 1; }
    n=$(gobjdump -d --no-show-raw-insn tphkey | grep -c -E '%[xyz]mm[0-9]|%mm[0-7]|%st\(' || true)
    [ "$n" = 0 ] || { echo "FATAL: $n SIMD/x87 instructions" >&2; exit 1; }
    printf 'extern int solnix_negctl_no_such_symbol;\nint tph_neg(void){return solnix_negctl_no_such_symbol;}\n' > neg.c
    gcc -m64 -O2 -ffreestanding -mcmodel=kernel -mno-red-zone -mno-mmx -mno-sse -nostdinc -c neg.c -o neg.o
    "$LDBIN" -r -o negmod tphkey neg.o
    [ "$(unres negmod)" = 1 ] || { echo "FATAL: negative control did not count 1 unresolved" >&2; exit 1; }
    mkdir -p "$out/kernel/drv/amd64"
    cp tphkey "$out/kernel/drv/amd64/tphkey"; chmod 0555 "$out/kernel/drv/amd64/tphkey"
    cp tphkey.conf "$out/kernel/drv/tphkey.conf"; chmod 0444 "$out/kernel/drv/tphkey.conf"
    echo "tphkey: $(grep -h 'all checks passed' test.log | tr '\n' ' ')attr-negctl=1; undefined=$nu unresolved=0 exports=$g simd=0 negctl=1 kernel-nd=$kernelNd" > "$out/.tphkey-gate"
    cd /; find "$W" -depth -delete
  '' ];
}
