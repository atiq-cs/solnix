# Account migration: ants -> hound (2026-11-27)

ants (`<aws-account>`) ended 2026-11-27 17:03Z. The new burner is **hound** (`AWS_PROFILE=hound`, account `<aws-account>`,
IAM user `hound`, us-west-2), which expires **2026-12-04 13:20Z**. The maintainer named it at 13:55Z, about three hours before
ants ended. Neither profile is in ~/.aws/config (credentials only), so pass `--region us-west-2` on every call.

Two lanes did the move: endants worked the ants side (snapshots, shares, the builder stop, the bank of builder state,
termination), and mig3 worked the hound side (account setup, copies, clones, verification, cutover). Neither lane ran a
command in the other's account beyond reads.

## How the hosts moved: whole-disk clones, the breakfast -> ants recipe

The recipe is docs/account-migration-breakfast-to-ants.md, unchanged: a crash-consistent `create-image --no-reboot` in
ants, the snapshot shared to hound with `modify-snapshot-attribute ... createVolumePermission`, then in hound
`copy-snapshot` (register-image refuses a snapshot hound doesn't own), `register-image` (uefi, ena, `--imds-support v2.0`,
arm64 for dixa), and `run-instances` with HttpTokens=required into a quarantine SG with no egress. A clone keeps the BE,
the /nix store, the builder kit and builder.env, nodename, hostid, root's authorized_keys, and the ssh host key that is
the builder's enrolled identity. No private key left its disk.

What differed this time was the clock: three hours from the account name to ants' end, with 1.3 TiB of root disks to move.

- **Two rounds.** Round 1 was snapshotted at 13:59:59Z with the builders running. endants then drained each builder
  between ticks and disabled it persistently (dixa 14:26:54Z, x1 and x2 14:27:52Z), and took round 2 at once. A round-2
  disk boots with its builder off, so a clone from it needs no carry. A round-1 clone boots with the builder ENABLED; in the
  no-egress quarantine it can't reach the queue (dixa's round-1 clone logged `egress: ... 000 Connection timed out`), and
  mig3 disabled it in the same ssh command as the first state read.
- **Round 2 waits for round 1, then finishes at once.** EC2 accepted a second create-image while the first snapshot of the
  same volume was pending; the second sat at 0% until the first completed, and then completed within minutes (it held
  only the blocks written since round 1). x1's and x2's first snapshots (400 GiB each) ran at 0.6-0.9%/min: x1 round 1
  completed about 16:14Z and round 2 with it, x2 round 1 at 16:30:59Z and round 2 by 16:34Z. So every host moved from its
  round-2 disk, and the fallback carry was never used for a cutover.
- **A pending shared snapshot is unusable in the target.** copy-snapshot of a still-pending source is accepted and then
  the copy goes to state error ("Source snapshot is not complete"); create-volume fails with IncorrectState. The copy has
  to wait for the source to complete. Once it does, the in-region copy is fast: dixa's 300 GiB round 1 copied in 22 s, its
  round 2 in 22 s, lx7's 200 GiB in under 20 s.
- **The fallback carry.** In case round 2 of x1/x2 didn't complete before 17:03Z, endants banked /var/lib/solnix of each
  builder right after its disable (werk /home/gburd/solnix-bank-ants-end/<host>/builder-state.tar.gz, with a per-file
  bs.SHA256SUMS; the claim tokens job/*/claim.json and job/*/resp are left out by design, since infra re-queues held
  claims). carry.sh puts it on a round-1 clone: the clone's builder off, its round-1 builder dir set aside as
  builder.r1-mig3, untar with the store's GNU tar, `sha256sum -c` of every banked file on the clone. The tarball also holds
  /var/lib/solnix/ec2-authkey-instance-id, the first-boot key seeder's stamp, which names the ants instance: that file is
  not carried. It was exercised once, on x2's round-1 clone (2518 files, `sha256sum -c` clean), and that clone was then
  replaced by the round-2 one.
- **Cutover** (cut.sh, one host at a time): identity match on record; SNAPSHOTS.md records the original's "builder
  disabled at"; the clone's builder is off; every banked builder-state file has the same sha256 on the clone; then the
  real SG, the werk wrapper's IP file flipped (the scanned host key must equal the original's), builder enabled, and the
  first tick watched. The egress re-registration went as before: the first POST names the old ants address, the server
  answers 400 with `seen`, and the retry gets 200.

