#!/usr/bin/env bash
# Remote commands and JMESPath literals are single-quoted on purpose (they expand on the far side), so SC2016 is
# off for the file.
# shellcheck disable=SC2016
# account-move.sh: move the solnix fleet from one burner AWS account to the next by whole-disk snapshot share,
# keeping each builder's identity (its ssh host key) on its own disk.  Runs on werk (the operator host).
#
# This is docs/account-migration-ants-to-hound.md's recipe as one script, in the order and with the checks we
# promised infra (werk /scratch/solnix-infra-watch/out-20261202T132837-hound-plan.md):
#   - the builders one at a time: x2, then x1, then dixa; the next builder starts only after the previous one's
#     first tick in the new account.  lx7-oi-host and fvote-oi-x86 have no builder id and move independently;
#   - x2's drain starts before the decision point DECIDE_BY (2026-12-04 06:00Z), or the fallback applies (case B:
#     infra re-enrols new ids).  Once x2 is cut over, x1 and dixa follow until LAST_DRAIN (3 h before the old
#     account ends);
#   - each builder: drained between ticks and disabled in the OLD account, a final (incremental) snapshot, shared,
#     copied, registered and launched in the NEW account into a no-egress quarantine group, its builder disabled at
#     first login, and enabled only after its ed25519 host key fingerprint, nodename, hostid and `uname -v` all
#     equal the original's, read again immediately before the enable;  each builder is dark ~1-2 h (logged);
#   - the original is never running its builder at the same time as the clone (one key, one claimant), and it is
#     NOT terminated here: that is a separate, manual step once the clone has published.
#
# Usage (every step is idempotent and resumable: ids are recorded under $MOVE_DIR/<host>/):
#   account-move.sh preflight                 # both accounts; dry runs of the share and the new account's writes;
#                                             # base snapshots, the default subnet, free vCPU, sg-guard
#   account-move.sh setup-target              # key pair + solnix-ssh-<to> + solnix-quarantine-<to> in the new account
#   account-move.sh move|stage <host>         # the stage: drain -> snapshot -> share -> copy -> register ->
#                                             # quarantine launch -> identity check
#   account-move.sh stage-from-copy <host>    # the old account is gone: steps register -> identity check from the
#                                             # new account's own copy ($MOVE_DIR/<host>/snap.id, orig.id on record)
#   account-move.sh cut <host>                # identity gate -> real SG -> wrapper IP flip -> enable -> first tick
#   account-move.sh ips                       # the new public IPs, as a table to send infra
#   account-move.sh status                    # per-host stage, and the case (A ids kept / B fallback) for infra
#   account-move.sh dryrun <host>             # READ-ONLY rehearsal against the old account alone (FROM_PROFILE
#                                             # only): lookups, dry-run share/register/launch, identity + pin
#   <host> is one of: x2 x1 dixa lx7-oi-host fvote-oi-x86
#
# Environment (no defaults for the accounts: a default naming a dead account reads nothing):
#   FROM_PROFILE, TO_PROFILE   AWS profiles of the old and new account (e.g. hound and the next one)
#   TO_ACCOUNT                 the new account's 12-digit id (the snapshot share's target)
#   TO_NAME                    a short name for the new account, used in resource names (e.g. "next")
#   MOVE_DIR                   state directory (default /scratch/solnix-move-$TO_NAME)
#   REGION                     default us-west-2;  AZ default us-west-2d (the fleet's AZ, usw2-az4 in hound)
#   SUBNET                     the new account's default subnet in $AZ (preflight prints it)
#
# What it never does: copy a private key off a disk, terminate or reboot an original, touch a resource it did not
# create, open a security group to the world (every ingress rule goes through scripts/sg-guard.sh authorize).
set -euo pipefail

: "${FROM_PROFILE:?set FROM_PROFILE}"
if [ "${1:-}" = dryrun ]; then
	# The rehearsal reads the old account only; the new account is a placeholder that nothing is written to.
	TO_PROFILE=$FROM_PROFILE TO_ACCOUNT=${TO_ACCOUNT:-111111111111} TO_NAME=dryrun
fi
: "${TO_PROFILE:?set TO_PROFILE}" "${TO_ACCOUNT:?set TO_ACCOUNT}"
: "${TO_NAME:?set TO_NAME}"
REGION=${REGION:-us-west-2} AZ=${AZ:-us-west-2d}
MOVE_DIR=${MOVE_DIR:-/scratch/solnix-move-$TO_NAME}
REPO=${REPO:-/home/gburd/ws/solnix}
CIDRS=$REPO/scripts/operator-cidrs.txt
OWNER=${OWNER:-move-$TO_NAME}
KEYNAME=$OWNER-$(date -u +%Y%m%d)
TAGS="{Key=Project,Value=solnix},{Key=Owner,Value=$OWNER}"
mkdir -p "$MOVE_DIR"

from() { AWS_PROFILE=$FROM_PROFILE timeout 300 aws --no-cli-pager --region "$REGION" "$@"; }
to() { AWS_PROFILE=$TO_PROFILE timeout 300 aws --no-cli-pager --region "$REGION" "$@"; }
log() { echo "$(date -u +%FT%TZ) ${H:-all}: $*" | tee -a "$MOVE_DIR/move.log" >&2; }
die() { log "STOP: $*"; exit 1; }

