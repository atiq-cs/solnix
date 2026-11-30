# pkgs.solnix.bluetooth-driver -- the kernel half of Bluetooth phase 1
# (docs/bluetooth-phase1-plan.md P6, P7, P9) from src/ports/bluetooth/kmod, as a
# pure derivation on the touchpad-driver.nix pattern:
#   misc/netbt      NetBSD's netbt HCI core (vendored hci_*.c, unmodified) over
#                   a kernel KPI shim, plus the raw HCI socket layer
#   socketmod/sockbt  PF_BLUETOOTH SOCK_RAW BTPROTO_HCI (sock2path 33 4 1 sockbt)
#   drv/ubt         the USBA transport, bound to one HCI interface by alias
#
# TESTS (fail closed): btabi_test (the cv/sockaddr/Intel-gate/event-reassembly
# code the modules share, fed every fixture transcript) and its 8 negative
# controls must pass before anything is linked.
#
# GATE (fail closed), per module, the touchpad-driver gate:
#   * unresolved = 0 against the gate proto AND kernelNd (unix + genunix, plus
#     misc/usba for ubt, fs/sockfs for sockbt, and netbt itself for both);
#   * exported globals are exactly the mapfile's;
#   * negative control: one bogus extern linked into a copy must come out as
#     exactly one more unresolved symbol.
#
# OUTPUT: $out/kernel/{misc,socketmod,drv}/amd64/{netbt,sockbt,ubt},
#         $out/bin/sockbt_test (tier T3, plan 5), $out/.bluetooth-gate
{ gate                       # the gate proto (usr/include + reference kernel)
, kernelNd                   # the shipped non-DEBUG kernel
, solnixDev                  # gcc + gas + gmake on PATH
, ld                         # the gate link-editor slice
, libc                       # the libc slice: RUNPATH for sockbt_test
, kmodPath ? null            # store bin dirs replacing /usr/bin:/usr/sbin:/usr/gnu/bin (default.nix kmodTools)
, pathGate ? null
, system ? "x86_64-solaris"
, btSrc ? builtins.path {
    path = ../../src/ports/bluetooth;
    name = "solnix-bluetooth-kmod-src";
    # build outputs a dev-box build may leave, and the sync's debris
    filter = path: type:
      let b = baseNameOf path;
      in !(type == "regular" && (builtins.elem b [ "btintelfw" "hcitest" "netbt" "sockbt" "ubt" "btabi_test" "sockbt_test" ]
                                 || builtins.match ".*\\.o" b != null))
         && builtins.match "\\.unison.*" b == null
         && !(type == "directory" && b == "btconfig");   # btconfig(8) and its test unit: ./btconfig.nix
  }
}:

