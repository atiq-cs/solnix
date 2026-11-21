# Image acceptance tests — the lessons, as code

`scripts/image-acceptance-test.sh` runs against every built install image before it
ships. Each check captures a defect we hit (usually on real X1 hardware) so an older
fix cannot silently regress. `make-iso-usb.sh` runs the suite automatically at the end
of every build (set `IMG_ACCEPT_STRICT=1` to make a failure abort the build).

## How to run

    scripts/image-acceptance-test.sh artifacts/install-media/usb-image-<date>-<tag>/
    scripts/image-acceptance-test.sh <dir> --boot      # + QEMU boot phase
    scripts/image-acceptance-test.sh --selftest        # prove the checks CAN fail

STATIC checks mount the boot_archive (need the illumos build node's lofiadm + mount -F
ufs; they SKIP gracefully elsewhere, e.g. the Linux dev box, where only the git-blob
comparison runs). The BOOT phase needs qemu.

## The image build host: nodename solnix, hostid 0, set on purpose

Every image pool records the build host's nodename and hostid in its vdev labels and
its zpool history, and history can't be edited afterwards.  So images (cloud raw
disks, installer media made with SOLNIX_IMAGE_BUILD) get built on a host whose
nodename is `solnix` and whose hostid is 0.  `solnix-install` and `aa-make-image.sh`
refuse anything else, and `solnix-image-identity-gate.sh` checks the result.

Builders used to show hostid 0 only by accident: the bare `0x1b0b57ec` line the
installer wrote to /etc/hostid didn't parse, so the kernel fell back to 0.  Since the
installer writes no /etc/hostid, every host gets a real hostid from its SMBIOS UUID.
An image build host therefore has to be set up explicitly, then rebooted:

    echo solnix > /etc/nodename
    printf '# DO NOT EDIT\n"_I_"\n' > /etc/hostid    # rot47 of 0x0, svc-hostid's form
    reboot                                          # then check: uname -n; hostid

Never do this on a machine that isn't an image build host.  Note that two
hosts with the same hostid can import each other's pools without the
multihost check, so this belongs only on a throwaway build instance.

## The checks and the lessons they guard

| check | lesson / incident |
|---|---|
| **console-login is stock ttymon** (not repointed to solnix-console-login) | tui5 repointed console-login at a raw-/dev/console shell (auto-login); the X1 hid keyboard flood drowned the prompt → no login. Stock ttymon coexists with the noise. |
| **`/etc/system` sets `hid:hid_errlevel`** | The X1's internal keyboard has an unparseable HID report descriptor; `hid` retries forever and floods /dev/console. `hid_errlevel=0` suppresses the L1 spam. |
| **`/etc/resolv.conf` is empty** (no nameserver) | The media inherited the EC2 build host's resolv.conf (VPC resolver 10.0.0.2); on a home network that stale resolver poisoned DNS until hand-fixed. Scrubbed at build; DHCP fills it at install. |
| **CA bundle present at `ssl-cert-file`** (≥20 certs) | The X1 flake eval died at 2/9 with "problem with the SSL CA cert" — the conditional CA copy shipped a missing/stale bundle, so nix could not verify the github: fetch. Now non-optional + fail-loud at build. |
| **`solnix-zap` present + `#!/sbin/sh`** | A failed install left a SUSPENDED/FAULTED rpool that recurred across reboots (auto-imported from a stale zpool.cache). solnix-zap bakes the clean-slate recovery (export ghost, clear cache, labelclear, 4K dd) into one command. |
| **shipped `solnix-install` sha == git HEAD blob** | committed ≠ shipped: the tui2 image shipped an installer built BEFORE a committed fix (same-commit-as-deliverables made it LOOK present). Verify the actual shipped binary matches HEAD. |
| **`/etc/solnix-autoinstall` absent** | A stray autoinstall marker would wipe a disk unattended; a normal installer image must be interactive. |
| **runnability: every staged ELF's NEEDED libs present, transitive + ABI-matched** | dig/curl/nslookup shipped but died at exec (`libidn2`/`libcares`/... "open failed"). The first gate walked binaries' DIRECT NEEDED only — a staged LIBRARY's own NEEDED (libcurl→libcares) was never checked (the openssl second-order trap). Also ABI: a 32-bit lib was satisfying a 64-bit binary's NEEDED. The check is a transitive, ABI-aware fixed-point over binaries AND libs. |
| **boot_archive raw size < 816,119,808** | The X1 EFI firmware refused an oversized (859MB) uncompressed boot_archive; the loader stages it into a bounded region. 700MB is the working cap under this hard limit. |
| **(boot) QEMU reaches a login prompt** | End-to-end: the media actually boots to a usable stock login (QEMU has a PS/2 keyboard, so no hid flood — the prompt is the check). |

## Known gaps (honest — not faked)

- **curl/dig/nix exec-RUN in a booted image** needs an expect-driven interactive login; today their runnability is proven STATICALLY (NEEDED-closure). An expect exec check is a future addition, tracked here rather than claimed.
- **The hid quieting cannot be QEMU-verified** (QEMU has no HID flood); it is source-reasoned against illumos-gate `hid.c` (`hid_errlevel` gates the L1 "Invalid Report Descriptor" printf).
- **The mount-guard / diverted-store / suspended-pool install-flow fixes** are installer *logic*, not image *contents* — they are verified by the shipped-sha check (the fix is IN the installer) plus reasoning through the exit paths; the true test is a real install, which the acceptance suite cannot run.

## Adding a new check

When a new defect is found on hardware:
1. Add a check in `static_checks` (or `boot_checks`) that FAILS on the defect, with a
   comment citing the incident.
2. Make sure `selftest()`'s defective fake root triggers it (or add the trigger), so
   the check is proven non-vacuous — **a check that cannot fail proves nothing**.
3. Add a row to the table above.

## Open question: the late runnability gate reported a false PASS once

tui8's second build logged `runnability pre-stage: staged 0` and `runnability gate OK`, yet the
shipped ramdisk had **no 64-bit `libexpat.so.1`** while `/usr/libexec/git-core/git-http-push`
NEEDs it. The acceptance suite (run on illumos against the finished image) caught it.

Measured, so not speculation:
- the gate's own `_rd_bins` seed, replayed against the shipped ramdisk, **does** include
  `git-http-push` (331 seed binaries, 158 of them git-core), and `libexpat.so.1` **is** among the
  seed's NEEDED sonames;
- replaying the gate block verbatim against a writable copy of that ramdisk stages the lib and
  reports `staged 1` — i.e. the gate logic is correct on the final tree;
- the build host had a 64-bit `/usr/lib/64/libexpat.so.1` available the whole time.

So the gate was correct in replay but reported 0 during the build. The build-time tree state cannot
be reconstructed after the fact, so the cause is **not established**. Two layers now cover it:
`git-http-push` was added to `CLOSURE_TOOLS` (the early ldd staging pass, which is order-robust),
and the acceptance suite checks the finished artifact. Do not treat the late gate's OK as
sufficient on its own — the artifact check is the one that found this.
