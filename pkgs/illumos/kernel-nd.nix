# pkgs.solnix.kernelNd -- the NON-DEBUG illumos kernel, built from illumos-gate
# source as its own derivation (NixOS keeps the kernel separate from userland too).
#
# WHY IT EXISTS: gate.nix runs nightly with illumos.sh's NIGHTLY_OPTIONS
# '-FnCDAmprt'; -F means "no non-DEBUG pass", so the proto's kernel is DEBUG.
# Measured on the first disk that reached svc.startd: every boot panics in the
# DEBUG-only so_integrity_check() (sockcommon_subr.c, `#ifdef DEBUG`) via
# so_tpi_fallback. docs/design-make-be.md gotchas #4/#5 already require a
# non-DEBUG kernel, with kernel/, platform/ and usr/kernel all of one DEBUG-ness.
#
# WHAT IT BUILDS: usr/src/tools, then usr/src/uts (intel, then i86pc), in a
# `bldenv +d` (non-DEBUG) environment -- nightly -t's order without the userland.
# Then kmdb from usr/src/cmd/mdb (misc/kmdbmod and the kernel/kmdb dmods), so a
# boot with -k (loader boot_kmdb=YES) loads the debugger; nothing loads it otherwise.
# Every build tool is a store path: gcc 10 (./gcc10-src.nix), the world's illumos make (dmake), ksh93 and the
# illumos commands Makefile.master names, the tree's own bldenv, perl and python3 (onbld's py_compile), and a
# NATIVE_ADJUNCT prefix (the gate proto's headers plus zlib, sqlite and libxml2) for the tools the build compiles
# for itself.  Userland stays the gate proto's; the kernel does not link it.
# The few uts modules that include $(ROOT)/usr/include get the gate proto's
# headers (same source rev; headers do not depend on DEBUG).
# Applied on top of the pinned source: scripts/patches/0001-tscc_pit-default-
# pit_is_broken.patch (gotcha #10; must be a source default, /etc/system is read
# too late), and 0002-tzmon-thinkpad-hkey-enable.patch (ThinkPad HKEY init, and
# _HOT/_CRT acted on after 3 consecutive readings with a clean power-off;
# _TMP == _CRT on a ThinkPad is the EC's critical alarm, never skipped. The patch
# header has the DSDT + live-hardware evidence), and
# 0003-usbecm-usb-pipe-xopen.patch (usbecm opened its data pipes with
# usb_pipe_open(), which USBA refuses on a USB 3 device, so RTL8153 USB-C
# adapters attached but never passed a frame), 0005-tzmon-thinkpad-dgpu-off.patch
# (ON by default, -B solnix-dgpu-off=0 opts out: a ThinkPad NVIDIA dGPU that only a
# generic driver holds -- vgatext, audiohd -- is offlined, put in D3hot and its root
# port's _PR3 power resource turned off, as Linux's D3cold does; idle in D0 it heated
# the X1E to the EC's cutoff), and 0006-xhci-ss-warm-reset.patch (a USB 3 root port
# whose link did not train -- SS.Inactive, Compliance, Cold Attach -- reads as
# connected and gets a warm reset, so a device plugged in before boot enumerates), and
# 0007-usbecm-link-state-on-disconnect.patch (an unplugged usbecm adapter reports link
# DOWN, and UP on reconnect, so IP drops IFF_RUNNING, dhcpagent removes its routes and
# traffic moves to the other interface), and 0008-xhci-readdress-after-port-reset.patch
# (a device hubd re-enumerates on the same port gets Reset Device + Address Device, so
# an adapter unplugged and plugged back in passes traffic again), and
# 0009-zfs-seek-hole-flush-mmap.patch (lseek SEEK_DATA/SEEK_HOLE flushes mmap'd pages first,
# as OpenZFS does; without it a just-mmap-written file reads as one hole and cp copies zeros), and
# 0010-opteron-pcbe-probe-perfevtsel.patch (pcbe.AuthenticAMD refuses to load when a PerfEvtSel0 write traps, so
# cap_util's cu_init never programs counters an AMD hypervisor rejects; EC2 m6a/c6a panic-looped from the 2nd boot), and
# 0012-poll-nested-wake.patch (an event inside an epoll that is itself in an epoll wakes the outer epoll_wait: the
# parent wakeup had no lock or flag the waiter could test, and a nested scan that found the socket's lock busy skipped
# it without re-arming its wakeup, so cosmic-comp slept with a client request unread until the mouse moved;
# scripts/test-poll-nested-wake.sh).
# 0014-blkdev-trim-wait-18615.patch (illumos 18615, upstream review 5273 patch set 2, unchanged: blkdev's DKIOCFREE
# returns before the device has freed, so a later write to the same blocks could be wiped by the late deallocate on nvme
# and vioblk; it now waits for each free, and zio runs a TRIM in the TRIM issue taskq). Drop it once 18615 is upstream.
# 0013-virtio-flush-notify-membar.patch is gone: its fix (illumos 18368) is upstream in 433e6bede6, which this rev
# contains; the source check below still asserts the barrier is there.
# 0015-lx-kernel-support.patch and 0016-lx-brand-modules.patch (the lx brand from illumos-omnios master
# 6c1de855b3, CDDL): 0015 is the generic support (the 24 brand_ops hooks and their genunix call sites, the int80
# syscall entry, drv/inotify, drv/zfd, socketmod/datafilt), 0016 the lx modules, which load only when an
# lx-branded zone boots. Port notes: lx2's PORT.md, kept outside the tree.
# 0021-mmap-hint-stock-choose-addr.patch reverts the one non-lx change 0015 brought along in grow.c (omnios b1f45cd047,
# "3786 mmap doesn't respect address hints"), so a hinted mmap no longer lands at the brk end and breaks node's heap;
# choose_addr() is illumos-gate's (and SmartOS's) again (scripts/test-mmap-hint-brk.sh).
# 0022-tl-lowat-equals-hiwat-pollout.patch sets tl's low water mark to its high water mark, so a writer waiting for
# POLLOUT on a full AF_UNIX stream socket wakes as soon as poll(2) would call it writable; with the gate's 256-byte
# mark a peer that drains once leaves ~9 KB queued in tl and no wakeup comes (scripts/test-afunix-pollout.sh).
# 0023-zfs-putpage-snapshot-no-zil-18802.patch (illumos 18802, review 5347) skips zil_commit() in a sync zfs_putpage()
# on a snapshot, whose z_log is NULL: 0009 made that reachable from lseek(2), and it panicked in zil_commit.
# 0028-segvn-peek-anon-slots.patch and 0029-segvn-setprot-split-large-segment.patch stop a large PROT_NONE
# MAP_NORESERVE reservation (V8's 1.28 TB pointer cage, one per Chromium process) from costing ~3.3 GB of kernel memory:
# segvn's setprot, incore (pmap, /proc map and xmap), sync and swapout walks look at an anon slot before entering it, so
# they no longer allocate the anon_map's 4 KB chunks over pages never faulted (0028), and a partial mprotect of a segment
# over 1 GB splits it instead of giving all of its pages vpages (0029). scripts/test-segvn-reserve.sh.
# 0030-elfexec-pie-brk-above-forbidnullmap.patch starts a PIE's brk heap above the 64 KB security-flags
# forbidnullmap refuses, so a PIE's malloc works under that flag (it got ENOMEM from brk at PAGESIZE);
# scripts/test-forbidnullmap-pie.sh.
# 0026-vmem-create-shift-uts.patch is the kernel half of the libumem series' 0026 (gate.nix takes the whole file):
# vmem_create_common() no longer shifts 1UL by 64 bits.  No behaviour change; every arena's freelist heads are the same.
# 0031-hidparser-push-pop.patch lets hidparser accept a Push or Pop item before a Main item (FIRST(Items) lacked them),
# so hid(4D) no longer refuses Wacom pen descriptors (12 of 39 captured Lenovo ones), and fails a Pop with nothing
# pushed instead of dereferencing NULL.  kernel-src-patched.nix runs scripts/test-hidparser-push-pop.sh on both trees.
# 0032-usbvc-chpoll.patch gives usbvc a poll entry (it had nochpoll: poll(2) and event ports got ENXIO, so no V4L2
# consumer saw a frame), and 0033-usbvc-v4l2-frame-enum.patch adds VIDIOC_ENUM_FRAMESIZES/_FRAMEINTERVALS/TRY_FMT,
# device_caps and frame timestamps to usbvc, with the types in sys/videodev2.h that userland V4L2 software needs
# (PipeWire's spa-v4l2 skips a format whose sizes it cannot enumerate).  scripts/test-usbvc-v4l2.sh.
# 0035-audiohd-alc287-thinkpad-i2s-spk.patch gives audiohd the Realtek ALC287 (the ThinkPad's codec) Linux's init for it:
# no GPIO writes, the EAPD coefficients and EAPD pins, and for ThinkPads whose only speaker pin is 0x17 (Linux's
# ALC287_FIXUP_THINKPAD_I2S_SPK pin quirk) pin 0x14 off and headphone auto-mute through the speaker amp.
# 0036-cpr-s3-resume-x86.patch makes suspend to RAM resume: the wake code calls through the function pointers instead
# of their addresses, masks CR4.PCIDE out of the pre-long-mode CR4, the boot CPU restores XCR0 and PAT, a suspend that
# returns without sleeping gives the other CPUs back their interrupts, a failed suspend or sleep step returns its
# error, and the wake turns ACPI mode (SCI_EN) back on (each seen in a QEMU S3 guest; the patch header has the evidence).
# 0038-usbvc-v4l2-simplify-intervals.patch reports usbvc's 100 ns frame intervals as reduced fractions (333333/10000000
# becomes 1/30, as Linux's uvcvideo reports it) in ENUM_FRAMEINTERVALS, G_PARM and S_PARM: GNOME Snapshot drops a camera
# whose rates all exceed 30/1, and 30.00003 does.  It touches no header, so gate.nix (the proto) does not take it.
# 0039-ksensor-user-read.patch lets a user who is not root read a ksensor(4D) node (ksensor_open() demanded
# PRIV_SYS_DEVICES), so btm and cosmic-monitor show the CPU temperatures for a desktop user; the nodes' 0444 mode is
# data/gate-drivers.txt's.  It touches no header, so gate.nix (the proto) does not take it.  scripts/test-ksensor-user.sh.
# 0041-lx-nvidia-devices.patch lets an lx zone use NVIDIA's devices: lx_ioctl hands any ioctl on an nvidia,
# nvidia_uvm or nvidia_modeset fd to the driver unchanged (the illumos port already takes Linux's ioctl ABI),
# lxd shows their Linux device numbers (195:N, 195:254, 510:N), and /proc/devices names them, so NVIDIA's own
# Linux userspace (nvidia-smi, libcuda, the Vulkan ICD) runs in the zone (lane nvlx1, measured on an A10G).
# 0045-zfs-open-snapshot-osync-18803.patch is illumos 18803 (upstream 1d90b1599e, after our pin): zfs_open() and
# zfs_close() skip zil_async_to_sync() on a snapshot, whose z_log is NULL, so an O_SYNC open of a snapshot file no
# longer panics.  Drop it at the first pin bump that includes 1d90b1599e.
# 0043-nvme-suspend-resume.patch gives nvme DDI_SUSPEND and DDI_RESUME, so cpr can suspend to RAM with an NVMe disk.
# cpr on x86 does not sync file systems and stops kernel threads only after the devices, so ZFS I/O can arrive during
# the suspend: nvme holds it on a per-queue list and sends it after resume, instead of failing it into the pool.
# Suspend drains (30 s), deletes the I/O queues, shuts the drive down normally and disables the MSI-X vectors (their
# table is in BAR space); resume resets and re-enables the controller with the same queues and features.  It touches
# no shipped header, so gate.nix (the proto) does not take it.
# 0044-xhci-suspend-resume.patch gives xhci DDI_SUSPEND and DDI_RESUME, so cpr can suspend to RAM with an xHCI
# controller.  Suspend lets hubd suspend the root hub (it closes every pipe below it), halts the controller and
# disables its interrupts.  Resume resets and rebuilds the controller as attach does, gives each known device a fresh
# slot, and lets hubd's resume reset the ports and address the devices again.  It changes xhci.h, a driver-private
# header the proto doesn't ship, so gate.nix (the proto) does not take it.
# 0046-xhci-zero-length-short-transfer.patch completes a bulk, interrupt or control IN transfer that the device
# ends with a zero-length packet with 0 bytes: xhci kept "short" as "bytes moved != 0", so a ZLP copied out the
# whole request buffer (a Goodix fingerprint reader got 2048 bytes it never sent).  0047-ugen-bulk-in-zero-
# byte-resid.patch makes ugen's read(2) report such a completion as 0 bytes.  xhci_transfer_t is private to xhci,
# so gate.nix (the proto) does not take them.
# 0048-axf-rx-bound-packet-len.patch stops the axf USB-ethernet driver (ASIX AX88772B, over usbgem) from panicking
# on a received frame: axf_rx_make_packet() trusted the per-packet length in the bulk-in frame's 4-byte header
# (validated only as the complement of its checksum) without bounding it against the bytes the transfer delivered,
# so a short or malformed frame wrapped the unsigned rest subtraction and walked b_rptr off the end of the message
# (a kernel page fault in usbgem_bulkin_cb's callback taskq, which took down lixi).  The patch bounds the length
# against rest and drops the frame (errrcv/frame_too_long) as the sibling usbgem drivers do.  axf is a driver, not
# in the proto, so gate.nix does not take it.  kernel-src-patched.nix runs scripts/test-axf-rx-bound.sh on both
# trees: the patched axf drops a runt/short/oversized frame, the bare tree faults on the oversized one.
#
# 0049-acpidev-enumerate-usbc-ucsi.patch makes the ACPI enumerator create a device-tree node for the USB Type-C /
# UCSI connector-system device \_SB.UBTC (_HID USBC000, _CID PNP0CA0).  acpidev only creates a devinfo node for an
# ACPI DEVICE object when a class driver's filter returns CREATE/DEFAULT, and the four that do (container, cpu,
# memory, pci) do not match USBC000; the generic device class fell through to its catch-all SCAN rule, which scans
# children but creates no node, so prtconf showed no node and the ucsi driver (src/ports/ucsi) bound nothing.  The
# patch adds one _HID/_CID-matched DEFAULT rule to acpidev_device_filters[] (named 'usbc'); the node's compatible
# list leads with the bare USBC000/PNP0CA0 strings, which ucsiAliases binds.  It touches uts source and the private
# uts header sys/acpidev.h (not in the proto), so gate.nix does not take it.
#
# 0050-xhci-retry-periodic-endpoint-stop.patch fixes the Goodix fingerprint reader (27c6:6594) reading unreliably at
# the greetd greeter.  fprintd stops polling the reader's interrupt IN endpoint after each read, which issues a Stop
# Endpoint command; a Stop Endpoint on a periodic endpoint can answer with a Context State Error while the endpoint
# context still reads Running, because the controller posts the completion event before it writes the EP State field
# back to memory (xHCI 1.2 / 6.2.3).  xhci_endpoint_quiesce() read the state once and bailed on Running ("ended up in
# unexpected state"), returning failure without moving the ring's dequeue pointer, so the next read failed.  The patch
# re-syncs and re-issues the stop a bounded number of times when it lands on Running; the write-back lands or the ring
# stops for real.  It touches only xhci_endpoint.c (driver source, not in the proto), so gate.nix does not take it.
#
# 0051-streams-lpe-18648-cve-2026-114586.patch and 0052-nsmb-locking-18019-cve-2026-16344.patch are illumos 18648
# (upstream 28de474d7f: a local privilege escalation through STREAMS) and 18019 (0be5c8e9d4: locking in the SMB
# client's driver), both after our pin and carried unchanged so the fixes do not wait for a re-pin.  They change timod.c,
# streamio.c and nsmb's own sources and private header, none of it in the proto, so gate.nix does not take them.
#
# 0053-lx-proc-count-threads.patch makes lx's /proc/<pid>/task and /proc/<pid>/status count ordinary threads: the test meant
# to skip aio worker threads skipped every other one.  Chromium's renderers read that count and die on it.  It changes
# lx_proc only, a kernel module outside the proto, so gate.nix does not take it.
#
# OUTPUT: kernel/, platform/i86pc/{kernel,amd64}/, usr/kernel/ from the
# non-DEBUG build, plus boot/ (loader, forth, fonts, bootadm's two scripts) from
# the gate proto, so this has the same shape as the proto subset slices.nix's
# kernel slice takes.

