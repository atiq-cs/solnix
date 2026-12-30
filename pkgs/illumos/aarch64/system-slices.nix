# aarch64/system-slices.nix -- the slices a module-system toplevel (modules/system/activation) lays into a boot
# environment, for the aarch64 gate proto: the same recipes as x86's pkgs/illumos/default.nix, with aarch64 switches.
#   world     the relocated gate userland (../mk-proto-world.nix, aarch64 = true)
#   early     init, sh, zfs, mount, autopush as real files in each BE (../mk-proto-slice.nix, aarch64 = true)
#   stock     the gate's /etc and /var templates (../mk-stock.nix)
#   worldMan  the base man pages (../mk-world-man.nix)
#   drivers   the /etc driver database (./data/drivers + x86's minor_perm and attribute tables; README there)
#   kernel    the kernel slice (./kernel.nix; the kmods-v4 stopgap)
#
# Caller contract: pkgs is the finished aarch64 set (zlib, libxml2, nspr, nss come from it, as x86's world takes
# srcPkgs'); libcExtra is the libthread/libkstat copy nss links.  Nothing here moves an existing aarch64 drv: the
# served illumos-gate-libs-home row keeps its own attr, and world is a new attr name on this set.
{ pkgs, gate, libc, rtld, gcc, libcExtra, system ? "aarch64-solaris" }:

let
  world = import ../mk-proto-world.nix {
    inherit gate system; aarch64 = true; libcSlice = libc;
    sharedLibs = [ libcExtra ];
    deps = [ pkgs.zlib pkgs.libxml2 pkgs.nspr pkgs.nss gcc.lib ];
    fixups = true;
    # shortcut: every iconv converter stays in the world (no `iconv` output): the x86 keep list (../data/iconv-utf-8.list)
    # names amd64/ paths this proto lacks, and iconv-split.sh checks amd64 modules. Upgrade with an aarch64 keep list.
    iconvKeep = null;
    # Measured on the aarch64 proto 4plaq66w (the build's own found set, 2026-11-30): x86's classes (../mk-proto-world.nix
    # names each library and why the base lacks it: hal + polkit, net-snmp, OpenSSL 1.0, the gate's python bindings)
    # without the amd64 twins, with python3.13 for python3.9, and without bhyve, poold, tpmadm, pkcs11_tpm and
    # latencytop, which this proto does not ship.
    dropUnloadable = [
      "lib/crypto/kmf_openssl.so.1" "usr/bin/cdrw" "usr/bin/rmmount" "usr/bin/volcheck" "usr/bin/volrmmount"
      "usr/lib/fm/libfmd_snmp.so.1" "usr/lib/fm/notify/snmp-notify" "usr/lib/hal/hal-is-caller-privileged"
      "usr/lib/hal/hal-storage-cleanup-all-mountpoints" "usr/lib/hal/hal-storage-cleanup-mountpoint"
      "usr/lib/hal/hal-storage-closetray" "usr/lib/hal/hal-storage-eject" "usr/lib/hal/hal-storage-mount"
      "usr/lib/hal/hal-storage-unmount" "usr/lib/hal/hal-storage-zpool-export" "usr/lib/hal/hal-storage-zpool-import"
      "usr/lib/hal/hald" "usr/lib/hal/hald-addon-acpi" "usr/lib/hal/hald-addon-cpufreq"
      "usr/lib/hal/hald-addon-network-discovery" "usr/lib/hal/hald-addon-storage" "usr/lib/hal/hald-probe-acpi"
      "usr/lib/hal/hald-probe-network-printer" "usr/lib/hal/hald-probe-printer" "usr/lib/hal/hald-probe-storage"
      "usr/lib/hal/hald-probe-volume" "usr/lib/hal/hald-probe-xkb" "usr/lib/hal/hald-runner" "usr/lib/inet/wpad"
      "usr/lib/krb5/plugins/preauth/pkinit.so.1" "usr/lib/libhal-storage.so.1.0.0" "usr/lib/libhal.so.1.0.0"
      "usr/lib/libpolkit.so.0.0.0" "usr/lib/python3.13/vendor-packages/libbe_py.so"
      "usr/lib/python3.13/vendor-packages/solaris/misc.so" "usr/lib/python3.13/vendor-packages/zfs/ioctl.so"
      "usr/lib/rmvolmgr" "usr/lib/smtp/sendmail/sendmail" "usr/sbin/hal-device" "usr/sbin/hal-find-by-capability"
      "usr/sbin/hal-find-by-property" "usr/sbin/hal-get-property" "usr/sbin/hal-set-property" "usr/sbin/lshal"
      "usr/sbin/polkit-is-privileged"
    ];
  };
in
{
  inherit world;

  early = import ../mk-proto-slice.nix {
    inherit gate system; aarch64 = true; name = "illumos-early";
    deps = [ libc rtld pkgs.zlib pkgs.libxml2 ];
    bins = [ "sbin/init" "sbin/sh" "sbin/zfs" "sbin/mount" "sbin/autopush" ];
    allowUnresolved = [ ];
  };

  stock = import ../mk-stock.nix { inherit gate world system; links = ./data/stock-links.tsv; };

  # The arm64 gate builds no fd (floppy) driver, so its proto keeps man4d/fdc.4d -> fd.4d with no fd.4d.
  worldMan = import ../mk-world-man.nix { inherit gate system; dropLinks = [ "man4d/fdc.4d" ]; };

  # x86's database with the aarch64 name_to_major and driver_aliases (./data/drivers/README says where they come from).
  # A store-only data copy: the builder uses pkgs' bash and coreutils, not a host PATH, so it needs no bootstrap exemption.
  drivers = derivation {
    name = "illumos-driver-db"; inherit system;
    x86 = ../data/drivers; a64 = ./data/drivers;
    builder = "${pkgs.bash}/bin/bash";
    PATH = "${pkgs.coreutils}/bin";
    args = [ "-c" ''
      set -eu
      mkdir -p "$out"
      for f in minor_perm driver_classes device_policy.add devlink.tab.add etc-var-attrs.tsv setuid.tsv; do cp "$x86/$f" "$out/$f"; done
      for f in name_to_major driver_aliases README; do cp "$a64/$f" "$out/$f"; done
    '' ];
  };

  kernel = import ./kernel.nix { inherit pkgs gate system; };
}
