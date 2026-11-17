# ZFS pools on solnix: what imports, and TRIM

## Pools made by OpenZFS 2.2 or later don't import

solnix's ZFS is illumos's, and illumos has no `com.delphix:head_errlog`. OpenZFS 2.2
added that feature, and a default `zpool create` there enables every feature it knows.
`head_errlog` becomes **active as soon as it is enabled** (zpool-features(7): "This
feature becomes active as soon as it is enabled and will never return to being
enabled"), and it is not read-only compatible. A pool created with the defaults on
OpenZFS 2.2+ (current Linux, FreeBSD 14) therefore can't be imported on solnix, not
even with `-o readonly=on`, and no later `zpool` command on the OpenZFS side can make it
importable again.

Other OpenZFS-only features (`zstd_compress`, `draid`, `blake3`, ...) block an import the
same way once they are active.

To make a pool on OpenZFS that solnix can import, restrict its features when you create
it, for example `zpool create -o compatibility=compat-2021 ...`. Every feature in
OpenZFS's `compat-2018` through `compat-2021` files is one that illumos-gate has (we
checked the feature lists against `usr/src/common/zfs/zfeature_common.c`; we haven't
tried the import). Pools created on solnix import on OpenZFS.

## autotrim is off, and avoid `zpool trim` on NVMe and virtio disks

Two open illumos bugs let ZFS TRIM lose data:

- [illumos 18615](https://www.illumos.org/issues/18615): on `nvme` and `vioblk` disks,
  ZFS treats a TRIM as done before the disk has done it. A write that ZFS later sends to
  the same blocks can reach the disk first, and the late deallocate wipes it. That shows
  up as checksum errors, or as silent damage on one side of a mirror until a scrub. It
  hits manual `zpool trim` as well as autotrim. `sd` disks (SATA, SAS) and file vdevs
  are not affected.
- [illumos 18384](https://www.illumos.org/issues/18384): autotrim can corrupt a pool.

Until both fixes are in solnix's illumos-gate pin:

- Every pool that solnix creates (the installer's root pool, images, the ephemeral
  data pool, scratch pools) is created with `-o autotrim=off`. That is illumos's
  default anyway; the flag is explicit so nobody turns it on by accident. Check a pool
  with `zpool get autotrim <pool>`, and set it back with `zpool set autotrim=off <pool>`.
- **Don't run `zpool trim` on NVMe or virtio disks** (laptops' NVMe, EC2 Nitro NVMe and
  EBS, QEMU/KVM virtio). On SATA/SAS (`sd`) disks and file vdevs it is safe. solnix
  schedules no periodic trim. NixOS's `services.zfs.trim` (on by default there) is
  deliberately not ported.

`zpool trim` itself is left alone; it is illumos's tool. `scripts/test-autotrim-off.sh`
fails if a solnix script creates a pool without `autotrim=off`, or if anything runs or
schedules `zpool trim`. Remove both rules once the pin carries 18615 and 18384.
