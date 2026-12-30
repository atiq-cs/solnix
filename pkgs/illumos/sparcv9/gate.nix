# pkgs/illumos/sparcv9/gate.nix -- the sparcv9 gate proto: headers, crt objects and the lib/sparcv9 + usr/lib/sparcv9 libraries of
# the illumos-gate packages of OpenIndiana Hipster 2026.04 on sun (sun4u), the bootstrap set's sparcv9 analogue of x86's proto.
# Made once with ./mk-proto-tarball.sh on sun: the 218 packages at SUNWcs's version (0.5.11-2025.0.0.21764), 1997 paths, one top
# dir, sorted, owner 0, mtime 315532800, gzip -n (two runs byte-identical). Banked /scratch/solnix-bank/lixu2-sparcv9/.
# 2026-11-12: lib/sparcv9/libc.so.1 replaced by OI's own libc rebuilt with the memset_s fix (src/sparcv9-gate-patches/
# libc-respin-20261112/: same tree, compiler and flags as OI's build, the one source change; every other member byte-identical).
# 2026-12-04 (sv9dof1): that libc rebuilt with `dtrace -xstrip`, as x86's gate.nix does: the first respin's .SUNW_dof carried the
# build zone's uname(2) (nodename lixu). The DOF loses only its utsname and comments sections; the probes are unchanged.
# Unlike x86's fetch-tarball.nix (a recursive FOD copying with host cp) the tree is Nix's own builtin:unpack-channel output, so no
# host tool touches it (drv-gate A1-A4 pass without an exemption).
# 2026-11-13 (sv9q): the unpacked tree is a FIXED-OUTPUT derivation, as x86's (s7zkx8nx) and aarch64's (4plaq66w) protos are:
# outputHash is the NAR this unpack gives (measured on the sparcv9 zone, 42340896 B; banked /scratch/solnix-bank/sv9q-20261113/). Its path is
# then content-addressed and infra serves it through the CA lane. As a built path it FAILs publish-gate (its libraries are a sysroot's,
# NEEDing host libs: sv9q q13), and gcc's out references it (--with-sysroot), so the input-addressed proto made gcc unpublishable.
# shortcut: until infra hosts the URL, add the banked tarball to the store first (`nix-store --add-fixed sha256 proto-root_sparcv9.tar.gz`
# gives this FOD's path: a fixed output depends only on name + hash); after that nothing changes.
{ }:
let
  tarball = import <nix/fetchurl.nix> {
    url = "https://s3.solnix.io/solnix-cache/ami/sparcv9-proto-oi202604-21764-memset_s-xstrip/proto-root_sparcv9.tar.gz";
    sha256 = "cba34c766df99302017fa1a40c0c0941b5a7cd8bfec79417838f5e3a067785de";
  };
  tree = derivation {
    name = "illumos-sparcv9-gate-proto";
    system = "builtin";
    builder = "builtin:unpack-channel";
    src = tarball;
    channelName = "proto";
    outputHashMode = "recursive"; outputHashAlgo = "sha256";
    outputHash = "0c0ibw67gswpbridy5vdy5ivmlb7dfyn73lgvjr59z2i3pzyzw3m";
  };
in "${tree}/proto"
