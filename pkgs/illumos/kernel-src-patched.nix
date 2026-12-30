# kernel-src-patched.nix -- the kernel's part (usr/src/uts, usr/src/common) of the illumos-gate source kernelNd is built
# from, WITH kernelNd's patches applied: the header tree every out-of-tree kernel module compiles against.
#
# kernel-nd.nix applies scripts/patches inside its own build, so kernelNd.src is the bare tarball.  A module built
# against that tree sees the unpatched structs: 0015 (the lx brand) grows vnode_t, proc_t, klwp_t, user_t, zone_t
# and brand_t, so nvidia's nv_get_file_private() read v_type/v_rdev 8 bytes early and NV_ESC_REGISTER_FD refused
# every fd (EINVAL, nvf2, measured with dtrace on a g5).  This is the same tarball plus kernelNd.patches (the drv's
# own attribute, so the list is kernel-nd.nix's and cannot drift), applied the way kernel-nd.nix applies them.
# kernelNd itself still builds from src + patches, so its drv does not move.
#
# The build ends with kernel-layout-check.sh against kernelNd's genunix CTF: the patched tree must match the
# kernel (PASS), and the bare tarball must not (the negative control: if it passes too, the check is blind).
{ kernelNd, gate, gcc, zlib, kmodPath ? null, system ? "x86_64-solaris" }:

derivation {
  name = "illumos-src-patched";
  inherit system gate gcc zlib;
  inherit (kernelNd) src patches;
  kernel = kernelNd;
  check = ./kernel-layout-check.sh;
  # 0031's regression test: the tree's own hidparser.c, built as a userland program, on 39 captured descriptors
  hidparserTest = ../../scripts/test-hidparser-push-pop.sh;
  hidparserCases = ../../scripts/hidparser-test;
  # 0048's regression test: the tree's own axf_rx_make_packet(), built as a userland program, on synthetic frames
  axfRxTest = ../../scripts/test-axf-rx-bound.sh;
  axfRxCases = ../../scripts/axf-rx-test;
  builder = "/usr/bin/bash";
  PATH = if kmodPath == null then "/usr/bin:/usr/sbin:/usr/gnu/bin" else kmodPath;
  args = [ "-c" ''
    set -eu
    export PATH="$gcc/bin:$PATH"
    # Patch the whole tree (the patches reach outside the kernel), then keep the kernel's source alone: usr/src/uts, and
    # usr/src/common, which uts includes (sys/hotplug/pci/pcie_hp.h takes common/pci/pci_strings.h). That is the part
    # every module reads, as NixOS ships a kernel's dev output and not its source. The rest (tests, tools, commands)
    # holds scripts and text for an OpenIndiana host, which the content gate refuses in anything published
    # (docs/build-only-inputs.md). The whole tree is staged inside $out, on disk: the build dir may be a tmpfs, and the
    # tree is 850 MB.
    w="$out/.whole"; mkdir -p "$w" "$out/usr/src"; cp -a "$src/." "$w/"; chmod -R u+w "$w"; cd "$w"
    for p in $patches; do echo "=== patch $p"; patch -p1 --fuzz=0 -s < "$p"; done
    cd /; for d in uts common; do mv "$w/usr/src/$d" "$out/usr/src/$d"; done; rm -rf "$w"
    export GATE_INC="$gate/usr/include"
    # libctf dlopen()s zlib for the kernel's compressed CTF, from /usr/lib unless this names one (ctfdump is 32-bit).
    export LIBCTF_DECOMPRESSOR="$zlib/lib/libz.so.1"
    G="$kernel/kernel/amd64/genunix"
    /usr/bin/bash "$check" "$G" "$out/usr/src/uts"
    rc=0; /usr/bin/bash "$check" "$G" "$src/usr/src/uts" || rc=$?
    [ "$rc" = 1 ] || { echo "FATAL: the unpatched tree gave layout-check rc $rc, not 1 (a mismatch)" >&2; exit 1; }
    echo "negative control: the unpatched tree mismatches, as it must"
    HPH_DIR="$hidparserCases" /usr/bin/bash "$hidparserTest" "$out"
    HPH_DIR="$hidparserCases" /usr/bin/bash "$hidparserTest" "$src" --expect-unpatched
    AXF_RX_DIR="$axfRxCases" /usr/bin/bash "$axfRxTest" "$out"
    AXF_RX_DIR="$axfRxCases" /usr/bin/bash "$axfRxTest" "$src" --expect-unpatched
  '' ];
}