# The fleet: name, arch, root device, instance type, the werk wrapper's IP file and known_hosts, has a builder.
# The wrapper is how the original (and after the cut, the clone) is reached; its IP file is what the cut flips.
host_row() {
	case $1 in
	lx7-oi-host) echo "lx7-oi-host x86_64 /dev/xvda c5.9xlarge /scratch/solnix-lx7/oi.ip /scratch/solnix-lx7/oi.known_hosts no" ;;
	x2) echo "x2 x86_64 /dev/xvda m5.4xlarge /scratch/solnix-dixi1/x2.ip /scratch/solnix-dixi1/x2.known_hosts yes" ;;
	x1) echo "x1 x86_64 /dev/xvda m5.8xlarge /scratch/solnix-dixi1/x1.ip /scratch/solnix-dixi1/x1.known_hosts yes" ;;
	dixa) echo "dixa arm64 /dev/sda1 m6g.4xlarge /scratch/solnix-dixa1/dixa.ip /scratch/solnix-dixa1/dixa.known_hosts yes" ;;
	fvote-oi-x86) echo "fvote-oi-x86 x86_64 /dev/xvda m5.2xlarge /scratch/solnix-fanout1/fvote2/aws/i.ip /scratch/solnix-fanout1/fvote2/known_hosts no" ;;
	*) return 1 ;;
	esac
}
# The order we promised infra: x2, then x1, then dixa.  A builder may start only when the one before it is cut over
# (its CUT file exists).  lx7 and fvote carry no builder id and are not in the chain: move them when convenient.
BUILDERS="x2 x1 dixa"
ORDER="$BUILDERS lx7-oi-host fvote-oi-x86"
# The decision point we promised infra: the first builder (x2) starts draining before it, or not at all, and infra
# hears case A or B by then.  The ones after it may still go until LAST_DRAIN, which leaves ~3 h for the final
# snapshot, copy, quarantine boot and cut before the old account ends.  FORCE_LATE=1 overrides both.
DECIDE_BY=${DECIDE_BY:-2026-12-04T06:00:00Z}
LAST_DRAIN=${LAST_DRAIN:-2026-12-04T10:20:00Z}

# Run a command as root on the ORIGINAL through its werk wrapper.
orig_sh() {
	case $H in
	x1 | x2) T=${T:-120} sh /scratch/solnix-dixi1/as.sh "${H#x}" "$@" ;;
	dixa) T=${T:-120} sh /scratch/solnix-dixa1/as.sh "$@" ;;
	lx7-oi-host) T=${T:-120} sh /scratch/solnix-lx7/oi.sh "$@" ;;
	fvote-oi-x86) T=${T:-120} sh /scratch/solnix-fanout1/fvote2/v.sh "$@" ;;
	esac
}
# The key the original's wrapper uses (root's authorized_keys travels on the disk, so it works on the clone too).
wrapper_key() {
	case $H in
	x1 | x2) echo "$HOME/.ssh/solnix-dixi1-20261120" ;;
	dixa) echo "$HOME/.ssh/solnix-breakfast-20261120" ;;
	lx7-oi-host) echo "$HOME/.ssh/solnix-lx6-20261120" ;;
	fvote-oi-x86) echo "$HOME/.ssh/solnix-fvote2-20261128" ;;
	esac
}
# Run a command as root on the ORIGINAL at the address 'move' recorded ($D/orig.ip), not through the wrapper: once the
# cut has flipped the wrapper's IP file, the wrapper reaches the clone, and a resumed cut must still see the original.
orig_at() {
	timeout -s KILL "${T:-120}" ssh -o ControlMaster=no -o ControlPath=none -i "$(wrapper_key)" -o IdentitiesOnly=yes \
		-o BatchMode=yes -o UserKnownHostsFile="$KH" -o StrictHostKeyChecking=yes -o ConnectTimeout=15 \
		"root@$(cat "$D/orig.ip")" "$@"
}
# Run a command as root on the CLONE.  known_hosts holds the ORIGINAL's host key at the clone's address, so ssh
# refuses a clone whose key differs: that is the first identity check, and it happens on every connection.
clone_sh() {
	timeout -s KILL "${T:-120}" ssh -o ControlMaster=no -o ControlPath=none -i "$(wrapper_key)" -o IdentitiesOnly=yes \
		-o BatchMode=yes -o UserKnownHostsFile="$D/known_hosts" -o StrictHostKeyChecking=yes -o ConnectTimeout=15 \
		"root@$(cat "$D/new.ip")" "$@"
}

# pin_line ADDR: the wrapper's last ed25519 known_hosts line for ADDR (plain, [ADDR]:port, or a host list), or
# for fvote's HostKeyAlias.  One awk, so a pattern with no match can't fail the pipeline under pipefail.
pin_line() {
	awk -v a="$1" '$2 == "ssh-ed25519" {
		n = split($1, h, ",")
		for (i = 1; i <= n; i++) if (h[i] == a || substr(h[i], 1, length(a) + 2) == ("[" a "]") || h[i] == "fvote-oi-x86-hound") { l = $0; break }
	} END { if (l != "") print l }' "$KH"
}
# The identity line: nodename, uname -v, hostid, ed25519 host key fingerprint.  Infra's plan names exactly these four.
ID_CMD='echo $(uname -n) $(uname -v) $(hostid) $(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | cut -d" " -f2)'
# Builder state: enabled flag, SMF state, number of builder loops.  "false disabled 0" = off.
ST_CMD='echo $(svcprop -C -p general/enabled site/solnix-builder:default) $(svcs -H -o state site/solnix-builder) $(ps -eo args | grep -c "^ksh93 /var/lib/solnix/solnix-builder.sh")'
# Between ticks: one builder loop, no nix build/store child, no publish slot in flight.
IDLE_CMD='echo $(ps -eo args | grep -c "^ksh93 /var/lib/solnix/solnix-builder.sh") $(ps -eo args | grep -cE "^(/[^ ]*/)?(nix-store|nix build|nix-build|nix-daemon .*--stdio)( |$)|cache-submit\.py") $(ls -d /var/lib/solnix/builder/pub/slot.* 2>/dev/null | wc -l | tr -d " ")'

