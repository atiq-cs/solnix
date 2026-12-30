# pkgs.solnix.btconfig -- btconfig(8), the Bluetooth unit tool, for the netbt
# stack (docs/bluetooth-phase1-plan.md P8) from src/ports/bluetooth/btconfig:
# NetBSD's btconfig.c, libbluetooth's bt_dev.c and bluetooth.c, and libutil's
# snprintb.c, all vendored unmodified, over a small compat layer. It talks to
# the kernel only through PF_BLUETOOTH raw HCI sockets (socketmod/sockbt from
# pkgs.solnix.bluetooth-driver), so it builds with no kernel dependency.
#
# TESTS (fail closed): compat_test (the 16-byte sockaddr_bt against the
# kernel's own conversion, kevent over poll through the vendored
# bt_devrecv, the bit macros, snprintb) and its 8 negative controls.
#
# Also built: misc/btfx and polltest, the test unit and the receive-path
# regression test that btconfig/fixture-test.sh runs as root on a host with
# no Bluetooth (they replay btconfig/fixtures/*.hcx through netbt). btfx
# passes the bluetooth-driver symbol gate: unresolved 0 against the gate
# proto and kernelNd (unix + genunix + misc/netbt), exports exactly
# _init/_fini/_info, one bogus extern = one more unresolved. They live in
# libexec/btconfig, not on PATH, and no module loads them.
#
# OUTPUT: $out/bin/btconfig, $out/share/man/man8/btconfig.8,
#         $out/libexec/btconfig/{btfx,polltest,fixture-test.sh}, $out/.btconfig-check
{ gate                       # the gate proto (usr/include + reference kernel)
, kernelNd                   # the shipped non-DEBUG kernel
, bluetoothDriver            # misc/netbt, the module btfx links against (-N misc/netbt)
, solnixDev                  # gcc + gas + gmake on PATH
, ld                         # the gate link-editor slice
, libc                       # the libc slice: RUNPATH for the binaries
, kmodPath ? null            # store bin dirs replacing /usr/bin:/usr/sbin:/usr/gnu/bin (default.nix kmodTools)
, pathGate ? null
, system ? "x86_64-solaris"
, btSrc ? builtins.path {
    path = ../../src/ports/bluetooth;
    name = "solnix-btconfig-src";
    # btconfig/ plus the headers btfx and compat_test compile against: kmod's shim headers, shadow/ and mapfile, and
    # netbt's upstream/ and compat/. Nothing else, so a module source or a STATUS.md edit elsewhere does not move this.
    filter = path: type:
      let
        b = baseNameOf path;
        rel = builtins.substring (builtins.stringLength (toString ../../src/ports/bluetooth) + 1) 4096 (toString path);
        top = builtins.head (builtins.split "/" rel);
        kmodKeep = builtins.elem rel [ "kmod" "kmod/kshim_k.h" "kmod/sock_k.h" "kmod/btabi.h" "kmod/mod.mapfile" ]
          || builtins.match "kmod/shadow(/.*)?" rel != null;
        netbtKeep = rel == "netbt" || builtins.match "netbt/(upstream|compat)(/.*)?" rel != null;
      in (top == "btconfig" || kmodKeep || netbtKeep)
         && !(type == "regular" && (builtins.elem b [ "btconfig" "btfx" "polltest" "compat_test" "netbt" "sockbt"
                                                     "ubt" "btabi_test" "sockbt_test" "libbluetooth.a" "btfx_fx.inc" ]
                                    || builtins.match ".*\\.o" b != null))
         && builtins.match "\\.unison.*" b == null;
  }
}:

