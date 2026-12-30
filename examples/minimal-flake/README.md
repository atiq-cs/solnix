# A solnix EC2 instance from the published raw image

There is no public AMI: you import the raw disk image into your own account,
register an AMI from it, launch it, and then rebuild it from `flake.nix` here.
The image is the `cloud-ec2` configuration on an 8 GiB disk (GPT, an EFI system
partition, a ZFS root pool). It boots with UEFI on Nitro instances (tested on
m5.large) and holds no ssh host keys, passwords or user accounts: root logs in
with the EC2 key pair you launch with, which the first boot reads from the
instance metadata (IMDSv2).

You need the AWS CLI, an S3 bucket in the region you want, and once per account
the `vmimport` service role that VM Import uses to read the bucket. Set these
first:

```sh
export AWS_REGION=us-west-2
BUCKET=<your-bucket>
KEY_NAME=<your-ec2-key-pair>
SG_ID=<a security group allowing tcp/22 from your address only>
SUBNET_ID=<subnet>
```

## 1. Download and verify

The current image and its sha256 are listed at https://solnix.io/download
(https://solnix.io/iso/manifest.json). For 20261123-446aa334:

```sh
U=https://cache.solnix.io/install-media/20261123-446aa334
curl -fL -O "$U/solnix-x86_64-ec2.raw.xz" -O "$U/solnix-x86_64-ec2.raw.xz.sha256"
sha256sum -c solnix-x86_64-ec2.raw.xz.sha256
xz -d solnix-x86_64-ec2.raw.xz           # -> solnix-x86_64-ec2.raw, 8 GiB
```

## 2. The vmimport role (skip if your account has it)

```sh
cat > trust.json <<'JSON'
{"Version":"2012-10-17","Statement":[{"Effect":"Allow","Principal":{"Service":"vmie.amazonaws.com"},
 "Action":"sts:AssumeRole","Condition":{"StringEquals":{"sts:Externalid":"vmimport"}}}]}
JSON
cat > role-policy.json <<JSON
{"Version":"2012-10-17","Statement":[
 {"Effect":"Allow","Action":["s3:GetBucketLocation","s3:GetObject","s3:ListBucket"],
  "Resource":["arn:aws:s3:::$BUCKET","arn:aws:s3:::$BUCKET/*"]},
 {"Effect":"Allow","Action":["ec2:ModifySnapshotAttribute","ec2:CopySnapshot","ec2:RegisterImage","ec2:Describe*"],
  "Resource":"*"}]}
JSON
aws iam create-role --role-name vmimport --assume-role-policy-document file://trust.json
aws iam put-role-policy --role-name vmimport --policy-name vmimport --policy-document file://role-policy.json
```

## 3. Upload the raw disk (not the .xz) to a private bucket

In us-east-1, leave out `--create-bucket-configuration`.

```sh
aws s3api create-bucket --bucket "$BUCKET" --create-bucket-configuration LocationConstraint="$AWS_REGION"
aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
aws s3 cp solnix-x86_64-ec2.raw "s3://$BUCKET/solnix-x86_64-ec2.raw"
```

## 4. Import it as an EBS snapshot

Repeat the second command until the status is `completed` (about 15 minutes);
it then prints the snapshot id.

```sh
TASK_ID=$(aws ec2 import-snapshot --description "solnix x86_64" \
  --disk-container "Format=RAW,UserBucket={S3Bucket=$BUCKET,S3Key=solnix-x86_64-ec2.raw}" \
  --query ImportTaskId --output text)
aws ec2 describe-import-snapshot-tasks --import-task-ids "$TASK_ID" \
  --query 'ImportSnapshotTasks[0].SnapshotTaskDetail.[Status,Progress,SnapshotId]' --output text
```

## 5. Register the AMI (UEFI, ENA, IMDSv2 only)

```sh
SNAP_ID=<the snap-... from step 4>
AMI_ID=$(aws ec2 register-image --name "solnix-x86_64-$(date -u +%Y%m%d%H%M)" \
  --architecture x86_64 --virtualization-type hvm --ena-support --boot-mode uefi --imds-support v2.0 \
  --root-device-name /dev/xvda \
  --block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$SNAP_ID,VolumeSize=20,VolumeType=gp3,DeleteOnTermination=true}" \
  --query ImageId --output text)
```

## 6. Launch and log in

```sh
IID=$(aws ec2 run-instances --image-id "$AMI_ID" --instance-type m5.large --key-name "$KEY_NAME" \
  --security-group-ids "$SG_ID" --subnet-id "$SUBNET_ID" --associate-public-ip-address \
  --metadata-options HttpTokens=required,HttpEndpoint=enabled \
  --query 'Instances[0].InstanceId' --output text)
aws ec2 wait instance-running --instance-ids "$IID"
IP=$(aws ec2 describe-instances --instance-ids "$IID" \
  --query 'Reservations[0].Instances[0].PublicIpAddress' --output text)
ssh -i <your-key.pem> root@"$IP"          # about two minutes after launch
```

The root pool grows to the EBS size you picked at the first boot (`zpool list`
shows it). If ssh does not answer, `aws ec2 get-console-output --latest
--instance-id "$IID"` shows the boot console.

## 7. Copy this flake to /etc/nixos and switch to it

On an image that has `solnix-generate-config` (`nixos-generate-config` is the
same tool), you can skip this file: it writes /etc/nixos (flake.nix,
configuration.nix, hardware-configuration.nix and a flake.lock pinned to the
image's revision), and `solnix-rebuild switch` then builds it:

```sh
ssh -i <your-key.pem> root@"$IP" 'solnix-generate-config && solnix-rebuild switch'
```

Otherwise the image has no /etc/nixos. Check that the image's revision is the one
`flake.nix` pins:

```sh
ssh -i <your-key.pem> root@"$IP" 'grep REVISION /etc/solnix-release; mkdir -p /etc/nixos'
```

If it prints a different rev, put that rev in `inputs.solnix.url` and run
`nix flake lock` in this directory (here, or in /etc/nixos on the instance). A different rev rebuilds the kernel from
source until the kernel is served from cache.solnix.io, and that build needs an
OpenIndiana build host (/opt/onbld), so it fails on the instance.

Edit `flake.nix` (the host name, alice's ssh key in
`openssh.authorizedKeys.keys`, your packages), then:

```sh
scp -i <your-key.pem> flake.nix flake.lock root@"$IP":/etc/nixos/
ssh -i <your-key.pem> root@"$IP" 'solnix-rebuild switch --flake /etc/nixos#example'
```

`solnix-rebuild` is nixos-rebuild's analog: every `switch` or `boot` makes a new
generation and its own ZFS boot environment (`solnix-rebuild list-generations`,
`beadm list`), and `solnix-rebuild rollback` activates the previous one at the
next boot.

## Clean up

```sh
aws ec2 terminate-instances --instance-ids "$IID"
aws ec2 deregister-image --image-id "$AMI_ID"
aws ec2 delete-snapshot --snapshot-id "$SNAP_ID"
aws s3 rm "s3://$BUCKET/solnix-x86_64-ec2.raw"
```