snap_state() { "$1" ec2 describe-snapshots --snapshot-ids "$2" --query 'Snapshots[0].[State,Progress]' --output text 2> /dev/null || echo "unknown ?"; }
# dry_ok from|to <aws args...>: run the call with --dry-run; 0 if EC2 answered DryRunOperation ("would have
# succeeded").  The CLI exits non-zero on that answer, so the output is captured before it is read.
dry_ok() {
	local out
	out=$("$1" "${@:2}" --dry-run 2>&1) || :
	case $out in *DryRunOperation*) return 0 ;; esac
	echo "$out" | grep -o 'An error occurred.*' | cut -c1-200 >&2
	return 1
}
wait_snap() {	# wait_snap from|to <snap-id> <label>: poll every 15 s; returns 1 on state error.
	local s
	while :; do
		s=$(snap_state "$1" "$2")
		case $s in completed*) return 0 ;; error*) log "$3 $2 is in state error"; return 1 ;; esac
		echo "$(date -u +%TZ) $s" > "$D/$3.progress"
		sleep 15
	done
}

cmd_preflight() {
	local a b
	a=$(AWS_PROFILE=$FROM_PROFILE timeout 60 aws sts get-caller-identity --query Account --output text) || die "old account unreadable"
	b=$(AWS_PROFILE=$TO_PROFILE timeout 60 aws sts get-caller-identity --query Account --output text) || die "new account unreadable"
	[ "$b" = "$TO_ACCOUNT" ] || die "TO_PROFILE is account $b, not TO_ACCOUNT $TO_ACCOUNT"
	[ "$a" != "$b" ] || die "FROM and TO are the same account"
	log "old $a, new $b"
	# The snapshot share is the move.  Prove the old account may share (dry run) before anything else.
	dry_ok from ec2 modify-snapshot-attribute --snapshot-id "$(from ec2 describe-snapshots --owner-ids self \
		--filters Name=tag:Purpose,Values=migration-base --query 'Snapshots[0].SnapshotId' --output text)" \
		--attribute createVolumePermission --operation-type add --user-ids "$b" ||
		die "the old account cannot share snapshots (modify-snapshot-attribute dry run refused)"
	log "snapshot share: allowed (dry run)"
	from ec2 describe-snapshots --owner-ids self --filters Name=tag:Purpose,Values=migration-base \
		--query 'Snapshots[].[SnapshotId,State,Progress,Tags[?Key==`Name`]|[0].Value]' --output text | sed 's/^/  base /' >&2
	# The new account's side: a default subnet in $AZ, and the writes 'setup-target' and 'move' make there, as dry
	# runs.  copy-snapshot and register-image take a public Amazon snapshot as a stand-in (the share doesn't exist
	# yet); run-instances takes AL2023 of each arch through SSM at the largest x86 type and the arm64 type.
	local sub vpc pub need have
	read -r sub vpc <<< "$(to ec2 describe-subnets --filters "Name=availability-zone,Values=$AZ" \
		Name=default-for-az,Values=true --query 'Subnets[0].[SubnetId,VpcId]' --output text)"
	case $sub in subnet-*) ;; *) die "the new account has no default subnet in $AZ (set AZ, or create the default VPC)" ;; esac
	log "subnet $sub (vpc $vpc) in $AZ: export SUBNET=$sub"
	pub=$(to ec2 describe-snapshots --owner-ids amazon --restorable-by-user-ids all --max-items 1 \
		--query 'Snapshots[0].SnapshotId' --output text | head -1)
	dry_ok to ec2 copy-snapshot --source-region "$REGION" --source-snapshot-id "$pub" || die "new account: copy-snapshot refused"
	dry_ok to ec2 register-image --name preflight-dryrun --architecture x86_64 --boot-mode uefi --ena-support \
		--virtualization-type hvm --imds-support v2.0 --root-device-name /dev/xvda \
		--block-device-mappings "DeviceName=/dev/xvda,Ebs={SnapshotId=$pub,VolumeType=gp3,DeleteOnTermination=true}" ||
		die "new account: register-image refused"
	dry_ok to ec2 run-instances --image-id resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64 \
		--instance-type c5.9xlarge --subnet-id "$sub" --associate-public-ip-address \
		--metadata-options HttpTokens=required,HttpEndpoint=enabled || die "new account: run-instances c5.9xlarge refused"
	dry_ok to ec2 run-instances --image-id resolve:ssm:/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64 \
		--instance-type m6g.4xlarge --subnet-id "$sub" --associate-public-ip-address \
		--metadata-options HttpTokens=required,HttpEndpoint=enabled || die "new account: run-instances m6g.4xlarge refused"
	dry_ok to ec2 create-key-pair --key-name preflight-dryrun --key-type ed25519 || die "new account: create-key-pair refused"
	dry_ok to ec2 create-security-group --group-name preflight-dryrun --description preflight --vpc-id "$vpc" ||
		die "new account: create-security-group refused"
	log "new account: copy-snapshot, register-image, run-instances (x86_64, arm64), key pair, SG: allowed (dry run)"
	# Free standard vCPU in the new account against the whole fleet (x2 16 + x1 32 + dixa 16 + lx7 36 + fvote 8).
	# Burner accounts are shared with other tenants, so what is running already counts.
	need=108
	have=$(to service-quotas get-service-quota --service-code ec2 --quota-code L-1216C47A --query 'Quota.Value' \
		--output text | cut -d. -f1)
	have=$((have - $(to ec2 describe-instances --filters Name=instance-state-name,Values=pending,running \
		--query 'Reservations[].Instances[].[CpuOptions.CoreCount,CpuOptions.ThreadsPerCore]' --output text |
		awk '{ n += $1 * $2 } END { print n + 0 }')))
	[ "$have" -ge "$need" ] || die "new account: $have standard vCPU free, the fleet needs $need"
	log "new account: $have standard vCPU free (the fleet needs $need)"
	[ -s "$CIDRS" ] || die "no $CIDRS (the operator networks for the ssh rule)"
	AWS_PROFILE=$TO_PROFILE timeout 300 bash "$REPO/scripts/sg-guard.sh" preflight "$REGION" >&2 || die "sg-guard preflight failed"
	log "preflight OK"
}

