# Account migration: breakfast -> ants (2026-11-25)

breakfast (`<aws-account>`) is closing. The new burner is **ants** (`AWS_PROFILE=ants`, account `<aws-account>`, IAM
user `ants`). Its stated expiry is "11/27/2027 17:03 UTC"; plan for 2026-11-27 17:03Z (about 2 days). Neither profile is in
~/.aws/config (credentials only), so pass `--region us-west-2` on every call.

## How the hosts moved: whole-disk clones, not rebuilds

Every host moved as a clone of its own root disk. That keeps everything a rebuild loses: the BE, the /nix store, the
hand-installed builder kit and builder.env, the ssh host key (which is the builder's enrolled identity), nodename and
hostid, root's authorized_keys (every lane's key keeps working), dixa's devroot overlay, and the lanes' /var/tmp trees.
No private key left its disk.

1. In breakfast: `create-image --no-reboot` (crash-consistent; the host keeps running).
2. breakfast's organization SCP denies `ec2:ModifyImageAttribute`, so an AMI can't be shared out. Sharing the
   snapshot works: `modify-snapshot-attribute --attribute createVolumePermission --operation-type add --user-ids <ants>`.
3. In ants: `copy-snapshot` (register-image refuses a snapshot ants doesn't own), then `register-image` (uefi, ena,
   `--imds-support v2.0`), then `run-instances` with HttpTokens=required into a quarantine SG: ssh in from the operator
   networks, **no egress**, so a clone's builder can't claim, submit, or register before the cutover.
4. Cutover: disable the clone's builder (persistently, while still quarantined); check nodename, `uname -v`, hostid and
   host key fingerprint match the original; drain the original (wait until it sits between ticks, no nix-store child),
   `svcadm disable` it; carry anything the original wrote after the snapshot; move the clone to the real SG; enable its
   builder. The original and its clone never run the builder at the same time (one key, one claimant).
   x1 went one better: its original was drained and disabled _before_ the image, so the clone's builder was already off
   at first boot, and the builder state needed no carry (2999 files under /var/lib/solnix/builder, sha256 identical).
5. The builder re-registers its own egress: the first POST names the old IP, the server answers 400 with `seen`, and the
   retry with that address gets 200. No re-enrolment.
6. Terminate the original only after the clone is verified and its post-snapshot state is carried; check its volume is gone.

The first full snapshot of a 200-400 GB root took 1.5-3 h; copy-snapshot within the region took under a minute.
An incremental snapshot shortly before the cutover keeps the final one short: x1's took 51 min, and its builder was off
from 21:54Z to 22:51Z.

Drain waits for the builder to sit between ticks. A tick that rebuilds a big package for the publish gate holds it: x1
waited 1 h 47 min on a ghc --check, its dump, and its upload.

The helpers (on werk): /scratch/solnix-mig1 clone.sh (steps 1-3), drain.sh, cutover.sh, rs.sh; for x1,
/scratch/solnix-mig2 p1.sh (drain, disable, image), p2.sh (gated cutover) and p3.sh (carry store paths and files).

## What ants has (all tagged Project=solnix, us-west-2d)

The public addresses are in the werk wrappers' IP files (below), not here.

| host | instance | type | notes |
|---|---|---|---|
| dixa-20261120 | `i-04277602b40968786` | m6g.4xlarge | aarch64 builder; devroot overlay; builder on 13:20Z |
| dixi-x2-20261120 | `i-0fac3692a09910772` | m5.4xlarge | x86 builder, BE solnix-5; builder on 15:52Z |
| lx6-oi-20261120 (lx7-oi-host) | `i-08c6a1fd5227dc9a7` | c5.9xlarge | stock OI build/kernel host, no builder |
| dixi-x1-20261120 | `i-045475fc3f019f05a` | m5.8xlarge | x86 builder, BE solnix-4; builder on 22:51Z |

- Security group `sg-0e77b5130ab9c41fb` (solnix-ssh-ants): tcp/22 from every network in scripts/operator-cidrs.txt plus
  werk's /32, added with `scripts/sg-guard.sh authorize`; audit CLEAN. Quarantine group `sg-0e51b6ff56e9bf5b9`: the same
  ingress and no egress at all.
- Key pair `mig1-ants-20261125` (the move's own launch key). The metadata agents put it beside the existing keys on the
  solnix hosts; the OI host's agent is disabled, so there the old lx6 key is still the way in.
- No IAM instance profile: no host used one in breakfast either.
- AMIs (Owner mig1/mig2): aarch64 v4c `ami-04991bd0d4272c2e4`, lx6 OI hipster + ena `ami-0918d3f27f22722c6`, and x86
  45dcc780 with the July kernel `ami-0410f7402a158c11a`.
- Quota: on-demand standard vCPU 1152 in us-west-2.

## Access

The werk wrappers didn't change; their IP files did (the old one kept as `*.pre-mig1`, for x1 `*.pre-mig2`, and the
same host key added to the pinned known_hosts at the new address):