The helpers are on werk in /scratch/solnix-mig3: hp.sh (wait for the source, copy, register, quarantine launch, builder
off, identity check), r2watch.sh (picks up endants' round-2 ids from their snap.log), carry.sh, cut.sh, decide.sh (per
x86 host: carry onto round 1 early, prefer round 2, fall back after 17:03Z), rs.sh (clone access with the original's host
key pinned at the clone's address).

## What hound has (all tagged Project=solnix, Owner=mig3, us-west-2d)

The public addresses are in the werk wrappers' IP files (below), not here.

| host | instance | type | from | cutover | first tick |
|---|---|---|---|---|---|
| dixa-20261120 | `i-03c66a0e3295390cd` | m6g.4xlarge | round 2: ants `snap-0e97998b559524ae1` -> `snap-063dd438431df9b7a` | 14:34:33Z | 14:35:26Z plan 1 BUILD 500 NO-RECIPE 2 SKIP |
| lx6-oi-20261120 (lx7-oi-host) | `i-0532c43bb467eae6f` | c5.9xlarge | round 2: ants `snap-014054ee6d4e86fa2` -> `snap-059af77a72dff2934` | 15:16:12Z | no builder |
| dixi-x1-20261120 | `i-0998581444823f8a3` | m5.8xlarge | round 2: ants `snap-07fe13304404d6b23` -> `snap-022fc3146fc126117` | 16:21:35Z | 16:22:22Z plan 147 BUILD 15 EVAL 393 NO-RECIPE 7 SKIP |
| dixi-x2-20261120 | `i-07d3ec867c5842579` | m5.4xlarge | round 2: ants `snap-0dd45b274e2049b8c` -> `snap-0e2a1b69449663e53` | 16:39:44Z | 16:40:39Z plan 127 BUILD 22 EVAL 406 NO-RECIPE 7 SKIP |

Identity checked on every clone against the original: nodename, `uname -v`, hostid and the ed25519 host key fingerprint
(dixa: arm64-gate-0-g6cd2521c, hostid 17a1c13e; x1 and x2: solnix-4a5822399e3f; lx7: illumos-f0c8390bf3, hostid 73e476e4).
dixa's round-2 clone had all 1359 files under /var/lib/solnix/builder sha256 identical to the disabled original.

- Security group `sg-0c640000b6d5b1e57` (solnix-ssh-hound): tcp/22 from every network in scripts/operator-cidrs.txt plus
  werk's /32, each added with `scripts/sg-guard.sh authorize`; `sg-guard audit` CLEAN (us-east-1, us-east-2, us-west-2).
  Quarantine group `sg-0a2689a524ac8d7e7` (solnix-quarantine-hound): the same ingress, and the default egress rule revoked,
  so no egress at all.
- Key pair `mig3-hound-20261127` (`key-096ff2e2dfb53033b`), the move's own launch key; the private half stays on werk.
  The builder hosts' metadata agents add it beside the existing keys. On lx7 (metadata agent disabled) first access used
  the lx6 key, on an instance mig3 launched; mig3 then added its own key and used only that.
- No IAM instance profile, no EIP, no S3.
- AMIs (copy-snapshot of ants' shared snapshots, then register-image, Owner=mig3):
  - lx6 OI hipster + ena: `ami-083c4c8321fa5c487` (snapshot `snap-0ffd8db5061d7888a`)
  - x86 45dcc780 with the July kernel (solnix-ac45d71fc2b0): `ami-034dd62bcec2ab09c` (snapshot `snap-0405319acf1a32f9a`)
  - aarch64 v4c: `ami-00aaaeab5319c1ce7` (snapshot `snap-0c938bc516047ba37`)
  The round-2 transfer AMIs (`<host>-hound-r2-*`: dixa `ami-01d82d81c8a327a08`, lx7 `ami-069f49ac72468dd0b`, x1
  `ami-003e2e19fb8e56d5d`, x2 `ami-0b8ba555737180f12`) and their snapshots stay as rollback images; the instances'
  volumes don't depend on them. The round-1 ones, and every round-1 clone, are deleted (volumes checked gone).
- Quota: on-demand standard vCPU 1152 in us-west-2 (L-1216C47A, which also covers Graviton m6g); the fleet uses 100.
  gp3 storage 50 TiB.

## Access

The werk wrappers didn't change; their IP files did (the ants one kept as `*.pre-mig3`, and the same host key added to
the pinned known_hosts at the new address):

- /scratch/solnix-dixa1/as.sh -> dixa.ip
- /scratch/solnix-dixi1/as.sh 1|2 -> x1.ip, x2.ip
- /scratch/solnix-lx7/oi.sh (and the copies that read the same files) -> oi.ip

Every round-1 clone booted with its builder enabled (x1 and x2 logged "true online 1" at first login) and was disabled
in quarantine before anything else. The ants originals were terminated by endants: dixa 14:50Z, lx7 15:15Z, and x1/x2
once their round-2 copies were in hound.

## Not moved

- fvote-oi-x86 (stopped in ants): its kit is in werk /scratch/solnix-fvote1; recreate from the lx6 OI AMI.
- segvn3-oi2: its lane's, terminated in ants.

## Lessons

- Start the move the moment the next account exists. Snapshot time, not copy time, set the schedule: a 400 GiB first
  snapshot ran 2 h 10 min to 2 h 40 min, and nothing of a host reaches the target until its snapshot completes.
- Stop the builders as early as the work allows, then snapshot at once: the incremental round 2 completes minutes after
  round 1, so stopping early costs builder time, not migration time.
- Poll the source every 15 s and copy the instant it completes; retry the copy call, and delete and restart a copy that
  ends in state error.
- Take the round-2 ids from the source side's log: hound's describe-snapshots --restorable-by-user-ids listing lagged a
  fresh share by minutes, while a describe by id saw it at once.
- From an agent's shell, never `pkill -f <pattern>`: the pattern matches the shell's own command line and kills it. Use pids.

## ants: closed 2026-11-27

ants (<aws-account>) ended 2026-11-27 17:03Z. Its fleet moved to **hound** (<aws-account>, us-west-2, expires
2026-12-04 13:20Z) the same day, by the recipe above, with two changes:

- **Two rounds of snapshots, not a pre-cutover incremental.** Round 1 (`create-image --no-reboot`, builders running)
  started at 13:59:59Z for x1, x2, dixa and lx7-oi-host. Each builder was then drained between ticks and disabled
  (persistent): dixa at 14:26:54Z, x1 and x2 at 14:27:52Z. Round 2 was taken at once, so each round-2 disk boots with its
  builder off and needs no state carry. EC2 accepts a second create-image of a volume while the first is still pending.
  The second one queues, and it completed within minutes of the first: x1's by 16:14:49Z and x2's by 16:34:14Z (the
  times hound's copies completed). Both roots are 400 GiB, with 189 GB and 131 GB allocated. lx7 (no builder) took
  round 2 when its round 1 completed (15:03Z).
- **The snapshot is shared while still pending,** and `modify-snapshot-attribute ... createVolumePermission` is accepted
  right away. hound can't copy it until it's completed: a copy-snapshot of a pending source goes to state error, so mig3
  waited for each source. Within-region copy took seconds (dixa 300 GiB: 22 s).
- **A fallback carry:** /var/lib/solnix of x1 and x2, tarred with the builder off (claim tokens excluded) into werk
  /home/gburd/solnix-bank-ants-end/<host>/builder-state.tar.gz. Round 2 arrived in time, so it wasn't used.
- **Each ants original was terminated only after hound's copy of its round 2 was completed:** dixa 14:50Z, lx7 15:15Z,
  x1 16:20Z, x2 16:37Z. The original and its clone never ran the builder at the same time.

Times, from 13:59:59Z: the round-1 snapshots took 1 h 3 min for lx7 (200 GiB, 68 GB allocated; completed 15:03:10Z),
about 2 h 10 min for x1 (94% at 16:07Z, copied 16:14:49Z) and about 2 h 31 min for x2 (99% at 16:30Z, copied 16:31:17Z).
dixa (300 GiB, 8 GB allocated) took under 7 min. Progress was not linear: x1 and x2 ran at ~0.65%/min until ~15:30Z,
then at ~1%/min.

Not moved: fvote-oi-x86 (the stopped (f) voter), terminated at 16:30Z. It's recreated from werk /scratch/solnix-fvote1 on
the lx6 OI image. The three long-lived AMIs (lx6, the July-kernel x86, aarch64 v4c) reached hound by snapshot share, as
lx6 ami-083c4c8321fa5c487, July ami-034dd62bcec2ab09c and v4c ami-00aaaeab5319c1ce7. Their raw images stay banked on werk
(img4-20261115, aa1-20261118, mig1/lx6-oi-wrapped).

Left in ants to close with the account: the transfer snapshots and AMIs, the 3 long-lived AMIs, the security groups
solnix-ssh-ants, solnix-quarantine-ants and solnix-fvote1-ants, and the key pair mig1-ants-20261125. No instance or
volume of ours was left (inventory 16:40Z, every region).

Banked from the ants hosts before the move, in werk /home/gburd/solnix-bank-ants-end/: each host's /var/tmp lane trees
from 11-25..11-27 (files up to 50 MB) and the builder state, each with SHA256SUMS checked on both ends. Also infra's
-debug ask (debug552/: the 42 of 552 any store still held). No private key or token was banked: the builder identities
moved only inside the disks.