cmd_setup_target() {
	local sg q cidr
	# 1. The move's own launch key.  Its private half stays on werk.  The solnix hosts' metadata agents add it beside
	#    the keys already on their disks; the OI hosts' agents are disabled, so they keep using their own keys.
	if [ ! -s "$MOVE_DIR/key.name" ]; then
		umask 077
		to ec2 create-key-pair --key-name "$KEYNAME" --key-type ed25519 \
			--tag-specifications "ResourceType=key-pair,Tags=[$TAGS]" --query KeyMaterial --output text \
			> "$HOME/.ssh/$KEYNAME"
		echo "$KEYNAME" > "$MOVE_DIR/key.name"
		log "key pair $KEYNAME (private half $HOME/.ssh/$KEYNAME)"
	fi
	# 2. solnix-ssh-<to>: tcp/22 from every operator network plus werk's /32, through sg-guard only.
	#    solnix-quarantine-<to>: the same ingress, the default egress rule revoked (no egress at all).
	#    A group counts as set up only when sg-<kind>.done exists: a rerun after a failure finds the group by its
	#    recorded id, adds the rules it lacks, and revokes egress if any is left.
	local me have
	me=$(curl -s -m 10 https://checkip.amazonaws.com)
	case $me in [0-9]*.*.*.*) ;; *) die "werk's public address unknown (checkip answered '$me')" ;; esac
	for kind in ssh quarantine; do
		[ -e "$MOVE_DIR/sg-$kind.done" ] && continue
		if [ ! -s "$MOVE_DIR/sg-$kind.id" ]; then
			to ec2 create-security-group --group-name "solnix-$kind-$TO_NAME" \
				--description "solnix $kind: tcp/22 from the operator networks" \
				--vpc-id "$(to ec2 describe-subnets --subnet-ids "$SUBNET" --query 'Subnets[0].VpcId' --output text)" \
				--tag-specifications "ResourceType=security-group,Tags=[$TAGS]" --query GroupId --output text \
				> "$MOVE_DIR/sg-$kind.id"
		fi
		sg=$(cat "$MOVE_DIR/sg-$kind.id")
		have=$(to ec2 describe-security-groups --group-ids "$sg" --query \
			'SecurityGroups[0].IpPermissions[].[IpRanges[].CidrIp,Ipv6Ranges[].CidrIpv6][][]' --output text | tr '\t' '\n')
		{ grep -v -E '^\s*(#|$)' "$CIDRS" | awk '{print $1}'; echo "$me/32"; } |
			while read -r cidr; do
				grep -qxF "$cidr" <<< "$have" && continue
				AWS_PROFILE=$TO_PROFILE bash "$REPO/scripts/sg-guard.sh" authorize "$REGION" "$sg" tcp 22 "$cidr" >&2
			done
		if [ "$kind" = quarantine ]; then
			q=$(to ec2 describe-security-groups --group-ids "$sg" --query 'length(SecurityGroups[0].IpPermissionsEgress)' --output text)
			[ "$q" = 0 ] || to ec2 revoke-security-group-egress --group-id "$sg" --ip-permissions \
				'IpProtocol=-1,IpRanges=[{CidrIp=0.0.0.0/0}]' > /dev/null
			q=$(to ec2 describe-security-groups --group-ids "$sg" --query 'length(SecurityGroups[0].IpPermissionsEgress)' --output text)
			[ "$q" = 0 ] || die "quarantine $sg still has $q egress rules"
		fi
		touch "$MOVE_DIR/sg-$kind.done"
		log "SG solnix-$kind-$TO_NAME $sg"
	done
	AWS_PROFILE=$TO_PROFILE bash "$REPO/scripts/sg-guard.sh" audit "$REGION" >&2 || die "sg-guard audit not CLEAN"
	log "setup-target OK"
}

# Drain the original's builder between ticks, disable it persistently, and check it is off.  <= 40 min.
drain() {
	local n
	# A rerun after a disable whose check failed: the builder is already off, and the idle probe would never see
	# its one loop again.
	if [ "$(T=60 orig_sh "$ST_CMD")" = "false disabled 0" ]; then
		date -u +%FT%TZ > "$D/orig-disabled.at"
		log "original builder already DISABLED (recorded at $(cat "$D/orig-disabled.at"))"
		return 0
	fi
	for _ in $(seq 1 120); do
		n=$(T=60 orig_sh "$IDLE_CMD" 2> /dev/null || echo "?")
		if [ "$n" = "1 0 0" ]; then
			sleep 20
			n=$(T=60 orig_sh "$IDLE_CMD" 2> /dev/null || echo "?")
			if [ "$n" = "1 0 0" ]; then
				T=60 orig_sh 'svcadm disable -s site/solnix-builder; sleep 2'
				[ "$(T=60 orig_sh "$ST_CMD")" = "false disabled 0" ] || die "original builder not off after disable"
				date -u +%FT%TZ > "$D/orig-disabled.at"
				log "original builder drained and DISABLED at $(cat "$D/orig-disabled.at")"
				return 0
			fi
		fi
		log "original busy ($n); retry in 20 s"
		sleep 20
	done
	die "drain timeout (40 min): the original is still building; it was NOT disabled"
}

# The start of every stage: the host's row, its state directory, the builder order and the stage markers.  Sets H,
# AR, RD, TY, IPF, KH, BLD, D and prev for the caller; returns 1 when the host is already staged.
stage_prep() {
	H=$1
	host_row "$H" > /dev/null || die "unknown host $H"
	read -r _ AR RD TY IPF KH BLD <<< "$(host_row "$H")"
	D=$MOVE_DIR/$H
	mkdir -p "$D"
	# Builders one at a time, in the promised order x2 -> x1 -> dixa.
	prev=""
	if [ "$BLD" = yes ]; then
		for h in $BUILDERS; do [ "$h" = "$H" ] && break; prev=$h; done
		[ -z "$prev" ] || [ -e "$MOVE_DIR/$prev/CUT" ] || die "$prev is not cut over yet (builder order: $BUILDERS)"
	fi

	# Once cut, the wrapper reaches the clone: a second 'move' would disable the published clone's builder.
	[ ! -e "$D/CUT" ] || die "$H is already cut over"
	# Staged already: a rerun would turn the clone's builder off again (step 8), after 'cut' may have enabled it.
	if [ -e "$D/MOVED" ]; then
		log "already staged (identity checked): run 'cut $H'"
		return 1
	fi
}