{ gate                    # the gate proto (headers + boot/)
, rev ? "4a5822399e3fef44493aeafd9551614e8530b2e8"
, srcHash ? "1iiixk6ycn4g1q4vxkni5lc2lwf05v5ylb29sngnmidqd9sg39h7"  # nix-prefetch-url --unpack
, tarHash ? "a747ba208318cdb5c9a732118489e9924864abe318a7c5e4b8879f43c60332e2" # sha256 of the .tar.gz
, sourceDateEpoch ? 1794860723  # the rev's committer time (git show -s --format=%ct): bump it with rev
, patches ? [ ../../scripts/patches/0001-tscc_pit-default-pit_is_broken.patch
              ../../scripts/patches/0002-tzmon-thinkpad-hkey-enable.patch
              ../../scripts/patches/0003-usbecm-usb-pipe-xopen.patch
              ../../scripts/patches/0005-tzmon-thinkpad-dgpu-off.patch
              ../../scripts/patches/0006-xhci-ss-warm-reset.patch
              ../../scripts/patches/0007-usbecm-link-state-on-disconnect.patch
              ../../scripts/patches/0008-xhci-readdress-after-port-reset.patch
              ../../scripts/patches/0009-zfs-seek-hole-flush-mmap.patch
              ../../scripts/patches/0010-opteron-pcbe-probe-perfevtsel.patch
              ../../scripts/patches/0012-poll-nested-wake.patch
              ../../scripts/patches/0014-blkdev-trim-wait-18615.patch
              ../../scripts/patches/0015-lx-kernel-support.patch
              ../../scripts/patches/0016-lx-brand-modules.patch
              ../../scripts/patches/0021-mmap-hint-stock-choose-addr.patch
              ../../scripts/patches/0022-tl-lowat-equals-hiwat-pollout.patch
              ../../scripts/patches/0023-zfs-putpage-snapshot-no-zil-18802.patch
              ../../scripts/patches/0028-segvn-peek-anon-slots.patch
              ../../scripts/patches/0029-segvn-setprot-split-large-segment.patch
              ../../scripts/patches/0030-elfexec-pie-brk-above-forbidnullmap.patch
              ../../scripts/patches/0026-vmem-create-shift-uts.patch
              ../../scripts/patches/0031-hidparser-push-pop.patch
              ../../scripts/patches/0032-usbvc-chpoll.patch
              ../../scripts/patches/0033-usbvc-v4l2-frame-enum.patch
              ../../scripts/patches/0035-audiohd-alc287-thinkpad-i2s-spk.patch
              ../../scripts/patches/0036-cpr-s3-resume-x86.patch
              ../../scripts/patches/0038-usbvc-v4l2-simplify-intervals.patch
              ../../scripts/patches/0039-ksensor-user-read.patch
              ../../scripts/patches/0041-lx-nvidia-devices.patch
              ../../scripts/patches/0045-zfs-open-snapshot-osync-18803.patch
              ../../scripts/patches/0043-nvme-suspend-resume.patch
              ../../scripts/patches/0044-xhci-suspend-resume.patch
              ../../scripts/patches/0046-xhci-zero-length-short-transfer.patch
              ../../scripts/patches/0047-ugen-bulk-in-zero-byte-resid.patch
              ../../scripts/patches/0048-axf-rx-bound-packet-len.patch
              ../../scripts/patches/0049-acpidev-enumerate-usbc-ucsi.patch
              ../../scripts/patches/0050-xhci-retry-periodic-endpoint-stop.patch
              ../../scripts/patches/0051-streams-lpe-18648-cve-2026-114586.patch
              ../../scripts/patches/0052-nsmb-locking-18019-cve-2026-16344.patch
              ../../scripts/patches/0053-lx-proc-count-threads.patch ]
, tools                 # store bin dirs: the builder's PATH, and the source fetch's (fetch-tarball.nix)
, extraPatches ? [ ]     # applied after patches; kernelNdSof adds 0018 here
, gcc10                 # gcc 10.5.0 (./gcc10-src.nix): illumos-gate's GNUC_ROOT, for the kernel and the native tools
, world                 # the gate userland: dmake, ksh93, and the illumos commands Makefile.master names
, bash                  # the builder, and the shell bldenv runs uts.sh with
, perl                  # Makefile.master's PERL (the crypto .pl -> .S steps) and the tree's perl scripts
, python3               # Makefile.master's PYTHON3: onbld's py_compile step
, nativeAdjunct         # zlib + sqlite + libxml2 (include/, lib/ 32-bit, lib/amd64): the native tools' libraries
, trousersSrc           # TrouSerS 0.3.15's source: the tss/ headers tpm(4D) includes (illumos-gate's ADJUNCT_PROTO)
, perlVersion ? "5.42"
, perlVariant ? "-thread-multi"
, buildRoot ? "/var/tmp"
}:

