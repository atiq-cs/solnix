# arnold-m4-test: the boot-once test BE for M4's Intel steps on arnold (the maintainer's ThinkPad X1 Extreme Gen 1:
# Coffee Lake-H, UHD 630 at 00:02.0 = 8086:3e9b, and a GTX 1050 Ti that stays unbound).  The steps it serves are in
# werk /scratch/solnix-fanout1/prime5/INTEL-TEST-SHEET.md.  Test-only: no image builds it.
#
# It is cloud-ec2 (DHCP on any wired NIC, no personal identity, the IMDS key fetch a no-op off EC2) plus three things:
#   - i915 bound at boot to arnold's iGPU ONLY (pciex8086,3e9b), not to every id in pkgs.solnix.i915Aliases;
#   - the deadman and a dump device armed, as the staged GPU attach requires (docs/x1e-gpu-runtime-bind.md);
#   - libdrm's modetest, the "i915 scanout unchanged" control (sheet step 7).
# No nouveau and no nvidia: hardware.graphics.nvidia.driver stays "none" and nvidia.attachAtBoot false, so nothing in
# this BE binds the 1050 Ti (our nouveau has no GSP firmware for Pascal).
#
# Where it runs: arnold boots it from a SEPARATE USB drive, installed as a BE on that drive's pool (named rpool, as
# solnix-install's default; the dump zvol below lives there) and activated for one boot (beadm activate -t).  arnold's
# internal disk is never touched, not even imported.
#
# TODO(M4 stack rebase): the M4 modules are not in this BE yet.  Today it carries main's i915-driver, which has no
# misc/dmabuf and no foreign import, so only the sheet's steps 1-3 (attach, card0, the i915 dma-buf control) run on it.
# The stack (wip/prime2-dmabuf .. wip/prime4-xtest) sits on main 7d9cd9a0 and needs a rebase onto 1875e869 first:
# werk /scratch/solnix-fanout1/prime5/SUCCESSOR.md.  Once this branch carries the rebased stack:
#   - mkGpuKernel lays kernel/misc/amd64/dmabuf next to i915 by itself (parts 1 + 3), so nothing changes here for those;
#   - add pkgs.solnix.dmabuf-xtest (test only): its kernel/drv/amd64/dmabuf_xtest and dmabuf_xtest.conf in the kernel
#     tree and a dmabuf_xtest driver DB line, and its share/dmabuf-xtest/src (prime_i915.c, prime_xtest.c) for the
#     sheet's steps 4-8.  dmabuf-xtest cannot be added before the rebase: its package reads src/drm-port/dmabuf
#     (dmabuf_il.h) and links against pkgs.solnix.dmabuf-module, neither of which exists on main.
{ pkgs, ... }: {
  imports = [ ./cloud-ec2.nix ];

  networking.hostName = "arnold-m4";

  hardware.graphics.i915.attachAtBoot = true;
  hardware.graphics.i915.aliases = [ "pciex8086,3e9b" ];

  solnix.dumpadm = {
    enable = true;
    device = "/dev/zvol/dsk/rpool/dump";
    deadman = true;
  };

  environment.systemPackages = [ pkgs.solnix.libdrm-tests ];
}
