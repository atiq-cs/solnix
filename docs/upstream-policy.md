# Staying close to upstream illumos-gate

Policy (maintainer, 2026-11-17): **catch up with upstream, and keep our fork as close to upstream as
we can from now on.** solnix carries illumos-gate as `rev` in `pkgs/illumos/gate.nix` and
`pkgs/illumos/kernel-nd.nix`, plus the patches in `scripts/patches/`. Each patch is a fork. Each
week the pin stays put, the ZFS and security fixes upstream has already shipped don't reach our
users.

How we got here: the pin sat at `ac45d71fc2` (committed 2026-07-23) for 117 days. By 2026-11-16
master was 244 commits ahead, including 38 commits to the ZFS sources (illumos numbers them as 52
fixes) and 7 fixes that read as security fixes. Nobody decided to stay behind. Nothing reported it.
This document is the decision, and `scripts/upstream-watch.sh -p` is the report.

NixOS does the same thing: nixpkgs follows each upstream release, and a kernel bump goes through
the channel's tests. solnix's equivalent is the re-pin wave below.

## 1. Catch up now

Re-pin to illumos-gate master (`4a5822399e`, 2026-11-16, or a newer master when the build starts).
The plan, the patch table and the build order are in the re-pin wave's PLAN (2026-11-17: pin1).
After this wave the pin is 0 commits behind.

## 2. Keep the delta small

Every patch we carry gets one of four dispositions, and the patch table of each wave restates them:

- **upstream**: the fix is in the new pin. Drop the patch, keep its source check as a check on
  upstream's code (0013 is the example).
- **file it**: the fix is general. File it with the upstream (an illumos issue plus a review),
  and keep carrying it until a pin contains it.
- **keep**: solnix-specific and needed. Its header says in one line why upstream would not take it.
- **obsolete**: the reason is gone. Drop it.

The aim is the smallest delta: no patch without a disposition, and no "file it" patch without an
upstream issue within one wave of landing.

### Dispositions at 4a5822399e

| patch | what it does | disposition | target, or why it stays ours |
|---|---|---|---|
| 0001 tscc_pit default pit_is_broken | skip the diagnostic PIT check that hangs EC2 Nitro/KVM boots | file it | illumos-gate. Still needed at the new pin: timestamp.c still runs `tsc_pit_also()` after a non-PIT source wins (13962 added a CPUID source, not a fix). Upstream wants a real fix (detect the dead PIT), not a default flip, so file the bug with our measurements |
| 0002 tzmon ThinkPad HKEY + debounced _HOT/_CRT | ThinkPad thermal alarms act reliably | file it (split) | illumos-gate: the debounce and periodic re-send are general ACPI thermal fixes. The HKEY init is ThinkPad-specific; offer it, keep it if they decline |
| 0003 usbecm usb_pipe_xopen | USB 3 Ethernet adapters pass frames | file it | illumos-gate: the same conversion upstream already did for hid, scsa2usb and ccid |
| 0005 tzmon dGPU power-off | power off a discrete GPU no driver owns | keep | a laptop power policy (on by default, `-B solnix-dgpu-off=0` turns it off) that belongs in a driver, not in tzmon. Revisit when the NVIDIA driver manages the GPU itself |
| 0006 xhci SS warm reset | enumerate a USB 3 device plugged in before boot | file it | illumos-gate (Linux and FreeBSD do the same) |
| 0007 usbecm link state on disconnect | an unplugged adapter reports link down | file it | illumos-gate |
| 0008 xhci re-address after port reset | a replugged device works again | file it | illumos-gate (Linux does the same) |
| 0009 zfs SEEK_HOLE flushes mmap | `cp` stops copying just-written files as zeros | file it (in progress) | illumos-gate, decision `mmap-seek-hole`; the commit is prepared, with the OpenZFS Imported-from lines |
| 0010 opteron_pcbe PerfEvtSel0 probe | stop panic loops on EC2 AMD | file it | illumos-gate: a hypervisor that traps the MSR write is not EC2-only |
| 0011 libld output-relocation order | identical inputs give identical objects | file it | illumos-gate (sgs): reproducible builds help every distribution |
| 0012 poll nested wake | epoll inside epoll wakes its waiter | file it | illumos-gate; master had the same code on 2026-11-03, and there is no tracker issue yet |
| 0013 virtio flush-notify barrier | no lost virtio notify | **upstream: dropped** | illumos 18368 in 433e6bede6. That commit also brings virtio EVENT_IDX (18322) and 18369; vio1 could not take them at the old pin because they need vioif multi-queue (18272, 3a82bea40a), which is also in the new pin |
| ena-default-mtu-1500 | the ena default MTU is 1500, so cold-launch DHCP works | file it | illumos-gate (ena). Used by the AMI builds, not by kernel-nd |
| ena-runtime-mtu | MTU settable at run time | file it | illumos-gate (ena) |
| ena-rx-coldboot | the other cold-boot fix (alternative to ena-default-mtu) | obsolete once ena-default-mtu is upstream | kept for the documented AMI path only |

