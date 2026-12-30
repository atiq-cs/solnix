# Account migration: melody -> compass (2026-11-17)

melody (`<aws-account>`) ended 2026-11-17 12:05Z. Every melody host was terminated before then and sg-guard read CLEAN.
The new burner is **compass** (`AWS_PROFILE=compass`, account `<aws-account>`). Its expiry isn't known; plan for about
7 days. Our resources are in us-west-2 and tagged `Project=solnix`. compass is shared with other projects, which run
instances in us-east-1: touch nothing without the tag.

On 2026-11-17 13:42Z the maintainer moved main to the wave10 branch (69a54cd8), so the wave10 bank below matches main.

## What was banked before melody ended

Everything is under `/scratch/solnix-bank/` on the bank host, sha256 read back after each copy. "Both" means the dev
box holds a second copy.

| bank | what | size | copies |
|---|---|---|---|
| wave10-20261116 | 1642 of 1679 x86 wave10 outs, proven, in 10 tiers. Each tier is `<tier>-store.tar` (a `file://` binary cache: xz NARs, unsigned narinfos) plus its `.sha256` | 22 GiB | both |
| desk11-20261116, desk12-20261117 | the laptop BE 55b's paths that the cache doesn't serve | 11 GiB, 33 MiB | bank host |
| img4-20261115 | the x86 EC2 image (`solnix-x86_64-ec2.raw.xz`, main 45dcc780, UEFI, tested on m5.large), with the import README, `role-policy.json` and `trust.json` | 360 MiB | both |
| img6-20261116 | internal KVM test sticks (tui3, gui2, ic1) and their evidence. Never write them to a USB stick or publish them | 6.6 GiB | both |
| rshy1-20261116 | rshyve + libtpms, proven, with `bankverify.sh` | 170 MiB | bank host |
| rows3-20261116, rows4-20261116 | the aarch64 row batches A18 (54 rows) and A19 (76 rows) | 79 MiB, 44 MiB | both |
| vio1-20261116 | the 0013 virtio notify fix: A/B evidence, the OI-built kernel-nd as a `nix-store --import` file, the OI host helper scripts | 91 MiB | both |
| oi-buildhost-20261116 | the OI build host **recipe** only. Both raw images failed the image identity gate, so neither was kept | 92 KiB | both |
| melody-builders-20261117 | the three queue builders' state (refusal memos, stamps). No keys | 16 MiB | bank host |

Also banked: the sparcv9 SV3 rows (sv9r-20261116, dev box) and the docker and bhyve test evidence (zones2-20261116, both).

## Builder ids revoked

Infra revoked them at 14:05Z, in the registry (`registry.cache_builders`) and in the queue (`:builder/keyid`). Its
reply `20261117T142500-sv3-served-melody-revoked-rshyve-queued-hw-loaded.md` §2 lists the ids:

| builder | queue key |
|---|---|
| x86 queue builder | ssh-579a7cb3ff55 |
| x86 queue builder | ssh-eb12c5f982a1 |
| aarch64 queue builder | ssh-0ab1c6b58ec3 |
| wave9 publisher p1 | ssh-bb979adb1c6f |
| wave9 publisher p3 | ssh-ebb5cdd95e1e |
| wave8 publisher p3 | ssh-12d611c096e2 (its registry row was revoked on 11-14; the queue key had stayed open) |

None of them had a submission in `finalizing`. Six `awaiting_upload` submissions (2 from p1, 4 from p3) can't complete
now and stay inert. The two hardware builders (the X1 Extreme Gen 5 and the sparcv9 zone) are still enrolled.

## What compass has so far (fleet-c lane, 2026-11-17)

| resource | id | notes |
|---|---|---|
| security group | `sg-03f14f35ebb93ada6` (solnix-builders-compass) | tcp/22 from every network in `scripts/operator-cidrs.txt` (private), added with `scripts/sg-guard.sh authorize` |
| key pair | `solnix-compass-20261117` | the private half is on the operator hosts only |
| IAM role `vmimport`, S3 bucket `solnix-vmimport-<aws-account>-20261117` | | for the image import; delete both once the AMI is registered |
| import-snapshot task | `import-snap-0a0b5ae423c71493t` | img4's raw image; its sha256 matches the bank's `RAW-SHA256` |

## Remaining steps (fleet-c)

1. Finish the import: register an AMI from the imported snapshot (UEFI, ENA) and boot-test it on an m5.large.
2. Launch two x86 queue builders (m5.2xlarge, on-demand) from it and set them up with the fleet10 kit (main 69a54cd8).
3. Enrol them with infra: one note in the infra inbox with each builder's id and public key. Nothing publishes before
   infra answers.
4. Import the wave10 bank on the first builder (`nix copy --from file://` of each tier's stage), so the fleet builds
   only the ~37 wave10 drvs the bank lacks.
5. The aarch64 builder (m6g.2xlarge) and the OI build host wait for the maintainer to share the solnix-ami images
   (`ami-0e08aa06f629ffbac`, `ami-0e4a740ebfc5bec81`, and the publishers' class image `ami-0394c6c2f611f54b5`) with
   compass. A burner can't share an image (an org SCP denies ModifyImageAttribute), so we can't do it ourselves.
6. Bank anything that took over an hour to make on the day it is verified, as AGENTS.md says.