derivation {
  name = "btconfig"; pname = "btconfig";
  inherit system gate kernelNd bluetoothDriver solnixDev ld libc btSrc;
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  pathGate = if pathGate == null then "" else pathGate;

  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:$ld/usr/bin:$ld/bin:$PATH"
    [ -z "$pathGate" ] || PATH_GATE_ALLOW="" /usr/bin/bash "$pathGate"
    UTSINC="$gate/usr/include"
    for h in port.h sys/socket_proto.h endian.h; do
      [ -f "$UTSINC/$h" ] || { echo "FATAL: gate proto has no $h" >&2; exit 1; }
    done
    NB="$bluetoothDriver/kernel/misc/amd64/netbt"
    [ -f "$NB" ] || { echo "FATAL: no misc/netbt in $bluetoothDriver" >&2; exit 1; }
    LDBIN="$ld/usr/bin/ld"
    [ -x "$LDBIN" ] || LDBIN="$ld/bin/ld"
    [ -x "$LDBIN" ] || LDBIN=/usr/bin/ld
    WORK=$(mktemp -d "''${TMPDIR:-/tmp}"/btconfig.XXXXXX)
    cp -r "$btSrc/." "$WORK/"; chmod -R u+w "$WORK"; cd "$WORK/btconfig"
    export TMPDIR="$WORK"
    M="gmake -f Makefile.illumos UTSINC=$UTSINC LD=$LDBIN"

    $M check > check.log 2>&1 || { tail -30 check.log >&2; echo "FATAL: btconfig compat_test or its negative controls failed" >&2; exit 1; }
    grep -q '^compat_test: PASS' check.log || { echo "FATAL: no compat_test PASS line" >&2; exit 1; }
    awk '/^negative controls:/ { split($3, a, "/"); if (a[1] == a[2] && a[1] > 0) ok = 1 } END { exit !ok }' check.log \
      || { tail -12 check.log >&2; echo "FATAL: no full negative-control line" >&2; exit 1; }
    # the shipped binaries, linked against the store libc
    for f in btconfig polltest compat_test; do [ ! -f $f ] || mv $f $f.check; done
    $M CC="gcc -Wl,-R,$libc/lib/amd64" btconfig polltest btfx > build.log 2>&1 \
      || { tail -40 build.log >&2; echo "FATAL: btconfig build failed" >&2; exit 1; }

    NM=$(command -v nm || echo /usr/bin/nm)
    defs() { for k in "$@"; do [ -f "$k" ] || { echo "FATAL: reference $k missing" >&2; exit 1; }; $NM -p "$k"; done \
      | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u; }
    undef() { $NM -p "$1" | awk '$2=="U" {print $3}' | sort -u; }
    for k in "$gate" "$kernelNd"; do
      defs $k/platform/i86pc/kernel/amd64/unix $k/kernel/amd64/genunix "$NB" > ref.$(basename $k)
    done
    undef btfx > btfx.undef; nu=$(grep -c . btfx.undef || true)
    [ "$nu" -ge 20 ] || { echo "FATAL: btfx: only $nu undefined syms (nm produced too few)" >&2; exit 1; }
    printf 'extern int bt_gate_negctl_nosuch(void);\nint bt_gate_negctl(void) { return bt_gate_negctl_nosuch(); }\n' > negctl.c
    gcc -m64 -ffreestanding -nostdinc -c -o negctl.o negctl.c; "$LDBIN" -r -o btfx.negctl btfx negctl.o
    rnd=ref.$(basename "$kernelNd"); rpr=ref.$(basename "$gate")
    nreal=$(comm -23 btfx.undef $rnd | grep -c . || true)
    nneg=$(undef btfx.negctl | comm -23 - $rnd | grep -c . || true)
    np=$(comm -23 btfx.undef $rpr | grep -c . || true)
    [ "$nneg" -eq $((nreal + 1)) ] || { echo "FATAL: btfx negative control gave $nneg, want $((nreal + 1))" >&2; exit 1; }
    [ "$np" -eq 0 ] && [ "$nreal" -eq 0 ] || { echo "FATAL: btfx unresolved: proto $np, kernel-nd $nreal" >&2;
      comm -23 btfx.undef $rnd | sed 's/^/  /' >&2; exit 1; }
    ex=$($NM -p btfx | awk '$2 ~ /^[TDBRC]$/ {print $3}' | sort -u | tr '\n' ' ')
    [ "$ex" = "_fini _info _init " ] || { echo "FATAL: btfx exports [$ex]" >&2; exit 1; }

    mkdir -p "$out/bin" "$out/share/man/man8" "$out/libexec/btconfig"
    cp btconfig "$out/bin/btconfig"; chmod 0555 "$out/bin/btconfig"
    cp upstream/btconfig/btconfig.8 "$out/share/man/man8/btconfig.8"; chmod 0444 "$out/share/man/man8/btconfig.8"
    cp btfx polltest fixture-test.sh "$out/libexec/btconfig/"
    chmod 0444 "$out/libexec/btconfig/btfx"; chmod 0555 "$out/libexec/btconfig/polltest" "$out/libexec/btconfig/fixture-test.sh"
    # Names, not store paths, as bluetooth-driver.nix: a path here would make the output reference the kernels.
    { grep -E '^(compat_test|negative controls):' check.log
      echo "btfx: undefined=$nu unresolved-proto=$np unresolved-kernel-nd=$nreal negctl=$nneg exports=[$ex]"
      echo "reference-kernels=''${gate#/nix/store/*-} ''${kernelNd#/nix/store/*-} ''${bluetoothDriver#/nix/store/*-}"; } \
      > "$out/.btconfig-check"
    cd /; find "$WORK" -depth -delete
    echo "=== btconfig: built, compat tests and the btfx gate green ===" >&2
  '' ];
}