- /scratch/solnix-dixa1/as.sh -> dixa.ip
- /scratch/solnix-dixi1/as.sh 1|2 -> x1.ip, x2.ip
- /scratch/solnix-lx7/oi.sh (and the lap5/lx9 copies that read the same files) -> oi.ip

## What was banked, and what wasn't

Nothing needed a new raw bank: the images under every host are already off-account.

- x86 BE image: werk /scratch/solnix-bank/img4-20261115/ec2-e2-45dcc780 (raw 6d60c4fa).
- aarch64 v4c image: werk /scratch/solnix-bank/aa1-20261118 (raw 6524dfa2). Builder kits: dixi1-20261120, dixa1-20261120.
- dixa's devroot: werk /scratch/solnix-a64w10/xfer and bank a64w10-20261118 (the tarballs devroot.sh applies).
- COSMIC and the GUI installer: werk /home/gburd/solnix-bank-img12 and -img11 (the usb image with its media store).
- The lx6 "OI hipster + ena" AMI is rebuilt in about 20 min from the public OI image, so only its recipe was banked
  (werk /home/gburd/solnix-bank-mig1/lx6-oi-wrapped). The EBS direct API is denied to the breakfast user, so a raw read
  without a helper instance wasn't possible anyway.

## Not moved: img7-s1 and img7-kvm (terminated, approved)

COSMIC and the GUI installer were built and banked (werk solnix-bank-img12, -img11), so both img10 hosts were terminated
rather than moved.

- img7-s1: c5.9xlarge from the x86 BE AMI (the same 45dcc780 image as the builders), 400G gp3. Recreate from the banked
  x86 image like any solnix host.
- img7-kvm: the nested-KVM test host, needed again for the GUI click-through (img12 SUCCESSOR). It is **c7i.4xlarge with
  `--cpu-options NestedVirtualization=enabled`** (not metal), Canonical Ubuntu 24.04 `ami-0fcb94efd00764cf7`
  (ubuntu-noble-24.04-amd64-server-20261120, visible from ants), 300G gp3, IMDSv2, and user data that installs
  qemu-system-x86, qemu-utils, ovmf, zfsutils-linux, xorriso, mtools, dosfstools, zstd and socat. werk
  /home/gburd/solnix-bank-mig1/img7-kvm/recreate.sh launches it (a dry run in ants was accepted); its tools/ holds the
  kvm-side mkiso.sh, giso.sh and kvmtest7.py the GUI tests use.

## solnix-ami

ants can't see any solnix-ami image yet, and no host here has a solnix-ami profile. The move didn't need one. Share with
`AWS_PROFILE=solnix-ami aws ec2 modify-image-attribute --region us-west-2 --image-id <ami> --launch-permission
'Add=[{UserId=<aws-account>}]'` once a profile exists.

## Left in breakfast

Every breakfast host was terminated once its ants twin was verified, and each root volume was checked gone (x1 last,
2026-11-25 22:56Z). Then the rest was deleted, each resource re-read first and deleted only if tagged Project=solnix:

- AMIs and their snapshots: the aarch64 v4c AMI and the lx6 OI AMI (both have ants copies), and every transfer clone
  AMI and snapshot in both accounts, the x1 incremental bases included.
- Security groups dixa-20261120, img7-20261121, lx6-20261120, nvf1-20261120, and key pairs chr1, nvf1, dixi1, dixa1, lx6
  and img7 (the private halves stay on the operator hosts).
- Nothing of ours was in IAM (no vmimport role, no instance profile) or S3 (dixi1's import bucket was already gone).

The x86 45dcc780 AMI (the image with the July kernel, solnix-ac45d71fc2b0) moved to ants before its breakfast copy was
deleted, since it's the only way to re-test an upgrade from an old kernel (act4's negative test). In ants it is
`ami-0410f7402a158c11a` (snapshot `snap-012371925169fe0cb`, Name solnix-x86-45dcc780-july-kernel), boot-tested on
an m5.large: `uname -v` solnix-ac45d71fc2b0. Its raw image stays banked on werk (img4-20261115). Copy it forward at
the next account move.

An inventory of every region afterwards (instances, AMIs, snapshots, volumes, key pairs and security groups tagged
Project=solnix, and EIPs) found nothing of ours left in breakfast (2026-11-25 23:08Z).