derivation {
  name = "bluetooth-driver"; pname = "bluetooth-driver";
  inherit system gate kernelNd solnixDev ld libc btSrc;
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;

  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    UTSINC="$gate/usr/include"
    for h in sys/usb/usba.h sys/socket_proto.h sys/taskq_impl.h; do
      [ -f "$UTSINC/$h" ] || { echo "FATAL: gate proto has no $h" >&2; exit 1; }
    done
    for t in gcc gmake; do command -v $t >/dev/null || { echo "FATAL: no $t" >&2; exit 1; }; done
    LDBIN="$ld/usr/bin/ld"
    [ -x "$LDBIN" ] || LDBIN="$ld/bin/ld"
    [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    WORK=$(mktemp -d "''${TMPDIR:-/tmp}"/bluetooth-driver.XXXXXX)
    cp -r "$btSrc/." "$WORK/"; chmod -R u+w "$WORK"; cd "$WORK/kmod"

    gmake -f Makefile.illumos test > test.log 2>&1 \
      || { tail -30 test.log >&2; echo "FATAL: bluetooth btabi_test or its negative controls failed" >&2; exit 1; }
    grep -q '^btabi selftest PASS' test.log || { echo "FATAL: no btabi PASS line" >&2; exit 1; }
    awk '/^negative controls:/ { split($3, a, "/"); if (a[1] == a[2] && a[1] > 0) ok = 1 } END { exit !ok }' test.log \
      || { tail -12 test.log >&2; echo "FATAL: no full negative-control line" >&2; exit 1; }
    gmake -f Makefile.illumos UTSINC="$UTSINC" LD="$LDBIN" all > build.log 2>&1 \
      || { echo "FATAL: bluetooth kernel build failed" >&2; tail -40 build.log >&2; exit 1; }
    gmake -f Makefile.illumos sockbt_test CC="gcc -Wl,-R,$libc/lib/amd64" > link.log 2>&1 \
      || { cat link.log >&2; exit 1; }

    NM=$(command -v nm || echo /usr/bin/nm); [ -x "$NM" ] || NM=nm
    defs() { for k in "$@"; do [ -f "$k" ] || { echo "FATAL: reference $k missing" >&2; exit 1; }; $NM -p "$k"; done \
      | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u; }
    undef() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u; }
    refs() {   # refs <kernel tree> <module>
      r="$1/platform/i86pc/kernel/amd64/unix $1/kernel/amd64/genunix"
      case $2 in sockbt) r="$r $1/kernel/fs/amd64/sockfs $PWD/netbt";; ubt) r="$r $1/kernel/misc/amd64/usba $PWD/netbt";; esac
      echo "$r"
    }
    gate_one() {   # gate_one <module> <exports regex> <min undefined>
      m=$1; want=$2; min=$3
      defs $(refs "$gate" $m) > $m.ref-proto; defs $(refs "$kernelNd" $m) > $m.ref-nd
      undef $m > $m.undef; nu=$(grep -c . $m.undef || true)
      [ "$nu" -ge "$min" ] || { echo "FATAL: $m: only $nu undefined syms (nm produced too few)" >&2; exit 1; }
      printf 'extern int bt_gate_negctl_nosuch(void);\nint bt_gate_negctl(void) { return bt_gate_negctl_nosuch(); }\n' > negctl.c
      gcc -m64 -ffreestanding -nostdinc -c -o negctl.o negctl.c; "$LDBIN" -r -o $m.negctl $m negctl.o
      nreal=$(comm -23 $m.undef $m.ref-nd | grep -c . || true)
      nneg=$(undef $m.negctl | comm -23 - $m.ref-nd | grep -c . || true)
      [ "$nneg" -eq $((nreal + 1)) ] || { echo "FATAL: $m negative control gave $nneg, want $((nreal + 1))" >&2; exit 1; }
      np=$(comm -23 $m.undef $m.ref-proto | grep -c . || true)
      [ "$np" -eq 0 ] && [ "$nreal" -eq 0 ] || { echo "FATAL: $m unresolved: proto $np, kernel-nd $nreal" >&2;
        comm -23 $m.undef $m.ref-nd | sed 's/^/  /' >&2; exit 1; }
      ex=$($NM -p $m | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u | tr '\n' ' ')
      printf '%s\n' $ex | grep -vxE "$want" | grep . >&2 && { echo "FATAL: $m exports more than $want" >&2; exit 1; }
      [ "$(printf '%s\n' $ex | grep -cxE "$want")" -eq "$(echo "$want" | tr '|' '\n' | grep -c .)" ] \
        || { echo "FATAL: $m exports [$ex], want $want" >&2; exit 1; }
      echo "$m: undefined=$nu unresolved-proto=$np unresolved-kernel-nd=$nreal negctl=$nneg exports=[$ex]" | tee -a gate.txt >&2
    }
    # netbt's exports are exactly netbt.mapfile's global list
    nbx=$(awk '/global:/ {g = 1; next} /local:/ {g = 0} g && /;/ {gsub(/[ \t;]/, ""); print}' netbt.mapfile | paste -sd'|' -)
    gate_one netbt "$nbx" 30
    gate_one sockbt '_init|_fini|_info' 20
    gate_one ubt '_init|_fini|_info' 40

    mkdir -p "$out/kernel/misc/amd64" "$out/kernel/socketmod/amd64" "$out/kernel/drv/amd64" "$out/bin"
    cp netbt "$out/kernel/misc/amd64/netbt"; cp sockbt "$out/kernel/socketmod/amd64/sockbt"; cp ubt "$out/kernel/drv/amd64/ubt"
    chmod 0555 "$out/kernel/misc/amd64/netbt" "$out/kernel/socketmod/amd64/sockbt" "$out/kernel/drv/amd64/ubt"
    cp sockbt_test "$out/bin/sockbt_test"; chmod 0555 "$out/bin/sockbt_test"
    # Names, not store paths, as touchpad-driver.nix: a path here would make the output reference both kernels.
    { cat gate.txt; grep -E '^(btabi selftest|negative controls:)' test.log
      echo "reference-kernels=''${gate#/nix/store/*-} ''${kernelNd#/nix/store/*-}"; } > "$out/.bluetooth-gate"
    cd /; find "$WORK" -depth -delete
    echo "=== bluetooth-driver: netbt + sockbt + ubt built, tests and gate green ===" >&2
  '' ];
}