let
  # The kernel's build identity in `uname -v`: solnix-<gate rev, 12 hex>-<patch set, 8 hex>.  The patch-set part is the
  # first 8 hex digits of the sha256 of the patch files' contents, concatenated in apply order, so it changes when the
  # kernel's source does and with nothing else (a build tool or the gate proto moves the drv, not this).  Without it a
  # 4a5822399e kernel without the lx patches printed the same string as one with them, though they answer
  # sysconf(_SC_SIGRT_MAX) differently (docs/repro-exception-categories.md).  The gate proto keeps solnix-<rev12>
  # (gate.nix): its userland answers no kernel probe, and changing it would move the whole world.
  patchSetId = builtins.substring 0 8
    (builtins.hashString "sha256" (builtins.concatStringsSep "" (map builtins.readFile (patches ++ extraPatches))));
  kernelVersion = "solnix-${builtins.substring 0 12 rev}-${patchSetId}";
  # kernelNdSof's extra check that 0018 applied; empty (no drv change) without it.
  sofCheck = if extraPatches == [ ] then "" else "\n" + ''
    grep -q '^	(void) audiohd_sof_attach(statep);' usr/src/uts/common/io/audio/drv/audiohd/audiohd.c \
      && grep -q '^AUDIOHD_OBJS +=	audiohd.o audiohd_sof.o sof_tplg.o sof_ipc3.o' usr/src/uts/common/Makefile.files \
      || { echo "FATAL: audiohd DSP path (0018) not applied" >&2; exit 1; }'';
