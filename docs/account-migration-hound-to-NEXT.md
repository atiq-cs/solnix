The next account must exist before 2026-12-04 ~06:00Z.

# Account migration: hound -> the next burner (plan, 2026-12-02)

hound (`AWS_PROFILE=hound`, us-west-2) expires **2026-12-04 13:20Z**.  The next burner account doesn't exist yet;
the maintainer was asked for it on 12-02.  This is the plan for moving the fleet into it, what we measured in hound
that the plan depends on, and the fallback if the account comes too late.  When the move has happened, the same file
records what was done.

The recipe is docs/account-migration-ants-to-hound.md's, run by one script instead of five:
scripts/account-move.sh (shellcheck clean).  What changes is that hound's base snapshots
already exist, so the final snapshot of every disk is incremental.

## What we promised infra

ORCH's note to the infra team (2026-12-02 ~15:30Z, floki
/tmp/to-solnix-infra-team/20261202T132837-hound-move-plan-same-ids.md) commits us to the following, and the
script enforces each point:

- **Order:** the three publishing builders move one at a time, x2 first, then x1, then dixa.  The script refuses to
  start x1 until x2's cut is done, and dixa until x1's.  lx7-oi-host and fvote-oi-x86 carry no builder id and move
  outside that chain.
- **Deadline:** the cutover starts as soon as the account exists, and before 2026-12-04 06:00Z.  The script won't
  drain x2 after 06:00Z (DECIDE_BY), and won't drain x1 or dixa after 10:20Z (LAST_DRAIN), which leaves about three
  hours for the last host's snapshot, copy, boot and cut before 13:20Z.  `FORCE_LATE=1` overrides both, by hand.
- **Builder ids kept:** a builder's id is its ssh host key (BUILDER_PUBLISH_KEY defaults to
  /etc/ssh/ssh_host_ed25519_key).  The key moves only inside the disk snapshot.  No private key is copied off a
  disk, and no raw image of x1, x2 or dixa exists anywhere.
- **Identity checked before each enable:** the ed25519 host key fingerprint, nodename, hostid and `uname -v`.  The
  script reads them from the original before the drain, again from the clone in quarantine, and once more from the
  clone right before it enables the builder.  All three must be byte-identical.  Every ssh to the clone also pins
  the original's host key, so a clone with a different key refuses the connection.
- **Each builder dark for about 1-2 hours:** from the drain in hound to the first tick in the new account.  The
  script logs the dark minutes at the cut.
- **The case by 06:00Z:** ORCH tells infra whether the ids are kept (case A) or not (case B).  `account-move.sh
  status` prints which case applies.
- **New public IPs** are an output.  `account-move.sh ips` writes them to `$MOVE_DIR/ips-for-infra.tsv`, and ORCH
  sends that table.

## What the move can and can't use (measured in hound, 2026-12-02)

hound's IAM user sits under an AWS Organizations service control policy.  Every call below was run as that user
in us-west-2 (with `--dry-run` where EC2 supports it):

| call | result |
|---|---|
| `ec2 modify-snapshot-attribute` (createVolumePermission add, a 12-digit account) | allowed |
| `ec2 copy-snapshot`, `ec2 create-snapshot`, `ec2 create-image --no-reboot` | allowed |
| `ec2 register-image`, `ec2 run-instances` | allowed |
| `ec2 export-image` (RAW, to S3), `ec2 create-store-image-task` | allowed |
| `ec2 modify-image-attribute` (launch permission) | **denied: explicit deny in a service control policy** |
| `ebs:ListSnapshotBlocks` (the EBS direct API) | **denied: no identity-based policy allows it** |

So:

- **An AMI can't be shared.**  The move shares snapshots, and the new account registers its own AMIs from its
  own copies (register-image refuses a snapshot the account doesn't own).  This is what we did at ants -> hound.
- **No block-level read of a snapshot.**  To checksum or bank a snapshot, make a volume from it and read the
  device on a helper instance.  hnd2's read-back of the hound AMI snapshots against the banks did exactly that.
- **Snapshot share and export work,** so a snapshot can cross into another account directly, and an image can
  leave as a raw file through S3.

## Why the account has to exist by about 06:00Z

The move needs the target account's id for the share, a profile to copy, register and launch with, and time:

- Base snapshots of all five disks (Owner=hnd2, Purpose=migration-base) were taken at 12:59Z on 12-02 and
  completed.  A final snapshot holds only the blocks written since, so it completes in minutes, not the 0.6-0.9 %
  a minute that a first 400 GiB snapshot ran at in ants.
- Each builder then needs: drain between ticks (up to 40 min), final snapshot (minutes), copy in the new account
  (about 20 s at ants -> hound), register, boot (a solnix first boot is a few minutes; an OI one about 11), the
  identity check, the cut and the first tick (up to 30 min).  That's about 1-2 hours per builder.
- Three builders, one at a time: about 3-6 hours, plus setup-target (key pair, two security groups).
- Started by 06:00Z, the last cut lands by about 12:00Z, with an hour of slack before 13:20Z.  Started later, the
  last builder risks ending with hound mid-move.

## The fallback: infra re-enrols new ids

If the account isn't there by about 06:00Z on 12-04, ORCH tells infra "case B" at 06:00Z, and:

- x1, x2 and dixa end with hound.  Their host keys, and so their builder ids, end with them.
- Fresh builders in the new account (from the banked kits and the solnix-ami account's shared AMIs) get **new
  ids**.  Infra has to enrol them, and the tier-2 window that runs to 2027-01-13 for the current ids has to be
  carried to the new ones.  The vote history of the old ids doesn't carry: the new ids start from none.
- lx7 and fvote come back from their scrubbed raw banks (below).

## Banks off hound

None of these depend on hound.  Each was read back by sha256.

- **lx7-oi-host and fvote-oi-x86:** raw whole-disk images, scrubbed before the copy, on floki
  /scratch/solnix-bank/hound-final-20261202/{lx7,fvote}/ (and werk /scratch/solnix/solnix-bank-hnd2/).  The scrub
  ran on a helper, on a volume made from each base snapshot, not on the host.  It removed every ssh host key and
  every authorized_keys file, every PEM, age or Nix secret-key file outside /usr and /nix/store, and core files;
  then it discarded the swap zvol and zero-initialized the pool's free space (`zpool initialize` with
  zfs_initialize_value=0).  Its lists of what it removed and kept are next to each image.  A raw-device scan for
  PEM key bodies follows, and every body found is named by file: in fvote all five are public test fixtures (OI's
  cherrypy test.pem and four in Go's crypto test data); in lx7 all four are too (the same cherrypy test.pem, and
  three OpenSSL 3.5.9 demo and test keys inside its gzip source tarball in /nix/store).  The lx7 scrub also
  removed 75 key-shaped files, all copies of solnix's own scripts and of gcc, Go and nix test fixtures in source
  trees under /root and /var/tmp.  To restore one, write it to a volume, add a launch key to
  root's authorized_keys (as ud-lx6.sh does), and boot: OI's sshd method runs `ssh-keygen -A`, so the restored host
  gets new host keys.
- **The fleet AMIs:** the July x86 AMI = floki and werk /scratch/solnix-bank/img4-20261115/ (raw 6d60c4fa...), the
  aarch64 v4c = aa1-20261118 (raw 6524dfa2...), the lx6 OI hipster + ena = mig1/lx6-oi-wrapped (recipe) plus
  hnd2's raw (9ba27943...).  All three hound snapshots were read back on a helper and match.
- **Builder state:** /var/lib/solnix of x1, x2 and dixa with keys, claims and builder.env secrets left out, in werk
  /scratch/solnix/solnix-bank-hnd2/builder-state/, for a case-B rebuild (nix.conf, the scripts' sha256,
  BUILDER_SKIP, gcroots).
- **The setup kits** dixi1-20261120 (x1/x2) and dixa1-20261120, and the aa1 banks, are on floki as well as werk.

## Running the move

On werk, with the new account's profile and id:

```sh
export FROM_PROFILE=hound TO_PROFILE=<next> TO_ACCOUNT=<12 digits> TO_NAME=<next>
# werk's ~/ws/solnix is an old checkout: take the script from main (it still reads sg-guard.sh and the
# gitignored operator-cidrs.txt from REPO, default ~/ws/solnix).
S=/scratch/solnix-move-$TO_NAME.sh; git -C /scratch/w9r3/snm2 show origin/main:scripts/account-move.sh > $S
bash $S preflight                 # both accounts, the share and the new account's writes as dry runs,
                                  # base snapshots, the subnet, free vCPU, sg-guard
export SUBNET=<the default subnet in us-west-2d that preflight printed>
bash $S setup-target              # launch key pair, solnix-ssh-<next>, solnix-quarantine-<next> (no egress)
bash $S stage x2 && bash $S cut x2
bash $S stage x1 && bash $S cut x1
bash $S stage dixa && bash $S cut dixa
bash $S stage lx7-oi-host && bash $S cut lx7-oi-host
bash $S stage fvote-oi-x86 && bash $S cut fvote-oi-x86
bash $S status; bash $S ips       # case A/B, and the IP table for infra
```

`stage` drains the original between ticks, disables its builder, takes the final snapshot, shares it, copies it,
registers it and launches the clone into quarantine.  Then it turns the clone's builder off at first login and
checks identity.  `cut` checks that the original is still off, moves the clone to the real security group, flips
the werk wrapper's IP file (the old one kept as `.pre-<next>`), re-checks identity, enables the builder and
waits for the first plan line.  Every step records its ids under $MOVE_DIR/<host>/ and resumes from there.
A rerun of `cut` after it flipped the wrapper reads the original at the address `stage` recorded
($MOVE_DIR/<host>/orig.ip), since the wrapper then reaches the clone.  A rerun after the enable goes back to
watching the first tick.  A rerun of a finished `stage` does nothing (it would otherwise turn the clone's builder
off again), and `stage` or `cut` of a host already cut over refuses.

The script never terminates or reboots an original.  The originals stay stopped-builder in hound as the rollback
until each clone has published; terminating them is a separate step, and hound ends at 13:20Z regardless.

`account-move.sh dryrun <host>` rehearses a host against hound alone, read-only: the instance and volume lookup,
the base snapshot, dry runs of create-snapshot, the share, copy-snapshot, register-image and run-instances, the
identity read, the builder's state and idleness, and the pinned-key ssh path the clone will use (pointed at the
original's own address), plus a keyscan.  On 2026-12-02 at 17:38Z it passed for x2, x1, dixa, lx7-oi-host and
fvote-oi-x86.  The negative checks refuse as they should: x1 before x2's cut, x2 past DECIDE_BY, x1 past
LAST_DRAIN, a wrong pinned key, and the same account as source and target.
On 2026-12-03 at 21:03Z it passed again for all five, now also reading each original at its recorded address.

## hound's inventory at the plan (2026-12-02 12:40Z)

us-west-2 only; no Project=solnix resources in any other region.

| host | instance | type | root volume | base snapshot (12:59Z) |
|---|---|---|---|---|
| dixi-x2-20261120 (x2) | `i-07d3ec867c5842579` | m5.4xlarge | 400 GiB | `snap-0b9bc683fc19d5808` |
| dixi-x1-20261120 (x1) | `i-0998581444823f8a3` | m5.8xlarge | 400 GiB | `snap-0fde41b30d4e2fd8b` |
| dixa-20261120 | `i-03c66a0e3295390cd` | m6g.4xlarge | 300 GiB | `snap-060ab4bd766dd3279` |
| lx6-oi-20261120 (lx7-oi-host) | `i-0532c43bb467eae6f` | c5.9xlarge | 200 GiB | `snap-048b1b663aa850051` |
| fvote-oi-x86 (stopped) | `i-09910f841f7663f1b` | m5.2xlarge | 250 GiB | `snap-0d7d832d07fba2ec0` |

Identity on record (2026-12-02, read through the werk wrappers; the hostid of x2 and x1 differ, their `uname -v`
doesn't):

| host | nodename | `uname -v` | hostid | ed25519 |
|---|---|---|---|---|
| x2 | dixi-x2-20261120 | solnix-4a5822399e3f | 295d1611 | `SHA256:/w6l+XVhINKo45Z+I/lN9fwCVYjpV05q5bej4rygzYA` |
| x1 | dixi-x1-20261120 | solnix-4a5822399e3f | 789223ec | `SHA256:zVlxaKbMY7j0KJNdml+L0C8p5cvV5r4hyd1L79v9sBI` |
| dixa | dixa-20261120 | arm64-gate-0-g6cd2521c | 17a1c13e | `SHA256:oHfijQvPohM4LDw8/2Ulh5IzsRDEKZmq36KknRCnxIE` |
| lx7 | lx6-oi-20261120 | illumos-f0c8390bf3 | 73e476e4 | `SHA256:Cy51+rdspR7T9Op0EBf3i49KdX4xKXngsSVry2J48uY` |

Also in hound: the AMIs and snapshots mig3 registered (the July x86, aarch64 v4c and lx6 OI images, and the
round-2 transfer images), the security groups solnix-ssh-hound and solnix-quarantine-hound, key pair
mig3-hound-20261127, an empty vmimport bucket and role (Owner=img13).  No EIP, no instance profile.  The
solnix-ami account's images aren't shared with hound.

## Lessons from preparing it

- **Under `set -o pipefail`, `aws ... --dry-run 2>&1 | grep -q DryRunOperation` always fails:** the CLI exits
  non-zero on the "would have succeeded" answer.  Capture the output, then match it.  The same goes for a
  `{ grep a; grep b; } | awk` lookup where one grep finds nothing.
- **A single ssh stream from werk to floki runs at about 0.4 MB/s,** and parallel streams add up to about 1.2 MB/s.
  Copy big banks in 64 MiB parts, several at a time, each checked on floki, then the whole file's sha256.
- **A mounted foreign pool has FIFOs:** a file walk that opens everything blocks on the first one.  Open regular
  files only.