cmd_move() {
	stage_prep "$1" || return 0
	# 1. The original's identity, read now, through its wrapper (whose known_hosts pins its key), and its address
	#    (the cut reads the original there after it has flipped the wrapper to the clone).
	[ -s "$D/orig.ip" ] || cp "$IPF" "$D/orig.ip"
	if [ ! -s "$D/orig.id" ]; then
		[ "$H" = fvote-oi-x86 ] || T=60 orig_sh "$ID_CMD" > "$D/orig.id"
		[ "$H" != fvote-oi-x86 ] || from ec2 describe-instances --filters Name=tag:Name,Values=fvote-oi-x86 \
			--query 'Reservations[0].Instances[0].State.Name' --output text > "$D/orig.state"
		log "original: $(cat "$D/orig.id" 2> /dev/null || cat "$D/orig.state")"
	fi
	# 2. Builder hosts: drain + disable in the old account first, so the final snapshot boots with its builder off.
	#    x2 not after the decision point, the others not after LAST_DRAIN: a builder disabled too late may end with
	#    the old account and no clone.
	if [ "$BLD" = yes ] && [ ! -s "$D/orig-disabled.at" ]; then
		local gate=$LAST_DRAIN
		[ -n "$prev" ] || gate=$DECIDE_BY
		[ "$(date -u +%s)" -lt "$(date -u -d "$gate" +%s)" ] || [ "${FORCE_LATE:-0}" = 1 ] ||
			die "past $gate: not draining $H (the fallback applies; FORCE_LATE=1 overrides)"
		drain
	fi
	# 3. The final snapshot.  The 12:59Z migration-base snapshot makes it incremental: minutes, not hours.
	local vol iid
	iid=$(from ec2 describe-instances --filters "Name=tag:Name,Values=$H" Name=tag:Project,Values=solnix \
		Name=instance-state-name,Values=running,stopped --query 'Reservations[0].Instances[0].InstanceId' --output text)
	vol=$(from ec2 describe-instances --instance-ids "$iid" --query 'Reservations[0].Instances[0].BlockDeviceMappings[0].Ebs.VolumeId' --output text)
	if [ ! -s "$D/src.id" ]; then
		from ec2 create-snapshot --volume-id "$vol" --description "final snapshot of $H ($vol) for the move to $TO_NAME" \
			--tag-specifications "ResourceType=snapshot,Tags=[$TAGS,{Key=Name,Value=$H-final-$TO_NAME},{Key=Purpose,Value=migration-final}]" \
			--query SnapshotId --output text > "$D/src.id"
		log "final snapshot $(cat "$D/src.id") of $vol (instance $iid) started"
	fi
	SRC=$(cat "$D/src.id")
	# 4. Share it while pending (accepted at once), then wait for it to complete: a copy of a pending source fails.
	from ec2 modify-snapshot-attribute --snapshot-id "$SRC" --attribute createVolumePermission --operation-type add \
		--user-ids "$TO_ACCOUNT"
	wait_snap from "$SRC" src || die "the final snapshot failed"
	log "final snapshot $SRC completed and shared"
	# 5. Copy into the new account (register-image refuses a snapshot it doesn't own).  Retry a copy that errors.
	for try in 1 2 3; do
		if [ ! -s "$D/snap.id" ]; then
			to ec2 copy-snapshot --source-region "$REGION" --source-snapshot-id "$SRC" \
				--description "copy of $SRC ($H) from the old account" \
				--tag-specifications "ResourceType=snapshot,Tags=[$TAGS,{Key=Name,Value=$H-$TO_NAME}]" \
				--query SnapshotId --output text > "$D/snap.id"
			log "copy $(cat "$D/snap.id") started"
		fi
		wait_snap to "$(cat "$D/snap.id")" copy && break
		to ec2 delete-snapshot --snapshot-id "$(cat "$D/snap.id")" || :
		mv "$D/snap.id" "$D/snap.id.error$try"
	done
	[ -s "$D/snap.id" ] || die "no completed copy after 3 tries"
	S=$(cat "$D/snap.id")
	stage_clone
}

