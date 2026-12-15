{ config, lib, pkgs, ... }:
# modules/config/zfs.nix -- services.zfs.expandOnBoot, NixOS's option (nixos/modules/tasks/filesystems/zfs.nix
# zpool-expand-pools; amazon-image.nix sets it to "all"): after import, `zpool online -e` every disk of the pools.
# On illumos this relabels a whole-disk (zpool create -B) vdev onto a grown disk (libzfs zpool_relabel_disk);
# a vdev on a slice (whole_disk=0) is left as it is, so it never edits a partition table under a slice.
# The kernel already does the same at import when autoexpand=on; this makes it explicit and lets other
# services (site/solnix-dump-size) order after the grow.
# No services.zfs.trim here: NixOS defaults it on (a weekly `zpool trim`), and illumos 18615 lets a TRIM wipe later
# writes on nvme/vioblk disks. Nothing solnix ships may run or schedule `zpool trim` until the gate pin carries 18615
# (scripts/test-autotrim-off.sh enforces it). Pools are created with autotrim=off for 18615 + 18384.
# services.zfs.arcMaxMiB caps the ARC (zfs_arc_max) via /etc/system.d, to win the pageout race on a host that swaps
# to a ZFS zvol (see the option, and scripts/test-memguard.sh for the render).
let
  cfg = config.services.zfs;
  pools = if cfg.expandOnBoot == "all" then "$(zpool list -H -o name)" else lib.escapeShellArgs cfg.expandOnBoot;
  script = pkgs.writeTextFile {
    name = "solnix-zpool-expand";
    executable = true;
    text = ''
      #!/bin/sh
      PATH=/usr/sbin:/usr/bin:/sbin
      for p in ${pools}; do
        for d in $(zpool status "$p" | awk '$1 ~ /^c[0-9]+t[0-9A-Fa-f]+d[0-9]+(s[0-9]+)?$/ {print $1}'); do
          zpool online -e "$p" "$d" && echo "online -e $p $d" || echo "WARN: zpool online -e $p $d failed"
        done
        zpool list -H -o name,size "$p"
      done
      exit 0
    '';
  };
in
{
  options.services.zfs.expandOnBoot = lib.mkOption {
    type = lib.types.either (lib.types.enum [ "disabled" "all" ]) (lib.types.listOf lib.types.str);
    default = "disabled";
    example = [ "spool" ];
    description = ''After importing, expand each device in the given pools ("all": every imported pool).'';
  };

  # The ZFS ARC cap (zfs_arc_max). illumos swaps to a ZFS zvol, and ZFS needs memory to write; under near-OOM the
  # page-pusher can block on a swap write that the ARC will not release memory for, and pageout_deadman panics the box
  # (lixi 2026-12-15, a 23 GiB build on 32 GiB RAM). A lower ARC cap leaves the reclaim thread more headroom and lets it
  # win that race, the mitigation SmartOS uses for the same swap-on-zvol hazard. This is an absolute byte cap because
  # /etc/system is read once at boot and cannot compute a fraction of RAM; set it per host to roughly 1/8..1/4 of RAM
  # (e.g. 4096 on a 32 GiB laptop). Off by default: a dedicated builder wants a large ARC, and only a machine that both
  # builds heavily and runs short of RAM (a desktop, a laptop) needs the cap. The durable fix is swap on a dedicated
  # slice or a non-ZFS file rather than a zvol (an installer-roadmap item); until then this plus solnix-memguard keep a
  # heavy build from panicking the host.
  options.services.zfs.arcMaxMiB = lib.mkOption {
    type = lib.types.nullOr lib.types.ints.positive;
    default = null;
    example = 4096;
    description = ''
      Cap the ZFS ARC (zfs_arc_max) at this many MiB via /etc/system.d. null leaves it at the ZFS default
      (a large fraction of RAM). Set it low (about 1/8 to 1/4 of RAM) on a memory-constrained host that swaps
      to a ZFS zvol, so the reclaim thread wins the pageout race and the box does not pageout_deadman-panic
      under a heavy build.
    '';
  };

  config = lib.mkMerge [
  (lib.mkIf (cfg.arcMaxMiB != null) {
    # One hex byte value, so an operator reading /etc/system.d sees exactly what the kernel will use.
    environment.generatedEtc."system.d/solnix-arc-cap" =
      "* ZFS ARC cap (services.zfs.arcMaxMiB): ${toString cfg.arcMaxMiB} MiB, to win the pageout race under swap pressure\n"
      + "set zfs:zfs_arc_max = 0x${lib.toHexString (cfg.arcMaxMiB * 1024 * 1024)}\n";
  })
  (lib.mkIf (cfg.expandOnBoot != "disabled") {
    smf.services.solnix-zpool-expand = {
      enable = true;
      category = "site";
      description = "solnix: zpool online -e the pools' disks (services.zfs.expandOnBoot)";
      model = "transient";
      start = { exec = "${script}"; timeoutSeconds = 300; };
      stop.exec = ":true";
      requires = [ "svc:/system/filesystem/local:default" ];
    };
  })
  ];
}
