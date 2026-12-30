# solnix-loudness -- the LADSPA plugin behind services.pipewire.loudness: a stereo loudness leveller and true-peak
# limiter written from ITU-R BS.1770-5 and EBU Tech 3341 (src/solnix-loudness/solnix_loudness.c has the design).
# lib/ladspa/solnix_loudness.so, label solnix_loudness; filter-chain loads it by that path.  A new file, so no served
# drv moves.  Built like solnix-sandbox: the solnix-dev gcc, store tools only.
#
# The build runs the unit tests (src/solnix-loudness/test-loudness.c) and fails on any miss, then builds each of the
# test's three negative controls and fails unless each one fails the test it targets: no limiter (c-ceiling), no gate
# (g-gate), and a 5 ms look-ahead (e-click).
{ solnixDev, libc, world, coreutils, findutils, gnugrep, ladspa-header }:
let
  tp = builtins.concatStringsSep ":" (map (t: "${t}/bin") [ coreutils findutils gnugrep world ]);
in
derivation {
  name = "solnix-loudness-0.1"; pname = "solnix-loudness"; version = "0.1";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  PATH = tp;
  src = ../../../src/solnix-loudness;
  inherit solnixDev;
  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:${tp}"
    /usr/bin/bash ${../path-gate.sh}; . ${../illumos-bin.sh}
    mkdir -p "$out/lib/ladspa"
    T=$PWD/t; mkdir -p "$T"
    R="-Wl,-R,${libc}/lib/amd64"
    F="-O2 -Wall -Wextra -Werror -m64 -std=c11 -D__EXTENSIONS__ -I${ladspa-header}/include"
    gcc $F -fPIC -shared -Wl,-z,defs $R -o "$out/lib/ladspa/solnix_loudness.so" "$src/solnix_loudness.c" -lm

    # The unit tests, then the negative controls: each must fail its own test.
    gcc $F $R -o "$T/test" "$src/test-loudness.c" -lm
    "$T/test" | tee "$T/test.out"
    grep -qx ok "$T/test.out" || { echo "FATAL: solnix-loudness unit tests failed" >&2; exit 1; }
    for neg in NO_LIMITER:c-ceiling NO_GATE:g-gate LOOKAHEAD_5MS:e-click; do
      gcc $F $R -DSOLNIX_LOUDNESS_TEST_''${neg%%:*} -o "$T/neg" "$src/test-loudness.c" -lm
      "$T/neg" > "$T/neg.out" || true
      grep -q "^FAIL ''${neg#*:} " "$T/neg.out" || {
        echo "FATAL: negative control $neg did not fail its test:" >&2; cat "$T/neg.out" >&2; exit 1; }
      echo "negative control $neg: $(grep "^FAIL ''${neg#*:} " "$T/neg.out")"
    done

    bad=$(ldd "$out/lib/ladspa/solnix_loudness.so" | grep '=>' | grep -v '=>[[:space:]]*/nix/store/' || true)
    [ -z "$bad" ] || { echo "FATAL: solnix_loudness.so resolves outside the store: $bad" >&2; exit 1; }
    : > zc; /usr/bin/bash ${../zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
  '' ];
}
