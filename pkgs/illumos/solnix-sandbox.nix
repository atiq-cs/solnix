# solnix-sandbox -- run a helper with a reduced (by default empty) privilege set, holding only the descriptors it is
# handed: solnix's stand-in for the bubblewrap that xdg-desktop-portal runs its icon and sound validators under on
# Linux (src/solnix-sandbox/sandbox-exec.c has the design).  bin/solnix-sandbox-exec is the launcher, and
# lib/solnix-sandbox-drop.so the object it preloads into the child to drop after ld.so.1 has mapped the program.
# The build runs selftest.sh, including its negative control (a launcher whose drop object doesn't drop must refuse
# to run the child), and fails on any miss.  Built like solnix-cputemp: the solnix-dev gcc, store tools only.
# bin/solnix-app-launch starts an app in a process contract that records its app id (src/solnix-sandbox/app-id.h),
# and bin/solnix-app-id prints a process's app id; modules/config/solnix-apps.nix grants the launcher its privilege.
{ solnixDev, libc, world, coreutils, findutils }:
let
  tp = builtins.concatStringsSep ":" (map (t: "${t}/bin") [ coreutils findutils world ]);
in
derivation {
  name = "solnix-sandbox-0.1"; pname = "solnix-sandbox"; version = "0.1";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  PATH = tp;
  src = ../../src/solnix-sandbox;
  inherit solnixDev;
  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:${tp}"
    /usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}
    mkdir -p "$out/bin" "$out/lib" "$out/libexec/solnix-sandbox"
    # CMSG_* need XPG4.2 on illumos; the world's libcontract, by RUNPATH, not the booted system's /lib/64.
    F="-O2 -Wall -Wextra -Werror -m64 -D_XOPEN_SOURCE=600 -D__EXTENSIONS__ -I$src -Wl,-R,${libc}/lib/amd64"
    W="-L${world}/lib/64 -Wl,-R,${world}/lib/64"
    T=$PWD/t; mkdir -p "$T"
    gcc $F -fPIC -shared -o "$out/lib/solnix-sandbox-drop.so" "$src/sandbox-drop.c" -lsocket
    gcc $F -DDROPLIB="\"$out/lib/solnix-sandbox-drop.so\"" -o "$out/bin/solnix-sandbox-exec" "$src/sandbox-exec.c" \
      $W -lcontract -lsocket
    gcc $F -o "$out/bin/solnix-app-launch" "$src/app-launch.c" "$src/app-id.c" $W -lcontract
    gcc $F -o "$out/bin/solnix-app-id" "$src/app-id-main.c" "$src/app-id.c" $W -lcontract
    # The self-test's probe goes to $out; its negative control never does.  Link the probe in place: ld records the
    # output path as the FILE symbol, so a probe linked under $T and copied would name the build dir.
    gcc $F -o "$out/libexec/solnix-sandbox/sandbox-probe" "$src/sandbox-probe.c"
    gcc $F -fPIC -shared -o "$T/sandbox-drop-noop.so" "$src/sandbox-drop-noop.c"
    gcc $F -DDROPLIB="\"$T/sandbox-drop-noop.so\"" -o "$T/sandbox-exec-noop" "$src/sandbox-exec.c" $W -lcontract -lsocket
    TMPDIR=$T /usr/bin/bash "$src/selftest.sh" "$out/bin" "$T/sandbox-exec-noop" "$out/libexec/solnix-sandbox/sandbox-probe"
    cp "$src/selftest.sh" "$out/libexec/solnix-sandbox/selftest.sh"
    # The privilege checks need an ordinary user and the RBAC grant, so they run on a host (the module's test);
    # here, the builder is a host process and an invalid id is refused.
    [ "$("$out/bin/solnix-app-id")" = "(host)" ] || { echo "FATAL: solnix-app-id in the build" >&2; exit 1; }
    if "$out/bin/solnix-app-launch" 1bad /usr/bin/true 2>/dev/null; then
      echo "FATAL: solnix-app-launch took an invalid id" >&2; exit 1
    fi
    for f in "$out"/bin/* "$out/lib/solnix-sandbox-drop.so"; do
      bad=$(ldd "$f" | grep '=>' | grep -v '=>[[:space:]]*/nix/store/' || true)
      [ -z "$bad" ] || { echo "FATAL: $f resolves outside the store: $bad" >&2; exit 1; }
    done
    : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
  '' ];
}