# Steps 6-9 of a stage, all in the new account: register the copy S, launch it into quarantine, turn its builder
# off at first login and check its identity against $D/orig.id.  Uses the caller's H, AR, RD, TY, KH, BLD, D and S.
stage_clone() {
	# 6. Register (uefi, ena, IMDSv2 only) and launch into quarantine (ssh in, no egress).
	if [ ! -s "$D/ami.id" ]; then
		to ec2 register-image --name "$H-$TO_NAME-$(date -u +%Y%m%dT%H%MZ)" --architecture "$AR" --boot-mode uefi \
			--ena-support --virtualization-type hvm --imds-support v2.0 --root-device-name "$RD" \
			--block-device-mappings "DeviceName=$RD,Ebs={SnapshotId=$S,VolumeType=gp3,DeleteOnTermination=true}" \
			--tag-specifications "ResourceType=image,Tags=[$TAGS,{Key=Name,Value=$H-$TO_NAME}]" \
			--query ImageId --output text > "$D/ami.id"
		log "AMI $(cat "$D/ami.id")"
	fi
	if [ ! -s "$D/new.id" ]; then
		AWS_PROFILE=$TO_PROFILE bash "$REPO/scripts/sg-guard.sh" preflight "$REGION" > "$D/preflight.out" 2>&1 ||
			die "sg-guard preflight failed ($D/preflight.out)"
		to ec2 run-instances --image-id "$(cat "$D/ami.id")" --instance-type "$TY" --subnet-id "$SUBNET" \
			--security-group-ids "$(cat "$MOVE_DIR/sg-quarantine.id")" --associate-public-ip-address \
			--key-name "$(cat "$MOVE_DIR/key.name")" --metadata-options HttpTokens=required,HttpEndpoint=enabled \
			--tag-specifications "ResourceType=instance,Tags=[$TAGS,{Key=Name,Value=$H}]" \
			"ResourceType=volume,Tags=[$TAGS,{Key=Name,Value=$H}]" --query 'Instances[0].InstanceId' --output text > "$D/new.id"
		log "launched $(cat "$D/new.id") into quarantine"
	fi
	to ec2 wait instance-running --instance-ids "$(cat "$D/new.id")"
	to ec2 describe-instances --instance-ids "$(cat "$D/new.id")" \
		--query 'Reservations[0].Instances[0].PublicIpAddress' --output text > "$D/new.ip"
	# 7. Pin the ORIGINAL's host key at the clone's address, then first contact (an OI first boot takes ~11 min).
	# The wrapper's known_hosts line for the original's current address (fvote's wrapper uses a HostKeyAlias).
	local cur
	cur=$(cat "$D/orig.ip")
	pin_line "$cur" | awk -v ip="$(cat "$D/new.ip")" '{ $1 = ip; print }' > "$D/known_hosts"
	[ -s "$D/known_hosts" ] || die "no pinned ed25519 key for $cur in $KH"
	local ok=""
	for _ in $(seq 1 80); do T=30 clone_sh true 2> /dev/null && { ok=1; break; }; sleep 15; done
	[ -n "$ok" ] || die "no ssh to the clone at $(cat "$D/new.ip") after 20 min (the host key must be the original's)"
	# 8. Builder off on the clone, in the same command as the first state read (a disk taken before the drain boots
	#    with its builder enabled; in quarantine it can't reach the queue, but it must not run either way).
	if [ "$BLD" = yes ]; then
		T=90 clone_sh "$ST_CMD; svcadm disable site/solnix-builder; sleep 8; $ST_CMD" > "$D/builder.st"
		log "clone builder at first login: $(head -1 "$D/builder.st"); now: $(tail -1 "$D/builder.st") (want false disabled 0)"
	fi
	# 9. The identity gate.  A host whose original is stopped (fvote) gets only the host-key check (ssh above).
	T=60 clone_sh "$ID_CMD" > "$D/clone.id"
	log "clone: $(cat "$D/clone.id")"
	if [ -s "$D/orig.id" ]; then
		if cmp -s "$D/orig.id" "$D/clone.id"; then log "IDENTITY MATCH"; else die "IDENTITY DIFFERS: orig $(cat "$D/orig.id")"; fi
	else
		log "HOST KEY MATCH (ssh accepted the original's key; original not running)"
	fi
	touch "$D/MOVED"
}

# The stage when the old account is gone (its credentials ended before the final snapshots completed): from a
# snapshot the NEW account already owns ($D/snap.id), checked against the identity on record ($D/orig.id, written by
# the operator from the record of the original; fvote has none and gets the host-key check only).  Neither the old
# account nor the original may still answer: one key, one claimant.
cmd_stage_from_copy() {
	stage_prep "$1" || return 0
	[ -s "$D/snap.id" ] || die "no $D/snap.id: write the new account's copy of the snapshot there"
	[ "$H" = fvote-oi-x86 ] || [ -s "$D/orig.id" ] || die "no $D/orig.id: write the identity on record there"
	S=$(cat "$D/snap.id")
	local own st
	read -r own st <<< "$(to ec2 describe-snapshots --snapshot-ids "$S" --query 'Snapshots[0].[OwnerId,State]' --output text)"
	[ "$own $st" = "$TO_ACCOUNT completed" ] || die "$S is '$own $st', not a completed snapshot of $TO_ACCOUNT"
	# The original's address and its pinned key come from its wrapper, which still names the old account's host.
	[ -s "$D/orig.ip" ] || cp "$IPF" "$D/orig.ip"
	if [ ! -s "$D/orig-gone.at" ]; then
		if AWS_PROFILE=$FROM_PROFILE timeout 60 aws sts get-caller-identity > /dev/null 2>&1; then
			die "the old account $FROM_PROFILE still answers: use 'stage $H'"
		fi
		if T=30 orig_sh true 2> /dev/null; then die "the original still answers at $(cat "$D/orig.ip")"; fi
		date -u +%FT%TZ > "$D/orig-gone.at"
		log "old account and original ($(cat "$D/orig.ip")) unreachable at $(cat "$D/orig-gone.at"); staging from $S"
	fi
	stage_clone
}

