{ config, lib, ... }:
# modules/config/swap.nix -- swapDevices (NixOS's option, nixos/modules/config/swap.nix) and the /etc/vfstab it lands in.
#
# illumos reserves swap for every anonymous allocation (it does not overcommit), so the reservation limit is RAM plus
# the swap devices. With none, a machine runs out of reservation long before it runs out of memory: a 32 GB laptop with
# no swap hit it in 17 s while a GPU job held memory, and ESR, the COSMIC panel and ipmgmtd crashed, and exec failed.
# solnix-install creates a <pool>/swap zvol, and solnix-generate-config lists it here.
#
# /etc/vfstab is generated, as NixOS generates /etc/fstab: the gate's stock lines (./vfstab.stock, a copy of the
# file usr/src/cmd/initpkg/vfstab.sh writes) plus one line per swap device. At boot svc:/system/filesystem/usr adds
# them (swapadd -1); a live switch adds and removes them (activation/default.nix). install-be keeps the file a
# real copy (etc_copy), since tools edit it in place.
#
# Only `device`: illumos swap(8) has no priority, no discard policy and no random encryption, and ZFS cannot swap to a
# file, so NixOS's other fields have nothing to drive.
let
  inherit (lib) mkOption types concatMapStrings;
in
{
  options.swapDevices = mkOption {
    type = types.listOf (types.submodule {
      options.device = mkOption {
        type = types.strMatching "/dev/.+";
        example = "/dev/zvol/dsk/rpool/swap";
        description = "The swap device: a zvol, e.g. /dev/zvol/dsk/rpool/swap.";
      };
    });
    default = [ ];
    example = [ { device = "/dev/zvol/dsk/rpool/swap"; } ];
    description = "The swap devices, each a /etc/vfstab swap line.";
  };

  config.environment.generatedEtc."vfstab" = builtins.readFile ./vfstab.stock
    + concatMapStrings (d: "${d.device}\t-\t\t-\t\tswap\t-\tno\t-\n") config.swapDevices;
}
