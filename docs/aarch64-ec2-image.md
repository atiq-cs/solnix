# The aarch64 EC2 image (Graviton)

The aarch64 EC2 image boots the same module-system toplevel x86's does: `configurations/cloud-ec2.nix`, evaluated for
aarch64-solaris as `solnixConfigurations.cloud-ec2-aarch64` (flake output `cloudEc2Aarch64Toplevel`).  It carries the
same services as x86's (sshd, nix-daemon, solnix-ec2-first-boot, solnix-net, solnix-zpool-expand) and the same
first-boot identity rules: no host keys, no hostid, no root key, and a pool created as nodename solnix with hostid 0.

## Building it

There is no lofi path on aarch64 yet: on the v4 kernel `lofiadm -la` attaches a file and then wedges (`lofiadm -d`
says Device busy, and every later lofiadm hangs).  So the image goes onto a real disk on a Graviton host running a
booting aarch64 image (the v4c AMI or this one):

1. Realise the toplevel on that host.  `kmods-v4.tar` must be in the store first (below):
   `nix-store --add-fixed sha256 kmods-v4.tar`.
2. Attach an empty EBS volume (10 GiB gp3 is enough; zpool-expand grows the pool at first boot).  A Nitro VM sees a
   new volume only after `devfsadm`, and on some hosts only after a reboot.
3. Set nodename solnix and hostid 0 (`uname -S solnix`; `echo 'hw_serial/v 0x30 0' | mdb -kw`), run the toplevel's
   own `bin/solnix-install <disk> <toplevel>` with `SOLNIX_POOL=spool SOLNIX_IMAGE_BUILD=1 SOLNIX_CLOUD_IMAGE=1` and
   `SOLNIX_NIXSTORE` set to the toplevel's nix-store, then restore the host's nodename and hostid.
4. Make sure spool is exported, `create-snapshot` the volume, and `register-image` with architecture arm64, boot mode
   uefi, ENA support and root device /dev/sda1.  The raw for a bank is `dd` of the volume's p0 node.

solnix-install's aarch64 path differs from x86's only where the machine does: kernel paths under
platform/armv8/kernel/aarch64, the ESP loader at EFI/Boot/bootaa64.efi, no BIOS stage (Graviton is UEFI only, metal
too), and a hand-made boot sector for mkfs pcfs (aarch64 has no /boot/pmbr).

The first boot answers ssh about 5 minutes after launch on an m6g.large (measured 2026-11-30).

## The kernel: kmods-v4, a stopgap

`pkgs/illumos/aarch64/kernel.nix` takes the gate proto's kernel trees and lays nine kernel objects from kmods-v4 over
them (unix, genunix, wc, ena, rootnex, nvme, gicv3_its, ecam, pcierc).  The September proto's kernel stops after the
loader's "Booting..." on a Nitro VM; the v4 objects carry the fixes (src/aarch64-arm64-gate-patches/nitro-vm-20261030
and the patch dirs it builds on; kernel.nix names them).  kmods-v4 is a fixed-output input pinned by sha256
(0fc6626c85f0616c717ffe9ae44a25a07049951cb9c0613ee4713b34cd8b4d9e), like the proto itself, and is not hosted yet.

kernel.nix also appends `pci-class-priorities=0x20000,0xff0000,7;` to `kernel/drv/ena.conf`, which runs ena's
interrupts at level 7 instead of 6.  On Graviton3 (m7g) an MSI-X interrupt at an even level can interrupt its own
handler, and the stock image panicked within seconds of network traffic (`cpu_intr_actv`, armv8/os/intr.c:257);
Graviton2 is not affected.  The line is a stopgap for a gicv3_its fix that is written but not built
(src/aarch64-arm64-gate-patches/g3-lpi-prio-20261225); it goes away with kmods-v4.

The exit is a from-source aarch64 kernel: the aarch64 twin of pkgs/illumos/kernel-nd.nix, building the arm64-gate tree
at the proto's rev 6cd2521c1e with those patch dirs turned into patch files, under a cross toolchain that is itself a
store input.  When it lands, kernel.nix uses its output instead of kmods-v4, and the image is boot-tested on a Graviton
VM and on metal before kmods-v4 goes away.