cmd_cut() {
	H=$1
	host_row "$H" > /dev/null || die "unknown host $H"
	read -r _ _ _ _ IPF KH BLD <<< "$(host_row "$H")"
	D=$MOVE_DIR/$H
	[ -e "$D/MOVED" ] || die "run 'move $H' first"
	grep -qE "$H: (IDENTITY MATCH|HOST KEY MATCH)" "$MOVE_DIR/move.log" || die "no identity match logged for $H"
	[ ! -e "$D/CUT" ] || die "$H is already cut over"
	if [ "$BLD" = yes ]; then
		if [ -s "$D/orig-gone.at" ]; then
			if T=30 orig_at true 2> /dev/null; then die "the ORIGINAL answers at $(cat "$D/orig.ip") again"; fi
		else
			[ -s "$D/orig-disabled.at" ] || die "the original's builder was not recorded as disabled"
			[ "$(T=60 orig_at "$ST_CMD")" = "false disabled 0" ] || die "the ORIGINAL's builder is running again"
		fi
		# A rerun after the enable (no plan line in time) goes straight back to watching the tick.
		[ -s "$D/enabled.at" ] || [ "$(T=60 clone_sh "$ST_CMD")" = "false disabled 0" ] || die "the clone's builder is not off"
	fi
	# Real SG, then flip the werk wrapper (old IP file kept as .pre-$TO_NAME; the scanned key must be the original's).
	to ec2 modify-instance-attribute --instance-id "$(cat "$D/new.id")" --groups "$(cat "$MOVE_DIR/sg-ssh.id")"
	local ip want got
	ip=$(cat "$D/new.ip")
	want=$(awk '{print $NF}' "$D/clone.id")
	ssh-keyscan -T 15 -t ed25519 "$ip" 2> /dev/null > "$D/scan"
	got=$(ssh-keygen -lf "$D/scan" | cut -d' ' -f2)
	[ "$got" = "$want" ] || die "scanned key $got differs from the clone's $want"
	[ -e "$IPF.pre-$TO_NAME" ] || cp -p "$IPF" "$IPF.pre-$TO_NAME"
	[ -e "$KH.pre-$TO_NAME" ] || cp -p "$KH" "$KH.pre-$TO_NAME"
	# fvote's wrapper pins its key under a HostKeyAlias, so only its IP file changes.
	[ "$H" = fvote-oi-x86 ] || grep -qF "$ip " "$KH" || cat "$D/scan" >> "$KH"
	echo "$ip" > "$IPF"
	log "SG -> solnix-ssh-$TO_NAME; wrapper $IPF -> $ip"
	if [ "$BLD" = no ]; then
		touch "$D/CUT"
		log "no builder: cut over"
		return 0
	fi
	# Enable the clone's builder and watch its first tick: the egress POST names the old address, the server
	# answers 400 with `seen`, the retry gets 200; then eval and plan.  <= 30 min.  The identity is read once more
	# now, on the real SG, so the enable follows a check of the very host it enables.
	local e
	if [ ! -s "$D/enabled.at" ]; then
		T=60 clone_sh "$ID_CMD" > "$D/clone.id.cut"
		cmp -s "$D/orig.id" "$D/clone.id.cut" || die "IDENTITY DIFFERS at the cut: clone $(cat "$D/clone.id.cut")"
		log "IDENTITY MATCH at the cut (nodename, uname -v, hostid, ed25519 fingerprint)"
		e=$(date -u +%FT%TZ)
		T=60 clone_sh 'svcadm enable site/solnix-builder; sleep 5; svcs -H site/solnix-builder' | tee -a "$D/cut.log"
		echo "$e" > "$D/enabled.at"
		log "builder ENABLED on the clone at $e"
	fi
	e=$(cat "$D/enabled.at")
	for _ in $(seq 1 60); do
		sleep 30
		T=60 clone_sh "nawk '\$1 >= \"$e\"' /var/svc/log/site-solnix-builder:default.log | cut -c1-260" > "$D/tick.txt" || :
		grep -q 'builder: plan:' "$D/tick.txt" && break
	done
	grep -E 'builder: (egress|eval|plan)' "$D/tick.txt" | head -8 | sed 's/^/    /' | tee -a "$D/cut.log" >&2
	grep -q 'builder: plan:' "$D/tick.txt" || die "no plan line in 30 min after the enable ($D/tick.txt)"
	touch "$D/CUT"
	local since=$D/orig-disabled.at
	[ -s "$since" ] || since=$D/orig-gone.at
	log "cut over: first tick done; dark $(( ($(date -u +%s) - $(date -u -d "$(cat "$since")" +%s)) / 60 )) min (since ${since##*/})"
}

cmd_ips() {
	# The table for infra: builder id (= the nodename, which builder.env's BUILDER_PUBLISH_ID equals), the new
	# public address, and when the builder came up.  lx7 has no builder id; fvote's is its vote-only id.
	local h id bld
	printf 'host\tbuilder id\tnew public IPv4\tcut over\n'
	for h in $ORDER; do
		D=$MOVE_DIR/$h
		[ -s "$D/new.ip" ] || continue
		read -r _ _ _ _ _ _ bld <<< "$(host_row "$h")"
		id=-
		[ "$bld" = no ] || id=$(awk '{print $1}' "$D/clone.id")
		[ "$h" != fvote-oi-x86 ] || id=fvote-oi-x86-20261128
		printf '%s\t%s\t%s\t%s\n' "$h" "$id" "$(cat "$D/new.ip")" \
			"$(if [ -e "$D/CUT" ]; then TZ=UTC date -r "$D/CUT" +%FT%TZ; else echo "not yet"; fi)"
	done
}

cmd_status() {
	# Where each host stands, and which case to tell infra at the decision point: A (ids kept) once x2 was
	# drained before DECIDE_BY, B (fallback: new ids to enrol) if it was not.
	local h st n=0
	for h in $ORDER; do
		D=$MOVE_DIR/$h st="not started"
		[ ! -s "$D/orig-disabled.at" ] || st="drained + disabled at $(cat "$D/orig-disabled.at")"
		[ ! -s "$D/src.id" ] || st="final snapshot $(cat "$D/src.id")"
		[ ! -e "$D/MOVED" ] || st="in quarantine, identity checked"
		if [ -e "$D/CUT" ]; then
			st="CUT OVER"
			case " $BUILDERS " in *" $h "*) n=$((n + 1)) ;; esac
		fi
		printf '%-13s %s\n' "$h" "$st"
	done
	local x2at=$MOVE_DIR/x2/orig-disabled.at
	if [ "$n" = 3 ]; then
		echo "CASE A: ids kept (x2, x1, dixa cut over in the new account with their own host keys)"
	elif [ -s "$MOVE_DIR/x2/orig-gone.at" ]; then
		echo "CASE A in progress, from copies: $n of 3 builders cut over"
	elif [ -s "$x2at" ] && [ "$(date -u -d "$(cat "$x2at")" +%s)" -lt "$(date -u -d "$DECIDE_BY" +%s)" ]; then
		echo "CASE A in progress: $n of 3 builders cut over (x2 drained before $DECIDE_BY)"
	elif [ "$(date -u +%s)" -lt "$(date -u -d "$DECIDE_BY" +%s)" ]; then
		echo "undecided: x2 not drained yet; the decision point is $DECIDE_BY"
	else
		echo "CASE B (fallback): x2 was not drained before $DECIDE_BY; infra enrols new ids"
	fi
}

