# configurations/cloud-ec2.nix — the public-cloud (EC2 AMI) solnix system.
#
# base.nix + the public-AMI deltas: the IMDS first-boot keypair fetch stays ON
# (so a launcher's EC2 keypair logs in), and the evidence-based MTU raise is OFF.
#
# WHY MTU OFF: solnix-mtu reboots to apply a jumbo-MTU ena.conf change
# (scripts/solnix-mtu.sh), and on a fresh public AMI whose /var/lib/solnix stamp
# does not persist across that reboot it reboot-LOOPS (measured on m5.large: 12
# cycles, "reboot: initiated by root" every ~30s). The MTU raise is an opt-in
# optimization, not needed for a working cloud image, so a public AMI ships with
# the boot-safe 1500 MTU and no self-reboot. (This is the only delta vs base.)

{ config, lib, ... }:

{
  imports = [ ./base.nix ];

  # IMDS first-boot keypair fetch: ON (the whole point of a loginnable public AMI).
  solnix.cloud.ec2.firstBootAuthKeys = true;

  # Grow the root pool onto whatever EBS size the launcher picked (NixOS amazon-image.nix sets the same).
  services.zfs.expandOnBoot = "all";
  # No channel copy in the first public cloud image: the repo source it carries still names LAN hosts in ~42 comments,
  # and in a raw pool image they sit in lz4-compressed blocks, where the identity gate's byte scan reads fragments that
  # an exact-line allowlist can't match. NixOS's amazon image ships a channel; restore it (drop these two lines) once the
  # next world wave scrubs those comments (HOLD-next-wave.md, img7 and scrub1).
  nix.channel.enable = false;
  # <nixpkgs> and <solnix> through the flake registry instead, as NixOS's nixpkgs.flake.setNixPath default
  # (nixpkgs=flake:nixpkgs): the edition's source, fetched on first use, with no copy in the image.
  nix.nixPath = [ "nixpkgs=flake:nixpkgs" "solnix=flake:solnix" ];
  # The registry's default is a store copy of the tree, the copy kept out above, so name this revision on the git host.
  nix.registry = lib.genAttrs [ "solnix" "nixpkgs" ] (_: {
    to = { type = "git"; url = "https://git.solnix.io/solnix.git"; ref = "main"; }
      // lib.optionalAttrs (config.solnix.revision != null) { rev = config.solnix.revision; };
  });

  # MTU self-raise + reboot: OFF for cloud images (reboot-loop hazard above).
  solnix.mtu.enable = false;

  # NTP: add EC2's link-local source (169.254.169.123). It is the right source
  # on EC2 (stratum-1, no WAN hop), unreachable off-EC2 -- which is why
  # first-boot-defaults.nix's default is the public pool alone (a laptop that
  # carried the link-local address would never sync). The pool lines are always
  # appended, so a non-EC2 clone of this image still keeps time.
  solnix.defaults.extraNtpServers = [ "server 169.254.169.123" ];

  # DHCP on whatever wired NIC the instance has, as NixOS's useDHCP default does: ena0 on EC2, e1000g0 or vioif0 on
  # KVM/OpenStack/Proxmox. base.nix's named ena0 alone left a KVM guest with no address (solnix-net waited 300 s for
  # ena0, ipfilter's start timed out behind it). solnix-net, not solnix-netd: its bringup keeps the ena ifconfig
  # fallback (gotcha #15).
  networking.interfaces = lib.mkForce { };
  networking.useDHCP = true;
  networking.solnix-netd.enable = false;
}
