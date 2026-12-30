# aarch64/kernel.nix -- the aarch64 kernel slice a solnix system boots (pkgs.solnix.kernel on aarch64; x86 builds its
# kernel from source, ../kernel-nd.nix).
#
# Three parts:
#   * the gate proto's kernel trees: kernel/, usr/kernel/, platform/ (armv8 and the QEMU/RPi4 platform dirs bootadm's
#     filelist names), and boot/ (loader64.efi, forth, fonts, bootadm's create_ramdisk and extract_boot_filelist);
#   * kmods-v4 laid over them: nine kernel objects (unix genunix wc ena rootnex nvme gicv3_its ecam pcierc) that the
#     September proto lacks fixes for.  Without them a Graviton VM stops after the loader's "Booting..." and metal
#     loses ena0 on the first reboot;
#   * one line appended to kernel/drv/ena.conf, which moves ena from interrupt level 6 to 7 (the Graviton3 stopgap
#     below).
#
# XXX kmods-v4 is a binary stopgap, a fixed-output input pinned by sha256 like the proto itself, until the aarch64
# kernel builds from source here (docs/aarch64-ec2-image.md, "The kernel").  Provenance: built 2026-10-30 by the
# aa64vm lane on its OI cross build host "bh" (bh-vm-k.sh tag v4), from the richlowe arm64-gate tree at 6cd2521c1e
# (the proto's rev), by bh-aa64h-k.sh, with the patch scripts under src/aarch64-arm64-gate-patches/: the Nitro VM
# fixes nitro-vm-20261030/ (commit b6de555f: p10 ena admin poll, p11 dboot -mstrict-align, p12 16550 console, p13 ITS
# BASER page size) on top of the IORT ITS routing in nvme-intr-20261023/ (commit 682b3d1c, the aa64c fix carried in
# the dboot_synth_fdt.c base), its-per-rc-20261027/ p1-p7, serror-20261024/ b1-01..03 + b2-01, and
# ena-admin-20261028/ p8.  The image v4 (raw 3f579dd4) and its clean recut v4c (ami-00aaaeab5319c1ce7) run exactly
# these nine files.  The tar is banked (werk /scratch/solnix-aa1/in/kmods-v4.tar, floki
# /scratch/solnix-bank/aimg2/kmods-v4.tar) and not hosted yet: add it to the store with
# `nix-store --add-fixed sha256 kmods-v4.tar` before building.
{ pkgs, gate, system ? "aarch64-solaris" }:

let
  kmodsV4 = import <nix/fetchurl.nix> {
    name = "kmods-v4.tar";
    url = "https://s3.solnix.io/solnix-cache/archive/aarch64/kmods-v4.tar";
    sha256 = "0fc6626c85f0616c717ffe9ae44a25a07049951cb9c0613ee4713b34cd8b4d9e";
  };
in
derivation {
  name = "illumos-aarch64-kernel"; pname = "illumos-aarch64-kernel";
  inherit system gate kmodsV4;
  builder = "${pkgs.bash}/bin/bash";
  PATH = "${pkgs.coreutils}/bin:${pkgs.gnutar}/bin:${pkgs.findutils}/bin:${pkgs.gnused}/bin";
  args = [ "-c" ''
    set -eu
    mkdir -p "$out/usr"
    cd "$gate"
    tar cf - kernel platform boot | (cd "$out" && tar xf -)
    tar cf - usr/kernel | (cd "$out" && tar xf -)
    find "$out" ! -type l -exec chmod u+w {} +
    # The nine v4 objects, each of which must replace a file the proto ships.
    W=$TMPDIR/kv4; mkdir -p "$W"; (cd "$W" && tar xf "$kmodsV4")
    n=0
    for f in $(cd "$W" && find . -type f | sed 's,^\./,,'); do
      [ -f "$out/$f" ] || { echo "FATAL: kmods-v4 has $f, which the proto does not ship" >&2; exit 1; }
      cp "$W/$f" "$out/$f"; n=$((n+1))
    done
    [ "$n" = 9 ] || { echo "FATAL: kmods-v4 laid $n objects, want 9" >&2; exit 1; }
    # XXX Graviton3 stopgap.  A Graviton3 (m7g) does not hold off an MSI-X interrupt (LPI) whose priority has bit 3 set
    # with a priority mask of the same value; Graviton2 does.  The kernel's priority, 0xF8 - 8 * level, sets that bit
    # at every even level, and ena runs at 6 (the PCI network class default), so under network traffic ena's handler
    # is re-entered at its own level and the kernel panics (cpu_intr_actv, armv8/os/intr.c:257).  Level 7 has the bit
    # clear.  The property is ena.conf's because ena's are the only MSI-X interrupts at an even level on an EC2 instance
    # (nvme runs at 5).  Drop the line when gicv3_its itself picks a safe LPI priority (the p14 patch,
    # src/aarch64-arm64-gate-patches/g3-lpi-prio-20261225).  NB: scripts/solnix-mtu.sh rewrites this file and keeps
    # every line that does not start with "mtu".
    C="$out/kernel/drv/ena.conf"
    [ -f "$C" ] || { echo "FATAL: the proto ships no kernel/drv/ena.conf" >&2; exit 1; }
    echo 'pci-class-priorities=0x20000,0xff0000,7;' >> "$C"
    # bootadm runs these two as root; their #!/bin/ksh -p becomes #!/usr/bin/env ksh, as ../kernel-nd.nix does.
    B="$out/boot/solaris/bin"
    for f in create_ramdisk extract_boot_filelist; do
      [ "$(head -1 "$B/$f")" = '#!/bin/ksh -p' ] || { echo "FATAL: $B/$f does not start #!/bin/ksh -p" >&2; exit 1; }
      { echo '#!/usr/bin/env ksh'; tail -n +2 "$B/$f"; } > "$TMPDIR/sb"; cat "$TMPDIR/sb" > "$B/$f"
    done
    [ -f "$out/platform/armv8/kernel/aarch64/unix" ] && [ -f "$out/kernel/aarch64/genunix" ] \
      && [ -f "$out/boot/loader64.efi" ] || { echo "FATAL: no unix, genunix or loader64.efi" >&2; exit 1; }
    echo "aarch64 kernel: proto trees + $n kmods-v4 objects, $(find "$out" -type f | wc -l | tr -d ' ') files" >&2
  '' ];
}