# The rehearsal: everything 'move' and 'cut' would check, against the old account alone, without a write.  EC2
# calls are --dry-run; the host is only read (identity, builder state, idleness), through its own wrapper and
# through the pinned-key path the clone will use (here pointed at the original's own address).
cmd_dryrun() {
	H=$1
	host_row "$H" > /dev/null || die "unknown host $H"
	read -r _ AR RD TY IPF KH BLD <<< "$(host_row "$H")"
	D=$MOVE_DIR/$H
	mkdir -p "$D"
	local iid vol ami base sub cur fails=0
	fail() { log "DRYRUN FAIL: $*"; fails=$((fails + 1)); }
	# 1. The original and its root volume, as 'move' finds them; the base snapshot of that volume.
	read -r iid vol ami <<< "$(from ec2 describe-instances --filters "Name=tag:Name,Values=$H" \
		Name=tag:Project,Values=solnix Name=instance-state-name,Values=running,stopped --query \
		'Reservations[0].Instances[0].[InstanceId,BlockDeviceMappings[0].Ebs.VolumeId,ImageId]' --output text)"
	log "original $iid root $vol (from $ami)"
	base=$(from ec2 describe-snapshots --owner-ids self --filters "Name=volume-id,Values=$vol" \
		Name=tag:Purpose,Values=migration-base Name=status,Values=completed --query 'Snapshots[0].SnapshotId' --output text)
	[ "$base" != None ] || fail "no completed migration-base snapshot of $vol"
	log "base snapshot $base"
	# 2. Each EC2 write the move makes, as a dry run.
	dry_ok from ec2 create-snapshot --volume-id "$vol" || fail "create-snapshot"
	dry_ok from ec2 modify-snapshot-attribute --snapshot-id "$base" --attribute createVolumePermission \
		--operation-type add --user-ids "$TO_ACCOUNT" || fail "share"
	dry_ok to ec2 copy-snapshot --source-region "$REGION" --source-snapshot-id "$base" || fail "copy-snapshot"
	dry_ok to ec2 register-image --name "$H-dryrun" --architecture "$AR" --boot-mode uefi --ena-support \
		--virtualization-type hvm --imds-support v2.0 --root-device-name "$RD" \
		--block-device-mappings "DeviceName=$RD,Ebs={SnapshotId=$base,VolumeType=gp3,DeleteOnTermination=true}" ||
		fail "register-image"
	sub=$(from ec2 describe-subnets --filters "Name=availability-zone,Values=$AZ" Name=default-for-az,Values=true \
		--query 'Subnets[0].SubnetId' --output text)
	dry_ok to ec2 run-instances --image-id "$ami" --instance-type "$TY" --subnet-id "$sub" \
		--associate-public-ip-address --metadata-options HttpTokens=required,HttpEndpoint=enabled ||
		fail "run-instances $TY"
	log "EC2 dry runs done (create-snapshot, share, copy, register $AR/$RD, run-instances $TY in $sub)"
	if [ "$H" = fvote-oi-x86 ]; then
		log "fvote is stopped: no ssh checks (its cut checks the host key only)"
		return "$fails"
	fi
	# 3. The host, read only: identity through the wrapper, builder state and idleness (builder hosts).
	T=60 orig_sh "$ID_CMD" > "$D/orig.id" || fail "identity read through the wrapper"
	log "identity: $(cat "$D/orig.id")"
	if [ "$BLD" = yes ]; then
		log "builder state: $(T=60 orig_sh "$ST_CMD") (enabled, svc state, loops); idle probe: $(T=60 orig_sh "$IDLE_CMD") (want 1 0 0 to drain)"
	fi
	# 4. The clone path: the pin built from the wrapper's known_hosts, used against the original's own address.
	cur=$(cat "$IPF")
	echo "$cur" > "$D/new.ip"
	echo "$cur" > "$D/orig.ip"
	[ "$(T=60 orig_at "$ID_CMD")" = "$(cat "$D/orig.id")" ] || fail "identity read at the recorded address (orig_at)"
	pin_line "$cur" > "$D/known_hosts"
	[ -s "$D/known_hosts" ] || fail "no pinned ed25519 key for $cur in $KH"
	T=60 clone_sh "$ID_CMD" > "$D/clone.id" || fail "pinned-key ssh (clone path)"
	cmp -s "$D/orig.id" "$D/clone.id" || fail "identity via the clone path differs: $(cat "$D/clone.id")"
	ssh-keyscan -T 15 -t ed25519 "$cur" 2> /dev/null > "$D/scan"
	[ "$(ssh-keygen -lf "$D/scan" | cut -d' ' -f2)" = "$(awk '{print $NF}' "$D/orig.id")" ] ||
		fail "scanned ed25519 key differs from the host's own fingerprint"
	log "clone path: pinned ssh + identity + keyscan agree; the cut would flip $IPF ($cur) and keep $KH"
	# 5. The time gates.
	local now gate=$LAST_DRAIN
	now=$(date -u +%s)
	[ "$H" != x2 ] || gate=$DECIDE_BY
	[ "$BLD" = no ] || log "drain gate for $H: $gate ($(( ($(date -u -d "$gate" +%s) - now) / 3600 )) h from now)"
	[ "$fails" = 0 ] && log "DRYRUN OK"
	return "$fails"
}

case ${1:-} in
preflight) cmd_preflight ;;
setup-target) : "${SUBNET:?set SUBNET (preflight prints it)}"; cmd_setup_target ;;
move | stage) : "${SUBNET:?set SUBNET}"; cmd_move "${2:?host}" ;;
stage-from-copy) : "${SUBNET:?set SUBNET}"; cmd_stage_from_copy "${2:?host}" ;;
cut) cmd_cut "${2:?host}" ;;
ips) cmd_ips | tee "$MOVE_DIR/ips-for-infra.tsv" ;;
status) cmd_status ;;
dryrun) cmd_dryrun "${2:?host}" ;;
*) sed -n '2,46p' "$0" >&2; exit 2 ;;
esac