Fixes of ours that belong in other upstreams:

| fix | where it lives in solnix | upstream |
|---|---|---|
| `atomic_dec_and_lock()` is check-then-decrement, not atomic (drm3, the i915 panic of 2026-11-17) | obsd-compat `include/linux/spinlock.h` patch | OpenBSD (sys/dev/pci/drm/include/linux/spinlock.h) |
| virtio-blk stalls the store copy in 6 of 9 KVM installs (zones2/img6) | fixed by 0013 = illumos 18368 | done upstream; nothing to file. Re-test on the new pin |
| 0009's OpenZFS lineage | 0009 | OpenZFS already has the flush. The illumos ZFS goal (catalog `zfsdiff/openzfs-illumos-union`) is to take OpenZFS code as is |

## 3. The cadence: a standing re-pin wave

- **When:** every 4 weeks, and within a week of any upstream security fix or ZFS data-integrity
  fix. The drift check below says when.
- **To what:** illumos-gate master at the start of the wave. Not a release tag: illumos has none,
  and master is what OmniOS, SmartOS and OpenIndiana build from.
- **As a batched wave:** one pin move per wave, together with every held "next kernel wave" change
  (comment scrubs, seed re-cuts), because a re-pin rebuilds the world anyway (on 2026-11-17, 1663
  of 1699 x86 attrs moved).
- **Each wave ships:**
  1. a patch table (the disposition table above, re-measured with `patch -p1 --fuzz=0` in
     kernel-nd's order, at the old pin as a control and at the new one);
  2. the gate proto and kernel-nd built on an OpenIndiana build host, banked off the account the
     same day (proto tarball plus its sha256 and NAR hash for infra);
  3. the boot test: an EC2 launch of the new image (x86, cold boot, ssh, `uname -v` shows the new
     rev), the KVM install test, and a lixi boot-once with the running BE as the fallback;
  4. the "days behind upstream" number at the start and at the end of the wave, in the report to
     infra.
- **A wave that fails** (a patch no longer applies, a boot test fails) does not hold the pin
  back silently: it reports DRIFT and why, and the next wave starts from that report.

## 4. The drift check

`scripts/upstream-watch.sh -p <pin>` adds a drift line to the weekly digest. It counts, against the
list's first row (illumos-gate master): the commits the pin lacks; the days since the oldest of
them; those touching the ZFS sources (kernel module, libzfs, libzpool, zpool/zfs/zdb/zstream/
zinject; not the test suite); and those whose subject reads as a security fix. It exits 3
(DRIFT) when any count is past its limit:

| limit | flag | default |
|---|---|---|
| days behind | `-D` | 28 |
| ZFS commits behind | `-Z` | 5 |
| security fixes behind | `-S` | 0 |

```
scripts/upstream-watch.sh -o /tmp/upstream-digest.md \
  -p "$(sed -n 's/^, rev ? "\([0-9a-f]*\)".*/\1/p' pkgs/illumos/kernel-nd.nix)"
```

Measured 2026-11-17: pin `ac45d71fc2` gives DRIFT (244 commits, 117 days, ZFS 38, security 7) and
exit 3; pin `4a5822399e` gives OK (0, 0, 0, 0) and exit 0; a rev that isn't on master gives
PIN-UNKNOWN and exit 1. `bash scripts/test-upstream-watch.sh` covers all three with a fixture and no
network.

The security count matches subjects, because illumos marks no commit as a security fix. On this
range it finds 18493, 18495, 18496, 18536, 18601, 18602 and 18637, and misses 18435 ("door_upcall()
leaks request descriptors"). A wave reads the full log, not just the count.

Run it weekly on a build host (not floki) and send the drift line to whoever owns the pin. A DRIFT
result starts the next re-pin wave.