in
derivation {
  name = "illumos-kernel-nd"; pname = "illumos-kernel-nd";
  system = "x86_64-solaris";
  builder = "${bash}/bin/bash";
  PATH = tools;
  src = import ./fetch-tarball.nix {
    url = "https://github.com/illumos/illumos-gate/archive/${rev}.tar.gz";
    sha256 = tarHash; narHash = srcHash; inherit tools;
  };
  inherit gate rev world bash perl python3 nativeAdjunct trousersSrc perlVersion perlVariant buildRoot kernelVersion;
  gcc = gcc10;
  # The build's clock, from the source pin as nixpkgs does it (SOURCE_DATE_EPOCH = the newest mtime in the source,
  # and every entry of GitHub's tarball carries the commit's committer time).  bldenv fills RELEASE_DATE, which the
  # .comment of every module names ("@(#)illumos <VERSION> <RELEASE_DATE>"), from `date +"%B %Y"` when the env file
  # leaves it unset, so without this a kernel built in December differs from the same kernel built in November.
  # illumos.sh leaves RELEASE_DATE to the distribution's env file; solnix.sh sets it from this.
  SOURCE_DATE_EPOCH = sourceDateEpoch;
  # 0017 is userland (gate.nix), but its cmd/mdb ipc.c hunk follows 0015's kshmid_t change, and the kmdb dmods built
  # here compile that file.
  lxUserland = ../../scripts/patches/0017-lx-userland.patch;
  patches = builtins.concatStringsSep " " (map (p: "${p}") (patches ++ extraPatches));

  args = [ "-c" ''
    set -eu
    export LOGNAME=root USER=root SHELL=$bash/bin/bash PYTHONDONTWRITEBYTECODE=1
    for t in $world/usr/bin/dmake $world/usr/bin/ksh93 $gcc/bin/gcc $gcc/bin/cpp $perl/bin/perl $python3/bin/python3; do
      [ -x "$t" ] || { echo "FATAL: missing build tool $t" >&2; exit 1; }
    done

    # Fixed path: build paths land in CTF/DWARF, a random one breaks reproducibility.
    WORK="$buildRoot/solnix-kernel-nd-build"; GATE="$WORK/illumos-gate"
    [ -e "$WORK/.lock" ] && { echo "FATAL: $WORK/.lock exists (another build?)" >&2; exit 1; }
    [ -d "$WORK" ] && find "$WORK" -mindepth 1 -delete
    mkdir -p "$GATE" "$WORK/home"; : > "$WORK/.lock"
    export HOME="$WORK/home"
    cp -a "$src/." "$GATE/"; chmod -R u+w "$GATE"; cd "$GATE"
    for p in $patches; do echo "=== patch $p"; patch -p1 --fuzz=0 < "$p"; done
    echo "=== patch $lxUserland (cmd/mdb/common/modules/ipc/ipc.c only)"
    awk '/^diff --git/ { keep = ($3 == "a/usr/src/cmd/mdb/common/modules/ipc/ipc.c") } keep' "$lxUserland" \
      | patch -p1 --fuzz=0
    grep -q 'shmid->shm_opts & SHM_PROT_MASK' usr/src/cmd/mdb/common/modules/ipc/ipc.c \
      || { echo "FATAL: 0017's ipc dmod hunk not applied" >&2; exit 1; }
    grep -q '^int pit_is_broken = 1;' usr/src/uts/i86pc/os/tscc_pit.c \
      || { echo "FATAL: pit_is_broken default not applied" >&2; exit 1; }
    grep -q '^	tzmon_hkey_enable();' usr/src/uts/i86pc/io/tzmon/tzmon.c \
      || { echo "FATAL: tzmon ThinkPad HKEY patch not applied" >&2; exit 1; }
    # tzmon must act on _CRT (debounced), never skip it: the X1E's "_TMP == _CRT"
    # is the EC's critical alarm, and skipping it left the hardware cutoff to act.
    # ... and act ONCE per episode: re-sending SIGPWR on every 2 s re-poll flooded
    # the console through a 61 s shutdown (measured under KVM).
    # ... and RE-SEND it every TZ_RESEND_PERIOD while the episode lasts: init drops a
    # SIGPWR that arrives before svc.startd reports a run level, so acting only once
    # left an early-boot alarm unanswered at 128 C (measured under KVM).
    grep -q '(hrtime_t)TZ_RESEND_PERIOD \* NANOSEC' usr/src/uts/i86pc/io/tzmon/tzmon.c \
      && grep -q '^#define	TZ_RESEND_PERIOD	30' usr/src/uts/i86pc/io/tzmon/tzmon.h \
      || { echo "FATAL: tzmon debounced _HOT/_CRT with periodic re-send not applied" >&2; exit 1; }
    if grep -q '&& !tzp->acted' usr/src/uts/i86pc/io/tzmon/tzmon.c; then
      echo "FATAL: tzmon still acts only once (an early-boot SIGPWR is dropped by init)" >&2; exit 1; fi
    if grep -qE 'crt_sentinel|NOT shutting down' usr/src/uts/i86pc/io/tzmon/tzmon.c; then
      echo "FATAL: tzmon still skips a _CRT reading" >&2; exit 1; fi
    # the diagnosis-only output is gone: the EC sensor dump on every over-limit line,
    # the zone kstat that carried the EC fields, and the dGPU "nothing done" notes.
    if grep -qE 'EC TMP0-7|TSL0-3|kstat_create\("tzmon"|ec_gput|nothing done' usr/src/uts/i86pc/io/tzmon/tzmon.c; then
      echo "FATAL: tzmon still has the thermal-diagnosis output (EC dump, zone kstat, dGPU skip notes)" >&2; exit 1; fi
    grep -q '"!tzmon: solnix-dgpu-off: %s: %d function(s) at "' usr/src/uts/i86pc/io/tzmon/tzmon.c \
      && grep -q '"!tzmon: Thermal zone (%s) back to "' usr/src/uts/i86pc/io/tzmon/tzmon.c \
      || { echo "FATAL: tzmon dGPU-off / back-to notes are not log-only" >&2; exit 1; }
    grep -q '^	tzmon_dgpu_off(dip);' usr/src/uts/i86pc/io/tzmon/tzmon.c \
      || { echo "FATAL: tzmon dGPU power-off patch not applied" >&2; exit 1; }
    # ... ON by default (unset = on, "0" opts out), and allowed to detach the generic
    # drivers that bind a driverless dGPU; the opt-in-only version did neither.
    T=usr/src/uts/i86pc/io/tzmon/tzmon.c
    grep -q '"solnix-dgpu-off", -1);' $T && grep -q 'v = (strcmp(s, "0") != 0);' $T \
      && grep -q '{ "vgatext", "audiohd", NULL }' $T && grep -q 'TZMON_DGPU_VENDOR	0x10de' $T \
      || { echo "FATAL: tzmon dGPU power-off is not default-on / generic-driver aware" >&2; exit 1; }
    if grep -q 'opt-in with -B solnix-dgpu-off=1' $T; then
      echo "FATAL: tzmon dGPU power-off is still opt-in only" >&2; exit 1; fi
    X=usr/src/uts/common/io/usb/hcd/xhci/xhci_hub.c
    grep -q '^uint_t xhci_ss_warm_reset = 1;' $X && grep -q 'reg |= XHCI_PS_WPR;' $X \
      && grep -q 'xhci_port_needs_warm_reset(xhcip, port, raw))' $X \
      || { echo "FATAL: xhci USB 3 warm-reset patch not applied" >&2; exit 1; }
    E=usr/src/uts/common/io/usb/clients/usbecm/usbecm.c
    if ! grep -q 'usb_pipe_xopen(ecmp->ecm_dip, &in_xdesc' $E || grep -q 'usb_pipe_open(ecmp->ecm_dip' $E; then
      echo "FATAL: usbecm usb_pipe_xopen patch not applied" >&2; exit 1; fi
    grep -q 'usbecm_link_down(ecmp);' $E && grep -q 'usbecm_link_up(ecmp);' $E \
      || { echo "FATAL: usbecm link-state-on-disconnect patch not applied" >&2; exit 1; }
    grep -q 'xhci_command_reset_device(xhcip,' usr/src/uts/common/io/usb/hcd/xhci/xhci_usba.c \
      || { echo "FATAL: xhci re-address-after-port-reset patch not applied" >&2; exit 1; }
    grep -q "so flush them before dmu_offset_next() looks at the dnode" usr/src/uts/common/fs/zfs/zfs_vnops.c \
      || { echo "FATAL: zfs SEEK_HOLE mmap-flush patch (0009) not applied" >&2; exit 1; }
    grep -q "if (zfsvfs->z_log != NULL && ((flags & B_ASYNC) == 0 ||" usr/src/uts/common/fs/zfs/zfs_vnops.c \
      || { echo "FATAL: zfs_putpage snapshot ZIL patch (0023) not applied" >&2; exit 1; }
    [ "$(grep -c '!zfsvfs->z_issnap && (flag & (FSYNC | FDSYNC))' usr/src/uts/common/fs/zfs/zfs_vnops.c)" = 2 ] \
      || { echo "FATAL: zfs_open snapshot O_SYNC patch (0045) not applied" >&2; exit 1; }
    [ "$(grep -c 'xt->xt_is_short = B_TRUE;' usr/src/uts/common/io/usb/hcd/xhci/xhci_endpoint.c)" = 2 ] \
      && grep -q 'if (xt->xt_is_short)' usr/src/uts/common/io/usb/hcd/xhci/xhci_polled.c \
      || { echo "FATAL: xhci zero-length short transfer patch (0046) not applied" >&2; exit 1; }
    awk '/epp->ep_bp->b_un.b_addr, len\);/ { getline; if ($0 ~ /^[ \t]*}$/) ok++ } END { exit !ok }' \
      usr/src/uts/common/io/usb/usba/usba_ugen.c \
      || { echo "FATAL: ugen bulk IN 0-byte b_resid patch (0047) not applied" >&2; exit 1; }
    grep -q 'if (rest < (uintptr_t)PKT_HEADER_SIZE + len + (len & 1)) {' \
      usr/src/uts/common/io/axf/axf_usbgem.c \
      || { echo "FATAL: axf RX packet-length bound patch (0048) not applied" >&2; exit 1; }
    [ "$(grep -c 'if (!tim_unitdata_req_valid(mp)) {' usr/src/uts/common/io/timod.c)" = 2 ] \
      && grep -q 'ctllen < (int)sizeof (t_uscalar_t) ||' usr/src/uts/common/os/streamio.c \
      || { echo "FATAL: STREAMS CVE-2026-114586 patch (0051) not applied" >&2; exit 1; }
    grep -q '^ \* Driver open/close entry points use dev_lck to serialize access$' \
      usr/src/uts/common/fs/smbclnt/netsmb/smb_conn.h \
      || { echo "FATAL: nsmb locking CVE-2026-16344 patch (0052) not applied" >&2; exit 1; }
    grep -q '((t->t_proc_flag & TP_KTHREAD) == 0 ||' usr/src/uts/common/brand/lx/procfs/lx_prvnops.c \
      || { echo "FATAL: lx /proc thread count patch (0053) not applied" >&2; exit 1; }
    grep -q 'VMEM_FREELISTS) ? 1UL << i : 0;' usr/src/uts/common/os/vmem.c \
      || { echo "FATAL: vmem_create shift patch (0026, uts) not applied" >&2; exit 1; }
    grep -q '^#define		TL_LOWAT	TL_HIWAT	' usr/src/uts/common/io/tl.c \
      || { echo "FATAL: tl low-water POLLOUT patch (0022) not applied" >&2; exit 1; }
    # segvn peeks at an anon slot before entering it in its four page walks (0028), and splits a large segment for a
    # partial setprot (0029). Bare 4a5822399e fails both.
    SV=usr/src/uts/common/vm/seg_vn.c
    [ "$(grep -c 'Peek first' $SV)" = 3 ] && grep -q '^				anon_idx++;$' $SV \
      || { echo "FATAL: segvn anon-slot peek patch (0028) not applied" >&2; exit 1; }
    grep -q '^size_t	segvn_setprot_split_size = 1UL << 30;' $SV && grep -q '^			nseg = segvn_split_seg(seg, lo);' $SV \
      || { echo "FATAL: segvn setprot split patch (0029) not applied" >&2; exit 1; }
    grep -q '^				bigwad->exenv.ex_brkbase = lowbrk;' usr/src/uts/common/exec/elf/elf.c \
      || { echo "FATAL: PIE brk above forbidnullmap patch (0030) not applied" >&2; exit 1; }
    V=usr/src/uts/common/io/usb/clients/video/usbvc
    grep -q '^	usbvc_chpoll,		/\* poll \*/' $V/usbvc.c \
      || { echo "FATAL: usbvc chpoll patch (0032) not applied" >&2; exit 1; }
    grep -q '^usbvc_v4l2_enum_framesizes(' $V/usbvc_v4l2.c && grep -q 'VIDIOC_ENUM_FRAMESIZES' usr/src/uts/common/sys/videodev2.h \
      || { echo "FATAL: usbvc V4L2 frame enumeration patch (0033) not applied" >&2; exit 1; }
    grep -q '"Realtek ALC287", (NO_GPIO)' usr/src/uts/common/io/audio/drv/audiohd/audiohd.c \
      || { echo "FATAL: audiohd ALC287 patch (0035) not applied" >&2; exit 1; }
    grep -q '^usbvc_simplify_fraction(' $V/usbvc_v4l2.c \
      || { echo "FATAL: usbvc reduced frame interval patch (0038) not applied" >&2; exit 1; }
    grep -q '^	if (crgetzoneid(credp) != GLOBAL_ZONEID) {$' usr/src/uts/common/io/ksensor/ksensor_drv.c \
      || { echo "FATAL: ksensor user read patch (0039) not applied" >&2; exit 1; }
    grep -q '^lx_ioctl_is_nvidia(file_t \*fp)' usr/src/uts/common/brand/lx/syscall/lx_ioctl.c \
      && grep -q 'lxd_nvidia_devt_translator },' usr/src/uts/common/brand/lx/devfs/lxd_vfsops.c \
      || { echo "FATAL: lx NVIDIA devices patch (0041) not applied" >&2; exit 1; }
    grep -q '^nvme_suspend(nvme_t \*nvme)$' usr/src/uts/common/io/nvme/nvme.c \
      && grep -q 'list_insert_tail(&qp->nq_held, cmd);' usr/src/uts/common/io/nvme/nvme.c \
      || { echo "FATAL: nvme suspend/resume patch (0043) not applied" >&2; exit 1; }
    grep -q '^xhci_suspend(xhci_t \*xhcip)$' usr/src/uts/common/io/usb/hcd/xhci/xhci.c \
      && grep -q '^xhci_hcd_reslot(xhci_t \*xhcip)$' usr/src/uts/common/io/usb/hcd/xhci/xhci_usba.c \
      || { echo "FATAL: xhci suspend/resume patch (0044) not applied" >&2; exit 1; }
    grep -q 'wrmsr(opd.opd_pesf(0), 0x1300c0ULL);' usr/src/uts/intel/pcbe/opteron_pcbe.c \
      && grep -q '^#include <sys/ontrap.h>' usr/src/uts/intel/pcbe/opteron_pcbe.c \
      || { echo "FATAL: opteron_pcbe PerfEvtSel0 probe patch not applied" >&2; exit 1; }
    # the parent of a nested epoll is woken through pcache_wake() and DP_POLL sleeps on pc_wake_lock (0012)
    grep -q 'pcache_wake(pl->pcl_parent_pc);' usr/src/uts/common/syscall/poll.c \
      && grep -q '&pcp->pc_wake_lock, deadline);' usr/src/uts/common/io/devpoll.c \
      || { echo "FATAL: poll nested-wake patch not applied" >&2; exit 1; }
    # ... and a nested scan that finds a resource's lock busy reports it pending, never skips it (0012, change 2)
    grep -q 'ps_flags |= POLLSTATE_ULBUSY;' usr/src/uts/common/syscall/poll.c \
      && grep -q 'POLLSTATE_ULBUSY;' usr/src/uts/common/io/devpoll.c \
      || { echo "FATAL: poll nested-wake busy-lock change not applied" >&2; exit 1; }
    if grep -q 'cv_broadcast(&pl->pcl_parent_pc->pc_cv);' usr/src/uts/common/syscall/poll.c; then
      echo "FATAL: pcache_wake_parents still does a bare cv_broadcast" >&2; exit 1; fi
    # virtio_queue_flush_locked has a store-load barrier before it reads the device's NO_NOTIFY flag (upstream illumos 18368)
    grep -B12 'viq->viq_dma_device->vqde_flags &' usr/src/uts/common/io/virtio/virtio_main.c | grep -q '^	membar_enter();' \
      || { echo "FATAL: virtio flush-notify barrier (illumos 18368) missing at this rev" >&2; exit 1; }
    # blkdev's DKIOCFREE waits for each free (no async bd_free_space_done, no BD_XFER_POLL), bd_xfer_alloc clears
    # i_flags, and zio sends a TRIM to the TRIM issue taskq (0014, illumos 18615). Bare 4a5822399e fails all three.
    BD=usr/src/uts/common/io/blkdev/blkdev.c
    if ! grep -q '^	xi->i_flags = 0;' $BD || grep -qE 'bd_free_space_done|xi->i_flags \|= BD_XFER_POLL;' $BD; then
      echo "FATAL: blkdev DKIOCFREE wait patch (0014, illumos 18615) not applied" >&2; exit 1; fi
    grep -q '!zio_taskq_thread_member(zio->io_spa, ZIO_TYPE_TRIM,' usr/src/uts/common/fs/zfs/zio.c \
      || { echo "FATAL: zio TRIM issue-taskq dispatch (0014, illumos 18615) not applied" >&2; exit 1; }
    # the lx brand: brand_ops has the fork hooks and trap() calls b_pagefault (0015), the int80 entry exists,
    # and the lx modules are in the build (0016). Bare 4a5822399e + 0001..0014 fails all four.
    grep -q '(\*b_pagefault)(' usr/src/uts/common/sys/brand.h \
      && grep -q 'BROP(p)->b_pagefault(p, lwp, addr, fault_type, rw) == 0' usr/src/uts/i86pc/os/trap.c \
      || { echo "FATAL: lx brand_ops hooks (0015) not applied" >&2; exit 1; }
    grep -q '^	ENTRY_NP(brand_sys_int80)' usr/src/uts/i86pc/ml/syscall_asm_amd64.S \
      || { echo "FATAL: lx int80 syscall entry (0015) not applied" >&2; exit 1; }
    grep -q '^BRAND_KMODS	+= sn1_brand s10_brand lx_brand' usr/src/uts/intel/Makefile.intel \
      && [ -f usr/src/uts/common/brand/lx/os/lx_brand.c ] \
      || { echo "FATAL: lx brand modules (0016) not applied" >&2; exit 1; }${sofCheck}

    # env file: the gate.nix edits, plus no smatch (its binary lives in the
    # workspace tools proto, which +t does not build).
    cp usr/src/tools/env/illumos.sh solnix.sh
    sed -i '/^export SHADOW_CCS=gcc14/d; /^export SHADOW_CCCS=gcc14/d; /^export ON_CLOSED_BINS=/d' solnix.sh
    sed -i "s,^export CODEMGR_WS=.*,export CODEMGR_WS=\"$GATE\"," solnix.sh
    RELEASE_DATE=$(LC_ALL=C date -u -d "@$SOURCE_DATE_EPOCH" +'%B %Y')
    {
      # no t: bldenv re-reads NIGHTLY_OPTIONS after `+t` and a `t` there would
      # point CTFCONVERT/CTFMERGE at the (unbuilt) workspace tools proto.
      echo "export NIGHTLY_OPTIONS='-nCAmpr'"
      echo 'export SHADOW_CCS= SHADOW_CCCS= ENABLE_SMATCH='
      echo 'unset ON_CLOSED_BINS'
      echo "export PERL_VERSION=$perlVersion PERL_VARIANT=$perlVariant"
      echo "export STAFFER=$LOGNAME MAILTO=$LOGNAME"
      echo "export VERSION=$kernelVersion"
      echo "export RELEASE_DATE='$RELEASE_DATE'"
      echo "export GNUC_ROOT=$gcc"
      # illumos.sh expanded these from its own GNUC_ROOT (/usr/gcc/10) above this line
      echo "export PRIMARY_CC=gcc10,$gcc/bin/gcc,gnu PRIMARY_CCC=gcc10,$gcc/bin/g++,gnu"
      # no -k: the first error fails the build instead of scrolling past
      echo 'export MAKEFLAGS=e'
      echo "export DMAKE_MAX_JOBS=''${NIX_BUILD_CORES:-4}"
      echo "export NATIVE_ADJUNCT=$WORK/adjunct ADJUNCT_PROTO=$WORK/adjunct-proto"
      echo "export PERL=$perl/bin/perl PYTHON3=$python3/bin/python3 TOOLS_PYTHON=$python3/bin/python3"
      echo "export PYTHON3_VERSION=$(echo $python3/lib/python3.* | sed 's,.*/python,,')"
      echo "export PYTHON3_PKGVERS=-$(echo $python3/lib/python3.* | sed 's,.*/python,,; s,[.],,')"
      # Makefile.master runs Solaris cpp as a traditional preprocessor (audioemu10k's DSP code, kmdb's mapfile); gcc 10's
      # traditional mode gives the same output for both (kstore2 cpptest2.sh).
      echo "export CPP='$gcc/bin/cpp -traditional-cpp -x c' BUILD_CPP='$gcc/bin/cpp -traditional-cpp -x c'"
      echo "export NATIVEBUILD_CPP='$gcc/bin/cpp -traditional-cpp -x c'"
      # rpcgen runs <dir>/cpp, by default Solaris cpp (cmd/rpcgen/rpc_main.c SUNOS_CPP)
      echo "export RPCGEN='$GATE/usr/src/tools/proto/root_i386-nd/opt/onbld/bin/i386/rpcgen -Y $WORK/cppbin'"
      # every other host program Makefile.master names (NAME= <host usr/bin or usr/sbin>/<p> <args>) is the world's copy
      sed -nE 's,^([A-Z0-9_]+)=[[:space:]]+[/]usr[/](s?bin)[/]([a-z0-9]+)(.*)$,\1 \2 \3\4,p' usr/src/Makefile.master |
        while read -r n d p a; do
          [ -x "$world/usr/$d/$p" ] && echo "export $n='$world/usr/$d/$p$(echo "''${a:+ $a}" | sed 's/[[:space:]]*$//')'"
        done
    } >> solnix.sh
    # illumos.sh asks the host's prtconf for the memory size (for DMAKE_MAX_JOBS, which is set above instead)
    sed -i "s,[/]usr[/]sbin[/]prtconf,$world/usr/sbin/prtconf," solnix.sh
    # bldenv, from the tree, with the world's dirs where it names the host's (its build PATH: onbld, then usr/ccs/bin,
    # usr/bin, usr/sbin; the tools proto goes in front later), the world's newtask, and no host nightly.conf.  perl and
    # python3 follow: a few recipes run them by name (libconv's report_bufsize.h runs perl), as a host's usr/bin has them.
    BP="$world/usr/ccs/bin:$world/usr/bin:$world/usr/sbin:$world/bin:$world/sbin:$perl/bin:$python3/bin"
    # (nawk: no slash inside a bracket expression, so the host paths are matched as split strings)
    awk -v bp="$BP" -v nt="$world/usr/bin/newtask" -v h=/usr -v o=/opt -v e=/etc '
      index($0, "PA" "TH=\"" o "/onbld/bin:") == 1 { print "PATH" "=\"" bp "\""; n++; next }
      index($0, h "/bin/newtask ") == 1 { sub(/^[^ ]*/, nt); n++ }
      $0 == "if [[ -f " e "/nightly.conf ]]; then" { print "if false; then"; n++; next }
      { print } END { exit n != 3 }' usr/src/tools/scripts/bldenv > "$WORK/bldenv" \
      || { echo "FATAL: bldenv's PATH, newtask or nightly.conf line not replaced" >&2; exit 1; }
    # The tree's perl scripts that the build runs directly (genoffsets, ao_gendisp, sbdgenerr) name a host perl in
    # their #! line; they get the store's, as nixpkgs' patchShebangs does.
    for f in $(grep -rlE '^#! *[/](usr[/])?(perl5[/])?bin[/]perl( |$)' usr/src/tools usr/src/uts usr/src/cmd/sgs); do
      sed -i -E "1s,^#! *[/](usr[/])?(perl5[/])?bin[/]perl,#!$perl/bin/perl," "$f"
    done
    head -1 usr/src/tools/scripts/genoffsets.pl | grep -qx "#!$perl/bin/perl" \
      || { echo "FATAL: genoffsets.pl's #! line not replaced" >&2; exit 1; }
    # the two Makefiles that run their recipes with ksh93, and kmdb's terminal-table generator, which sets its own PATH
    # (tput and nawk; tput reads the terminfo the build copies in below through TERMINFO)
    sed -i "s,^SHELL=[[:space:]]*[/]usr[/]bin[/]ksh93\$,SHELL= $world/usr/bin/ksh93," \
      usr/src/tools/scripts/Makefile usr/src/cmd/mdb/Makefile.module
    T=usr/src/cmd/mdb/tools/scripts/tigen.sh
    awk -v d="$world/usr/bin" -v h=/usr '$0 == "PA" "TH=" h "/bin; export PATH" { print "PATH" "=" d "; export PATH"; n++; next }
      { print } END { exit n != 1 }' $T > "$WORK/tigen" || { echo "FATAL: $T's PATH line not replaced" >&2; exit 1; }
    cat "$WORK/tigen" > $T
    # The tools the build compiles for itself see the native compiler's sysroot (the gate proto) and NATIVE_ADJUNCT
    # (illumos-gate's default: the host's usr).  The ctf tools name the host's include dir outright; the tools' libdwarf
    # and libctf include zlib.h, and libdwarf links -lz, from the compiler's default dirs (the host's usr there, the gate
    # proto here, which has no zlib).  They now use the adjunct.
    # ctfstabs links the compiler's default libctf (the gate proto's), whose libdwarf NEEDs libz
    sed -i -e 's,^	-I[/]usr[/]include \\$,	-I$(NATIVE_ADJUNCT)/include \\,' \
      -e 's,^CPPFLAGS += $(HDRDIRS)$,&\nLDFLAGS += -L$(NATIVE_ADJUNCT)/lib -R$(NATIVE_ADJUNCT)/lib,' usr/src/tools/ctf/Makefile.ctf
    sed -i -e 's,^LDLIBS = -lelf -lc -lz$,LDLIBS = -lelf -lc -L$(NATIVE_ADJUNCT)/lib -R$(NATIVE_ADJUNCT)/lib -lz,' \
      -e 's,^CPPFLAGS +=	-I$(SRCDIR) -DELF_TARGET_ALL=1$,& -I$(NATIVE_ADJUNCT)/include,' usr/src/tools/ctf/dwarf/Makefile.com
    sed -i 's,^		-DCTF_TOOLS_BUILD$,& -I$(NATIVE_ADJUNCT)/include,' usr/src/tools/ctf/libctf/Makefile.com
    [ "$(grep -c '[/]usr[/]include' usr/src/tools/ctf/Makefile.ctf)" = 0 ] \
      && grep -qx 'LDFLAGS += -L$(NATIVE_ADJUNCT)/lib -R$(NATIVE_ADJUNCT)/lib' usr/src/tools/ctf/Makefile.ctf \
      && grep -q -- '-R$(NATIVE_ADJUNCT)/lib -lz$' usr/src/tools/ctf/dwarf/Makefile.com \
      && grep -q -- '-DELF_TARGET_ALL=1 -I$(NATIVE_ADJUNCT)/include$' usr/src/tools/ctf/dwarf/Makefile.com \
      && grep -q -- '-DCTF_TOOLS_BUILD -I$(NATIVE_ADJUNCT)/include$' usr/src/tools/ctf/libctf/Makefile.com \
      && [ "$(grep -c "^SHELL= $world/usr/bin/ksh93\$" usr/src/tools/scripts/Makefile usr/src/cmd/mdb/Makefile.module \
             | grep -c ':1$')" = 2 ] || { echo "FATAL: a tools Makefile edit did not apply" >&2; exit 1; }
    # NATIVE_ADJUNCT: a /usr-like prefix.  smatch and mandoc compile with -nostdinc -I<adjunct>/include, so include/
    # holds the gate proto's headers as well as zlib's, sqlite's and libxml2's.  lib/ is 32-bit (the native tools are
    # -m32, smatch aside), lib/amd64 64-bit; smatch is -m64 but searches lib/ only, so its sqlite goes in both (ld skips
    # the wrong class).
    A="$WORK/adjunct"; mkdir -p "$A/include" "$A/lib/amd64" "$WORK/cppbin"
    for d in "$gate/usr/include" $nativeAdjunct; do
      [ "$d" = "$gate/usr/include" ] || d="$d/include"
      for f in "$d"/*; do [ -e "$A/include/''${f##*/}" ] || ln -s "$f" "$A/include/"; done
    done
    for l in $nativeAdjunct; do
      for f in "$l"/lib/lib*.so*; do [ -e "$f" ] && ln -sf "$f" "$A/lib/"; done
      for f in "$l"/lib/amd64/lib*.so*; do [ -e "$f" ] && ln -sf "$f" "$A/lib/amd64/"; done
    done
    for f in "$A"/lib/amd64/libsqlite3.so*; do [ -e "$A/lib/''${f##*/}" ] || ln -s "$f" "$A/lib/"; done
    for f in include/zlib.h include/sqlite3.h include/libxml2 lib/libz.so lib/libxml2.so lib/libsqlite3.so; do
      [ -e "$A/$f" ] || { echo "FATAL: NATIVE_ADJUNCT has no $f" >&2; exit 1; }
    done
    # ADJUNCT_PROTO: headers from outside the gate.  Only tpm(4D) uses it, for TrouSerS' tss/ headers (OI's
    # library/security/trousers installs them with the CRs of the upstream tarball stripped).
    mkdir -p "$WORK/adjunct-proto/usr/include/tss"
    for f in "$trousersSrc"/src/include/tss/*.h; do tr -d '\r' < "$f" > "$WORK/adjunct-proto/usr/include/tss/''${f##*/}"; done
    [ -f "$WORK/adjunct-proto/usr/include/tss/platform.h" ] || { echo "FATAL: no TrouSerS tss/platform.h" >&2; exit 1; }
    printf '#!%s\nexec %s -traditional-cpp "$@"\n' "$world/usr/bin/sh" "$gcc/bin/cpp" > "$WORK/cppbin/cpp"
    chmod +x "$WORK/cppbin/cpp"
    # dmake hands every ld it runs a support library (SGS_SUPPORT = <dmake's dir>/../lib[/64]/libmakestate.so.1), which
    # reports the files ld read to .KEEP_STATE.  Its NEEDED libc resolves through its own RUNPATH or the host's lib
    # dirs, and this build runs two lds on two libcs (gcc's, on the libc slice, for native links; the tools proto's, on
    # the host's, for the kernel), so one of them always got a second libc and crashed at exit (SIGSEGV in
    # __cxa_finalize, lx7, with the world's and the tools proto's libmakestate both).  dmake runs from a copy beside
    # an empty support library instead (no NEEDED, no hooks: ld loads it and calls nothing).  That reporting only
    # feeds a later incremental make; this build runs once in a fresh tree.
    D="$WORK/dmk"; mkdir -p "$D/bin" "$D/lib/64" "$D/share/lib"
    cp "$world/usr/bin/make" "$D/bin/make"; ln -s make "$D/bin/dmake"; ln -s "$world/usr/share/lib/make" "$D/share/lib/make"
    echo 'int solnix_no_makestate;' > "$WORK/nomakestate.c"
    $gcc/bin/gcc -m32 -shared -nostdlib -o "$D/lib/libmakestate.so.1" "$WORK/nomakestate.c"
    $gcc/bin/gcc -m64 -shared -nostdlib -o "$D/lib/64/libmakestate.so.1" "$WORK/nomakestate.c"
    for f in "$D/lib/libmakestate.so.1" "$D/lib/64/libmakestate.so.1"; do
      [ -z "$(elfdump -d "$f" | awk '$2 == "NEEDED"')" ] || { echo "FATAL: $f NEEDs a library" >&2; exit 1; }
    done
    # libctf (ctfconvert, ctfmerge) dlopen()s zlib for compressed CTF, from the host's lib dir unless this names one
    export LIBCTF_DECOMPRESSOR="$A/lib/libz.so.1"

    ROOT="$GATE/proto/root_i386"
    mkdir -p "$ROOT/usr/share/lib"
    cp -a "$gate/usr/include" "$ROOT/usr/include"
    # kmdb's terminal table is generated from the terminfo database (cmd/mdb's tigen reads $ROOT's).
    cp -a "$gate/usr/share/lib/terminfo" "$ROOT/usr/share/lib/terminfo"; chmod -R u+w "$ROOT"

    # nightly -t's sequence, restricted to what the kernel needs: bootstrap +
    # install the workspace tools (this rev links with its own sgs ld at
    # $ONBLD_TOOLS/bin/amd64/ld, which the host onbld package does not ship),
    # then uts. bldenv's default t points ONBLD_TOOLS at that tools proto.
    cat > "$WORK/uts.sh" <<'EOS'
    set -eu
    # bldenv exports TMPDIR=/tmp, and gcc writes its .s temporaries there. /tmp on
    # the build host is swap-backed (~0.7-1.2 GB), so a kernel build that overlaps
    # another build dies "error writing to /tmp/cc*.s: No space left on device"
    # (measured, ipnet.c and emlxs_thread.c). Use the build tree's disk instead.
    export TMPDIR="$CODEMGR_WS/../tmp"; mkdir -p "$TMPDIR"
    echo "RELEASE_BUILD=[''${RELEASE_BUILD-unset}] ONBLD_TOOLS=$ONBLD_TOOLS ROOT=$ROOT"
    [ "''${RELEASE_BUILD+set}" = set ] || { echo "FATAL: bldenv did not select non-DEBUG" >&2; exit 1; }
    # bldenv's PATH: the tools proto, the world's make dir, then the world's dirs (see the bldenv edit above)
    M=$MAKE
    echo "=== tools: bootstrap"; cd "$SRC/tools" && $M -e TARGET=install bootstrap
    echo "=== tools: install";   $M TOOLS_PROTO="$TOOLS_PROTO" -e install
    [ -x "$ONBLD_TOOLS/bin/amd64/ld" ] || { echo "FATAL: tools build left no $ONBLD_TOOLS/bin/amd64/ld" >&2; exit 1; }
    echo "=== uts"
    cd "$SRC" && $M rootdirs
    # install_h = nightly's sysheaders step; it also GENERATES sources (qlc ql_fw_table.c)
    cd "$SRC/uts" && $M all_h && $M install_h
    # intel first (genunix + genassym prereqs, then every module), then i86pc
    cd "$SRC/uts/intel" && $M install.prereq && $M install
    cd "$SRC/uts/i86pc" && $M install
    # kmdb: the uts build installs only the kmdb driver (drv/kmdb); the debugger itself, misc/kmdbmod, and its dmods
    # are built in cmd/mdb.  Only their kernel halves are built: the standalone libraries they link (libumem's,
    # libdisasm's, libsaveargs'), mdb_ks's kmod object, then kmdbmod, then each kvm dmod's kmdb copy (its $(ROOTKMOD)
    # target; the userland .so halves need the world's libraries, which this tree does not have).  A module marked
    # MODULE_BUILD_TYPE = mdb has no kmdb copy.  The set is the gate's own (developer/debug/mdb and the driver
    # packages).
    echo "=== kmdb"
    cd "$SRC/cmd/mdb" && $M install_h
    cd "$SRC/cmd/mdb/tools" && $M install
    cd "$SRC/lib/libumem/amd64" && $M all.standalone
    for l in libdisasm libsaveargs; do ( cd "$SRC/lib/$l/amd64" && $M install.standalone ); done
    cd "$SRC/cmd/mdb/intel/amd64/mdb_ks" && $M kmod/mdb_ks
    for d in libstand libstandctf kmdb; do ( cd "$SRC/cmd/mdb/intel/amd64/$d" && $M install ); done
    cd "$SRC/cmd/mdb"
    for f in $(grep -l '^MDBTGT[[:space:]]*=[[:space:]]*kvm' intel/amd64/*/Makefile intel/modules/*/amd64/Makefile \
                 i86pc/modules/*/amd64/Makefile) intel/amd64/mdb_ds/Makefile; do
      case $f in intel/amd64/mdb_ks/*) continue;; esac
      grep -q '^MODULE_BUILD_TYPE[[:space:]]*=[[:space:]]*mdb' "$f" && continue
      m=$(sed -n 's/^MODULE[[:space:]]*=[[:space:]]*\(.*\)\.so$/\1/p' "$f")
      d="$ROOT/kernel/kmdb/amd64"
      case $f in i86pc/*) d="$ROOT/platform/i86pc/kernel/kmdb/amd64";; esac
      grep -q '^ROOTKMOD[[:space:]]*=[[:space:]]*$(ROOT)/usr/kernel/kmdb' "$f" && d="$ROOT/usr/kernel/kmdb/amd64"
      ( cd "$(dirname "$f")" && $M "$d/$m" )
    done
    EOS
    MAKE=$D/bin/dmake SHELL=$bash/bin/bash $world/usr/bin/ksh93 "$WORK/bldenv" +d solnix.sh "$bash/bin/bash $WORK/uts.sh"

    # --- assertions on the result -------------------------------------------
    U=$ROOT/platform/i86pc/kernel/amd64/unix; G=$ROOT/kernel/amd64/genunix
    S=$ROOT/kernel/fs/amd64/sockfs
    for f in $U $G $S; do [ -f "$f" ] || { echo "FATAL: missing $f" >&2; exit 1; }; done
    mcs -p $G | grep -qx "@(#)illumos $kernelVersion $RELEASE_DATE" \
      || { echo "FATAL: genunix .comment does not name $kernelVersion $RELEASE_DATE" >&2; exit 1; }
    # strings -a, not grep: illumos grep counts 0 in the DEBUG gate genunix too
    # (measured), so a grep check could never fail. logsubr.c prints this only #ifdef DEBUG.
    if [ "$(strings -a $G | grep -c 'DEBUG enabled')" != 0 ]; then echo "FATAL: genunix is DEBUG" >&2; exit 1; fi
    if elfdump -s $S | grep -w so_integrity_check; then
      echo "FATAL: sockfs has the DEBUG-only so_integrity_check" >&2; exit 1; fi
    # pit_is_broken must be initialized data (.data), not .bss
    sec=$(elfdump -s $U | awk '$NF=="pit_is_broken"{print $(NF-1)}' | head -1)
    case "$sec" in .data*) echo "OK pit_is_broken in $sec";;
      *) echo "FATAL: pit_is_broken in [$sec], expected .data" >&2; exit 1;; esac
    # usbecm imports usb_pipe_xopen and no longer imports usb_pipe_open (USB 3 adapters)
    M=$ROOT/kernel/drv/amd64/usbecm
    elfdump -s $M | awk '$NF=="usb_pipe_xopen"' | grep -q . \
      || { echo "FATAL: $M does not import usb_pipe_xopen" >&2; exit 1; }
    if elfdump -s $M | awk '$NF=="usb_pipe_open"' | grep -q .; then
      echo "FATAL: $M still imports usb_pipe_open" >&2; exit 1; fi
    # pcbe.AuthenticAMD calls on_trap (the PerfEvtSel0 probe, 0010)
    A=$ROOT/usr/kernel/pcbe/amd64/pcbe.AuthenticAMD
    elfdump -s $A | awk '$NF=="on_trap"' | grep -q . \
      || { echo "FATAL: $A does not call on_trap (0010 not compiled in)" >&2; exit 1; }
    # genunix defines pcache_wake (0012) and the /dev/poll driver (drv/poll) imports it
    elfdump -s $G | awk '$NF=="pcache_wake" && $4=="FUNC" && $8!="UNDEF"' | grep -q . \
      || { echo "FATAL: $G does not define pcache_wake (0012 not compiled in)" >&2; exit 1; }
    elfdump -s $ROOT/kernel/drv/amd64/poll | awk '$NF=="pcache_wake" && $8=="UNDEF"' | grep -q . \
      || { echo "FATAL: drv/poll does not call pcache_wake (0012 not compiled in)" >&2; exit 1; }
    # unix defines the brand int80 entry, and every lx module and its generic dependencies were built (0015, 0016)
    elfdump -s $U | awk '$NF=="brand_sys_int80" && $4=="FUNC" && $8!="UNDEF"' | grep -q . \
      || { echo "FATAL: unix does not define brand_sys_int80 (0015 not compiled in)" >&2; exit 1; }
    # kmdb loads (misc/kmdbmod, which needs misc/ctf), and its dmods are built non-DEBUG like the kernel they read.
    K=$ROOT/kernel/misc/amd64/kmdbmod
    [ -f "$K" ] && [ -f "$ROOT/kernel/drv/amd64/kmdb" ] || { echo "FATAL: kmdb not built ($K)" >&2; exit 1; }
    elfdump -d "$K" | awk '$2 == "NEEDED" {print $4}' | grep -qx misc/ctf \
      || { echo "FATAL: $K does not NEED misc/ctf" >&2; exit 1; }
    for m in genunix krtld zfs ip sd usba; do
      [ -f "$ROOT/kernel/kmdb/amd64/$m" ] || { echo "FATAL: missing kmdb dmod $m" >&2; exit 1; }
    done
    [ -f "$ROOT/platform/i86pc/kernel/kmdb/amd64/unix" ] || { echo "FATAL: missing the unix kmdb dmod" >&2; exit 1; }
    # the gate's own set at this rev: 49 in kernel/kmdb, 4 platform (apix pcplusmp unix uppc), 3 in usr/kernel
    for d in kernel/kmdb/amd64:49 platform/i86pc/kernel/kmdb/amd64:4 usr/kernel/kmdb/amd64:3; do
      n=$(ls "$ROOT/''${d%:*}" | wc -l | tr -d ' ')
      [ "$n" = "''${d#*:}" ] || { echo "FATAL: $n kmdb dmods in ''${d%:*}, want ''${d#*:}" >&2; exit 1; }
    done
    echo "OK kmdb: kmdbmod and 56 dmods"
    for m in usr/kernel/brand/amd64/lx_brand usr/kernel/fs/amd64/lx_proc usr/kernel/fs/amd64/lx_sysfs \
             usr/kernel/fs/amd64/lx_devfs usr/kernel/fs/amd64/lx_cgroup usr/kernel/fs/amd64/lxautofs \
             usr/kernel/drv/amd64/lx_ptm usr/kernel/drv/amd64/lx_systrace kernel/socketmod/amd64/lx_netlink \
             usr/kernel/drv/amd64/inotify usr/kernel/drv/amd64/zfd kernel/socketmod/amd64/datafilt; do
      [ -f "$ROOT/$m" ] || { echo "FATAL: missing lx module $m (0016 not compiled in)" >&2; exit 1; }
    done

    mkdir -p "$out/platform/i86pc" "$out/usr"
    cp -a "$ROOT/kernel" "$out/kernel"
    cp -a "$ROOT/platform/i86pc/kernel" "$out/platform/i86pc/kernel"
    mkdir -p "$out/platform/i86pc/amd64"
    [ -d "$ROOT/platform/i86pc/amd64" ] && cp -a "$ROOT/platform/i86pc/amd64/." "$out/platform/i86pc/amd64/"
    cp -a "$ROOT/usr/kernel" "$out/usr/kernel"
    cp -a "$gate/boot" "$out/boot"
    # boot/ keeps only what a loader-booted solnix runs, so it names no host path.  The GRUB tree (its bin/grub) and
    # symdef are ELF with RUNPATH /usr/gcc/10/lib; update_grub and create_diskmap serve only the GRUB menu (bootadm's
    # get_grubroot()); root_archive links into a root's usr/sbin and dangles here; nothing runs symdef.  bootadm
    # update-archive execs the other two, and their #!/bin/ksh -p becomes #!/usr/bin/env ksh, as in the stock tree:
    # install-be keeps a BE's boot/solaris files across generations, so a store path there would outlive its world.
    # -p only matters to a setuid ksh, and bootadm runs them as root.
    B="$out/boot/solaris/bin"
    find "$out/boot" -type d -exec chmod u+w {} +
    find "$out/boot/grub" -depth -delete
    for f in symdef update_grub create_diskmap root_archive; do rm -f "$B/$f"; done
    for f in create_ramdisk extract_boot_filelist; do
      [ "$(head -1 "$B/$f")" = '#!/bin/ksh -p' ] || { echo "FATAL: $B/$f does not start #!/bin/ksh -p" >&2; exit 1; }
      chmod u+w "$B/$f"; { echo '#!/usr/bin/env ksh'; tail -n +2 "$B/$f"; } > "$WORK/sb"; cat "$WORK/sb" > "$B/$f"
    done
    [ "$(ls "$B" | tr '\n' ' ')" = "create_ramdisk extract_boot_filelist " ] \
      || { echo "FATAL: boot/solaris/bin is not bootadm's two scripts: $(ls "$B")" >&2; exit 1; }
    for f in $(find "$out/boot" -type f); do
      if [ "$(od -An -tx1 -N4 "$f" | tr -d ' ')" = 7f454c46 ]; then echo "FATAL: an ELF left in boot/: $f" >&2; exit 1; fi
    done
    [ -z "$(find "$out/boot" -type l)" ] || { echo "FATAL: a symlink left in boot/" >&2; exit 1; }
    echo "=== kernel-nd: $(find "$out" -type f | wc -l | tr -d ' ') files ==="
    # cd out first: illumos rmdir(2) of the cwd fails with EINVAL
    cd /; find "$WORK" -mindepth 1 -delete || true; rmdir "$WORK" || true
  '' ];
}
