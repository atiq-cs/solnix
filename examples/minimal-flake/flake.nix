# A minimal solnix system flake for an EC2 instance made from the published raw
# image: the image's own system (configurations/cloud-ec2.nix), a hostname, one
# admin user, and one extra package. README.md beside this file walks from the
# download to `solnix-rebuild switch`. For other machines, solnix-generate-config
# writes the same kind of flake on configurations/base.nix.
{
  # Pin to the rev your image was built from: /etc/solnix-release REVISION.
  # The image's store already holds the kernel of that rev. Until the kernel is
  # served from cache.solnix.io, a rev with a different kernel rebuilds it from
  # source, and that needs an OpenIndiana build host (/opt/onbld), so it fails
  # on the instance. 446aa334 is the rev of the 20261123-446aa334 image.
  inputs.solnix.url =
    "git+https://git.solnix.io/solnix.git?ref=main&rev=446aa3342f37335405fc29812cd455cad6ff3ef6&shallow=0";

  outputs = { solnix, ... }: {
    solnixConfigurations.example = solnix.lib.solnixSystem {
      system = "x86_64-solaris";
      pkgs = solnix.lib.mkPkgs { };
      modules = [
        "${solnix}/configurations/cloud-ec2.nix"
        ({ pkgs, ... }: {
          networking.hostName = "example";
          users.users.alice = {
            uid = 1000;
            group = "staff";
            home = "/home/alice";
            createHome = true;
            extraGroups = [ "sysadmin" ];
            profiles = [ "Primary Administrator" ];
            openssh.authorizedKeys.keys = [ ];   # your ssh public key
          };
          environment.systemPackages = [ pkgs.solnix.jq ];
        })
      ];
    };
  };
}
