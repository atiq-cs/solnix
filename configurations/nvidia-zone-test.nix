# nvidia-zone-test (test-only, not an image): cloud-ec2 plus one lx zone, cuda, with NVIDIA's CUDA/Vulkan userspace
# (solnix.zones.<name>.nvidia.enable), for scripts/test-nvidia-zone.sh on an EC2 g5 (A10G).  The host binds the GPU
# to nvidia-oss in a test BE laid by hand (docs/nvidia-compute-zone.md, "Testing it"); this config is the zone side.
# Unfree: it opts in to NVIDIA's userspace only, by name.
{ config, lib, ... }: {
  imports = [ ./cloud-ec2.nix ];
  nixpkgs.config.allowUnfreePredicate = p: builtins.elem (lib.getName p) [ "nvidia-linux-userspace" ];
  solnix.enableZones = true;
  solnix.firewall.enable = true;
  solnix.zonesNetwork.uplinks = [ "ena0" ];
  solnix.zones.cuda = {
    brand = "lx"; address = "10.231.0.5/24"; lxKernelVersion = "5.10.0"; autoStart = false;
    nvidia.enable = true;
  };
  # the NEG: the same Debian zone without nvidia.enable
  solnix.zones.plain = { brand = "lx"; address = "10.231.0.6/24"; lxKernelVersion = "5.10.0"; autoStart = false;
    lxRootfs = config.solnix.lxAppsZone.image; };
}
