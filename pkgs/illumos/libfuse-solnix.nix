# libfuse-solnix -- the FUSE 3 low-level API (pkg-config fuse3, 3.10.0) over a loopback NFSv3 server, since illumos has
# no FUSE kernel module (src/libfuse-solnix/README.md).  lib/amd64/libfuse3.so.3 is the library, include/fuse3/ its
# header, and bin/solnix-fuse-mount the helper it runs under pfexec to mount the server;
# modules/config/solnix-document-portal.nix grants that helper sys_mount and net_privaddr.  The helper's path is
# compiled into the library, so the grant and the library always name the same file.  The XDR comes from rpcgen of
# the libc slice's own nfs_prot.x and rpc_sztypes.x.
# The build compiles the test file system (grantfs) against the installed header and .pc, and checks that the helper
# refuses, without any privilege, the arguments it must refuse; the mount itself is tested on a host
# (scripts/test-libfuse-solnix.sh).  Built like solnix-sandbox: the solnix-dev gcc, store tools only.
{ solnixDev, libc, world, coreutils, findutils, gnugrep }:
let
  tp = builtins.concatStringsSep ":" (map (t: "${t}/bin") [ coreutils findutils gnugrep world ]);
in
derivation {
  name = "libfuse-solnix-3.10.0"; pname = "libfuse-solnix"; version = "3.10.0";
  system = "x86_64-solaris";
  builder = "/usr/bin/bash";
  PATH = tp;
  src = ../../src/libfuse-solnix;
  inherit solnixDev;
  args = [ "-c" ''
    set -eu
    export PATH="$solnixDev/bin:${tp}"
    /usr/bin/bash ${./path-gate.sh}; . ${./illumos-bin.sh}
    L=$out/lib/amd64
    mkdir -p "$out/bin" "$L/pkgconfig" "$out/include/fuse3" "$out/share/doc/libfuse-solnix"
    B=$PWD/b; mkdir -p "$B"; cd "$B"

    # The XDR routines for NFSv3, generated from the system's own protocol files.
    cp ${libc}/usr/include/rpcsvc/nfs_prot.x ${libc}/usr/include/rpcsvc/rpc_sztypes.x .
    for x in nfs_prot rpc_sztypes; do
      rpcgen -Y "$solnixDev/bin" -C -h -o $x.h $x.x
      rpcgen -Y "$solnixDev/bin" -C -c -o "$x"_xdr.c $x.x
    done

    # rpcgen's output is K&R C (and illumos's xdrproc_t takes no arguments), so it builds as gnu89 without
    # warnings; every cast to xdrproc_t in our own code is a cast-function-type warning by design.
    R="-Wl,-R,${libc}/lib/amd64"
    G="-O2 -m64 -fPIC -std=gnu89 -w -D__EXTENSIONS__ -I$B"
    F="-O2 -Wall -Wextra -Werror -Wno-cast-function-type -m64 -fPIC -D_REENTRANT -D_POSIX_PTHREAD_SEMANTICS"
    F="$F -D__EXTENSIONS__ -I$B -I$src"
    gcc $G -c -o nfs_prot_xdr.o nfs_prot_xdr.c
    gcc $G -c -o rpc_sztypes_xdr.o rpc_sztypes_xdr.c
    gcc $F -DSFUSE_MOUNT_HELPER="\"$out/bin/solnix-fuse-mount\"" -c -o fuse-session.o "$src/fuse-session.c"
    gcc $F -c -o nfs3-server.o "$src/nfs3-server.c"
    gcc -m64 -shared -Wl,-z,defs -Wl,-h,libfuse3.so.3 $R -o "$L/libfuse3.so.3" \
      fuse-session.o nfs3-server.o nfs_prot_xdr.o rpc_sztypes_xdr.o -lnsl -lsocket -lpthread
    ln -s libfuse3.so.3 "$L/libfuse3.so"
    gcc $F $R -o "$out/bin/solnix-fuse-mount" "$src/fuse-mount.c" -lsocket -lnsl
    cp "$src/fuse_lowlevel.h" "$out/include/fuse3/fuse_lowlevel.h"
    cp "$src/README.md" "$out/share/doc/libfuse-solnix/README.md"
    printf '%s\n' "prefix=$out" "libdir=$L" "includedir=$out/include" "" \
      "Name: fuse3" "Description: FUSE 3 low-level API over a loopback NFSv3 server (libfuse-solnix)" \
      "Version: 3.10.0" "Libs: -L$L -Wl,-R,$L -lfuse3 -lpthread" "Cflags: -I$out/include/fuse3" \
      > "$L/pkgconfig/fuse3.pc"

    # The test file system, built as a consumer would: from the installed header and .pc only.
    PC=$(sed -n 's/^Cflags: //p; s/^Libs: //p' "$L/pkgconfig/fuse3.pc" | tr '\n' ' ')
    mkdir -p "$out/libexec/libfuse-solnix"
    gcc -O2 -Wall -Wextra -Werror -m64 -D_REENTRANT -D_POSIX_PTHREAD_SEMANTICS -D__EXTENSIONS__ $R \
      -o "$out/libexec/libfuse-solnix/grantfs" "$src/grantfs.c" $PC

    # Argument checks the helper makes before it needs any privilege (the rest run on a host).
    T=$PWD/t; mkdir -m 0700 "$T"; mkdir "$T/doc"
    refuse() {  # refuse <expected message> <args...>
      want=$1; shift
      if msg=$(XDG_RUNTIME_DIR=$T "$out/bin/solnix-fuse-mount" "$@" 2>&1); then
        echo "FATAL: solnix-fuse-mount accepted $*" >&2; exit 1
      fi
      case $msg in *"$want"*) ;; *) echo "FATAL: solnix-fuse-mount $*: $msg (wanted: $want)" >&2; exit 1 ;; esac
    }
    refuse "usage" mount 127.0.0.1:1
    refuse "must be 127.0.0.1" mount 10.0.0.1:2049 "$T/doc"
    refuse "must be 127.0.0.1" mount localhost:2049 "$T/doc"
    refuse "bad port" mount 127.0.0.1:0 "$T/doc"
    refuse "mount point must be" mount 127.0.0.1:2049 "$T"
    refuse "mount point must be" mount 127.0.0.1:2049 "$T/doc/../../$(basename "$T")"
    refuse "not a libfuse-solnix mount" umount 127.0.0.1:2049 "$T/doc"
    chmod 0755 "$T"; refuse "open to others" mount 127.0.0.1:2049 "$T/doc"

    for f in "$out/bin/solnix-fuse-mount" "$L/libfuse3.so.3" "$out/libexec/libfuse-solnix/grantfs"; do
      bad=$(ldd "$f" | grep '=>' | grep -v '=>[[:space:]]*/nix/store/' || true)
      [ -z "$bad" ] || { echo "FATAL: $f resolves outside the store: $bad" >&2; exit 1; }
    done
    : > zc; /usr/bin/bash ${./zero-checksum.sh} "$out" zc; [ ! -s zc ] || { cat zc >&2; exit 1; }
  '' ];
}
