# LX-4 test system (test-only, not an image): cloud-ec2 plus one lx zone (lxa) and one native zone (nat). Its toplevel is installed
# as a BE on an EC2 test host to run the LX-4 checks (zone boot, an lx process, the negative controls) against a real world.
{ ... }: {
  imports = [ ./cloud-ec2.nix ];
  solnix.enableZones = true;
  solnix.zonesNetwork.uplinks = [ "ena0" ];
  solnix.zones.lxa = { brand = "lx"; address = "10.231.9.2/24"; };
  solnix.zones.nat = { address = "10.231.9.3/24"; };
}
