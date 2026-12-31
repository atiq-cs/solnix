#!/usr/bin/ksh93
# solnix-builder -- the idle-time solnix.io queue drainer (modules/config/community/builder.nix, .kiro/steering/builder-queue.md).
# Build first, then claim only what was built. Each tick: if idle, read the public rows listing and plan every row against
# the SERVED recipes.tsv. For each BUILD row, in the listing's order, prove the job here before touching the queue:
# dry run (decline unless every input is a substitute), fetch the served out, rebuild it (`nix build --rebuild` fails
# unless the build is identical), and check the NarHash against the served narinfo's. Only then claim exactly that job
# (pnames=[pname], max 1) and complete it done. The queue spends an attempt AT CLAIM (registry.rebuild_claim), so a
# declined or failed job costs it nothing, and no job is ever completed failed because this host cannot do it.
# Without the bearer file (queueAuth sshsig: the readable key) it never claims (dry run).
# Parallel (qbuild4): each tick sizes itself from the CPUs NOT busy with other work (none of ours runs between ticks):
# K jobs of C cores (size), each BUILD row one job in its own state dir, up to K at once (ksh93 JOBMAX). A tick that
# rebuilt or claimed something re-ticks soon (BUILDER_BUSY_TICK_*), one that found nothing to do backs off (BUILDER_TICK_*).
#   solnix-builder plan <rows.json> <recipes.tsv>   print one decision per row (the unit test drives this)
#   solnix-builder rows <out.json> <recipes.tsv>    this system's listing window + every row of a served recipe's pname
#   solnix-builder size                             print "<jobs> <cores> <busy>" for this tick
#   solnix-builder once                             one tick (rc 0: it rebuilt or claimed);  no args: the SMF loop
#   solnix-builder ready <pname> <outs>             prove one job here (dry run, fetch, rebuild, NarHash), never claim
# First publish (fleet3, maintainer 2026-11-03): a served row whose out cache.solnix.io does not serve yet (narinfo 404) is
# built here and submitted with this host's own builder id and key, when BUILDER_PUBLISH=1 and BUILDER_PUBLISH_KEY is
# readable (and the bearer is there; BUILDER_PUBLISH=dry: every step up to the signed /begin, which is never sent):
# nix build of every output (the first build); every reference served, else it waits (deps first, never memo'd);
# nix-store --verify-path; pre-submit-check.sh --leaf (--check: the second build, SAME; drv-gate --leaf; publish-gate;
# store; closure; build log; the stamp); a one-path file:// stage; cache-submit.py --submit (one leaf, at most
# BUILDER_PUBLISH_SLOTS in flight: not yet answered by validation). Promoted: the served NarHash is this host's, an 8UNr-only
# client fetches and verifies the NAR (a key that signs nothing must not), then the job is claimed and completed done like a
# rebuilt one. A submission polls BUILDER_PUBLISH_POLL_FIRST s (30), then waits in $BUILDER_STATE/pub/<out>: still
# `finalizing` (the site's validation queue: 17 min on average on melody, 2026-11-11), or tier 1's proposed/approved; each later
# tick asks its status once (subpoll: the job no longer blocks the tick while the site validates). A 429 backs off
# Retry-After seconds; neither is a failure. A failed gate, a differing --check or a rejection is memo'd (tried/<drv>.pub); a host
# failure (a full disk, a path GC'd mid-check, another nixbld uid's fixed build dir in the way) is not: a later tick retries.
# Multi-output (fleet5, infra 2026-11-04): a job lists every served out of its drv (gcc: out and -lib; wave6: out and -debug).
# Each unserved one is first-published as its own submission, deps first (firsts); the job is claimed once every listed out
# is served, and completed once, with the primary (the drv's first listed output: its default output when listed). A host
# that may not publish declines such a job. fbuild refuses an out whose served sibling is another build's NAR.
# Newest row first (fleet9, infra 2026-11-05 §3): a job is (pname, version), and its outs come from several batches. The
# candidates are tried newest row first (recipes.tsv order): the newest row's out is first-published when it is unserved (and
# this host may), voted on when served. An older row is voted on only when every newer row's out is served (it may not rebuild
# here); while a newer one is unserved the job waits for it (a vote on the older closes the job and strands the newer row: A2).
# A newer out refused here (memo'd) holds the job: `held: newest <out> refused here (...)`, for a human to fix or retire the row.
# Deps first (fleet9): an unserved reference of a first publish that a served row names, whose drv is here, is first-published
# in the same tick, before the out that waits for it (pcre2 10.48 -> A2's zlib, which no job lists once the job voted the older).
# Deps first on the drv graph (pub8, 2026-11-13): a first publish whose dry run would build non-fixed-output inputs here, each
# with an output a served row names, publishes those first, bottom-up, each only once its own dry run builds nothing here (cand);
# at most BUILDER_DEPS_MAX (8) such builds a tick. An input no served row names is never built here: the job declines (it waits).
# BUILDER_SKIP: pnames (ksh93 patterns) plan() never builds: SKIP (the seed rows; module solnix.cache.build.skipPnames).
# The seed path is never published from here, whatever the pname or anchor: first1 declines a drv the drv gate calls exempt itself
# (bootstrap-exempt.tsv, gate2-exemptions.tsv, the CA lane). Infra publishes those outs under the site-team key, from a host it runs.
# Eval-anchored (protocol v2 (B), fleet4; BUILDER_EVAL=1, or dry: every step up to the signed /begin): a job whose
# name (drv_for's rule: pname, _ or camelCase) is a packages.<system> attr at the head of an allowed branch
# (BUILDER_EVAL_BRANCHES: main then 26.11, wave6 if listed; no other) whose drv pname (attr pname, else the name minus its
# version) and version are the job's pname and target (gate is not illumos-gate-proto), is built here
# and submitted with {eval: attr, system, commit, branch, flake_nar_hash}.
# M3 (infra 2026-11-25): that holds whether or not a served row has the job (an older served version is a version bump). A
# served row is the fallback: plan() keeps the row path when the newest row's out is served (a vote, not a submission; unless
# an eval proposal of the job is pending), when the rows list sibling outputs (-debug, -lib: the eval path anchors only the
# default output, the row path publishes each), or when no allowed head has the job, and ejob() runs it when the eval path cannot take the job here (no key, the head out served
# elsewhere, refused, the drv gate, inputs at the head not served yet).
# BUILDER_EVAL=0: rows only (rollback).
# Before the build every non-fixed-output input of its drv closure must be served (else it waits: deps first);
# pre-submit-check.sh --eval (drv-gate --closure, the strict one, when no reviewed row stands behind the out, --leaf when one
# does; --check SAME, publish-gate, the log, the eval anchor) stamps it; it always ends a proposal, polled like tier 1 at the
# commit first submitted ($BUILDER_STATE/pub/eval.<pname>); only after `promoted` and the 8UNr client check is the job claimed
# and completed, with that commit.
# Jobs by attr (infra 2026-12-30; needs BUILDER_EVAL): the job names the attr, the commit and the output, so nothing is matched by
# pname. The listing shows them only when asked (rows?attrs=1), and a claim gets one only by naming its output ("outs"). ajob()
# builds and submits it as an eval-anchored one, keyed by the attr (nix and nixSrc, kernelNd and kernelNdSof share a pname).
#   solnix-builder vote <attr> <commit> <branch> <NarHash> [pname]   the second vote on someone's (or, same-host, our own)
#                    eval proposal: build that (attr, commit) here and complete the job with its NarHash and commit
PATH=${BUILDER_PATH:-/usr/bin:/usr/sbin}
: ${BUILDER_API:=https://builders.solnix.io/api/v1/build-queue} ${BUILDER_RECIPES:=https://cache.solnix.io/registry/recipes.tsv}
: ${BUILDER_CACHE:=https://cache.solnix.io}
: ${BUILDER_STATE:=/var/lib/solnix/builder} ${BUILDER_BEARER_FILE:=/var/lib/solnix/build-queue-bearer}
# The recipes' outs come from solnix main, not from the system registry's `solnix` (= the 26.11 edition: other outs).
: ${BUILDER_FLAKE:=git+https://git.solnix.io/solnix.git?ref=main}
: ${BUILDER_SYSTEM:=x86_64-solaris} ${BUILDER_AGENT:=$(uname -n)} ${BUILDER_LOAD_MAX:=2} ${BUILDER_LEASE:=600}
# between ticks: a random BUILDER_TICK_MIN..BUILDER_TICK_MAX s (10-30 min), so a fleet doesn't poll solnix.io in step;
# after a tick that rebuilt or claimed, BUILDER_BUSY_TICK_MIN..MAX (the same unless the operator shortens it)
: ${BUILDER_TICK_MIN:=600} ${BUILDER_TICK_MAX:=1800} ${BUILDER_BUSY_TICK_MIN:=$BUILDER_TICK_MIN} ${BUILDER_BUSY_TICK_MAX:=$BUILDER_TICK_MAX}
# BUILDER_JOBS: at most this many jobs at once (auto: as many as fit); BUILDER_CORES: nix `cores` per job (0: CPUs / jobs).
# BUILDER_LOAD_MAX: no job unless fewer CPUs than this are busy (auto: unless C are idle). BUILDER_BUSY: a test hook.
: ${BUILDER_JOBS:=1} ${BUILDER_CORES:=0} ${BUILDER_NICE:=19} ${BUILDER_NCPU:=$(/usr/sbin/psrinfo | wc -l | tr -d ' ')}
# BUILDER_MEMORY_HEAVY: "<pname pattern>=<GB>" entries a host with less memory than <GB> never plans (memheavy); BUILDER_MEM_MB: its memory
: ${BUILDER_MEMORY_HEAVY=nodejs-24=100} ${BUILDER_MEM_MB:=$(/usr/sbin/prtconf -m 2> /dev/null)}	# the module's default when unset (an env from before it)
# BUILDER_SHARE: the fraction (percent) of the CPUs other work leaves idle that this host may use (100 dedicated, 66 opportunistic).
: ${BUILDER_SHARE:=100}
: ${BUILDER_BUILD_SECS:=14400} ${BUILDER_TICK_SECS:=7200}	# BUILDER_TICK_SECS: a tick starts no job later than this
# a fetch child of a build with no progress for BUILDER_FETCH_STALL s is killed and the build run once more (fwatch, bounded -f)
: ${BUILDER_FETCH_STALL:=1200} ${BUILDER_FETCH_POLL:=60}
# first publish: off unless set (the module turns it on for dedicated hosts); the key is the host's enrolled ssh-ed25519 key
: ${BUILDER_PUBLISH:=0} ${BUILDER_PUBLISH_KEY:=/etc/ssh/ssh_host_ed25519_key} ${BUILDER_PUBLISH_ID:=$BUILDER_AGENT}
# BUILDER_GATES: the dir with scripts/cache-submit.py, pre-submit-check.sh and the gates; BUILDER_SUBMIT: a test hook (the submitter)
# BUILDER_PUBLISH_POLL_FIRST: s a new submission polls its status before the tick goes on (later ticks: one request each);
# BUILDER_PUBLISH_POLL: the ceiling: a submission validation has not answered counts in flight for at most this long
: ${BUILDER_GATES:=} ${BUILDER_PYTHON:=${GATE_PYTHON:-python3}} ${BUILDER_PUBLISH_POLL:=1800} ${BUILDER_PUBLISH_SLOTS:=4}
: ${BUILDER_PUBLISH_POLL_FIRST:=30} ${BUILDER_DEPS_MAX:=8}
: ${BUILDER_CACHE_KEY:=cache.solnix.io-1:8UNrVAOSOrI9PGHc8/pD2Yqp265ZeYb3OId+gv4+wm8=}
# eval-anchored jobs: off unless set (module solnix.cache.build.evalAnchored); the branches whose heads are evaluated, in order
: ${BUILDER_EVAL:=0} ${BUILDER_EVAL_BRANCHES:=main 26.11}
# queue auth (infra 2026-11-04 R7): bearer (X-Solnix-Build), sshsig (X-Solnix-Sig by BUILDER_PUBLISH_KEY, the host's enrolled
# key) or both (until infra confirms sshsig per host); module solnix.cache.build.queueAuth. A transient failure (no answer,
# 502-504) is tried BUILDER_RETRIES times in all, BUILDER_RETRY_WAIT s more each time. BUILDER_SSH_KEYGEN: the store's.
: ${BUILDER_QUEUE_AUTH:=bearer} ${BUILDER_SSH_KEYGEN:=ssh-keygen} ${BUILDER_RETRIES:=3} ${BUILDER_RETRY_WAIT:=10}
# egress registration (infra s3): 1 on an identified builder (the module); at start, then every BUILDER_EGRESS_SECS (6 h).
# One that is not registered (no answer, any code but 200) is tried BUILDER_EGRESS_TRIES times, BUILDER_EGRESS_WAIT s apart.
: ${BUILDER_EGRESS:=0} ${BUILDER_EGRESS_SECS:=21600} ${BUILDER_EGRESS_TRIES:=10} ${BUILDER_EGRESS_WAIT:=30}
# sshsig: the key is the queue credential and the bearer is never read. Claiming is gated on -s $BUILDER_BEARER_FILE, so
# point that at the key's public half when the key is readable (a dry run when not): nothing secret, should anything read it.
# shortcut: an alias, so ready()/pubok()/claim() stay as they are while fleet5 changes ready(); a real authok() test after.
[[ $BUILDER_QUEUE_AUTH == sshsig ]] && { [[ -r $BUILDER_PUBLISH_KEY ]] && BUILDER_BEARER_FILE=$BUILDER_PUBLISH_KEY.pub || BUILDER_BEARER_FILE="$BUILDER_PUBLISH_KEY (not readable)"; }
J=$BUILDER_STATE C=0 flake=$BUILDER_FLAKE	# a job's state dir, its cores, the flake (locked once per tick)
AO=	# a job by attr's output (set only in its own job)
EA= EB= EC= EN= cx=	# an eval job's attr, branch, commit, flake narHash (set only in its own job); extra completion fields
log() { print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) builder: $*"; }	# UTC: ksh93's %()T is local time, whatever the Z says
CRED=	# "missing" once this process has logged that the queue credential is missing (credmark)
credmark() {	# credmark, at the start of each tick: without the queue credential (the bearer, or sshsig's readable key) the
	# host only plans, and claims and rebuilds nothing. Say so once, at WARN, and under SMF keep the instance degraded,
	# so `svcs -xv` shows it and points at this log. svcadm marks only an online instance, and the first tick can come
	# before svc.startd has seen the start method exit, so every tick looks. Once the credential is there, clear the
	# mark, but only one this builder set (an operator's own mark stays). rc 1: the tick must stop, as `svcadm clear` of
	# a degraded instance restarts it (svc.startd handles ADMIN_RESTORE as ADMIN_RESTART).
	typeset m=$BUILDER_STATE/no-credential st=
	[[ -n ${SMF_FMRI:-} ]] && st=$(svcs -H -o state "$SMF_FMRI" 2> /dev/null)
	if [[ ! -s $BUILDER_BEARER_FILE ]]; then
		[[ -n $CRED ]] || log "WARN: no queue credential ($BUILDER_BEARER_FILE is missing or empty): this host only plans" \
		    "and claims and rebuilds nothing"
		CRED=missing
		[[ $st == online ]] || return 0
		: > "$m"; svcadm mark degraded "$SMF_FMRI" || log "svcadm mark degraded $SMF_FMRI failed"
		return 0
	fi
	[[ -n $CRED ]] && { CRED=; log "queue credential $BUILDER_BEARER_FILE found: claiming from now on"; }
	[[ -e $m ]] || return 0
	rm -f "$m"; [[ $st == degraded ]] || return 0
	svcadm clear "$SMF_FMRI" && return 1
	log "svcadm clear $SMF_FMRI failed"
}
bounded() {	# bounded [-f] <secs> <cmd...>: run it, TERM it after <secs> (illumos has no timeout(1)). A `nix store ls` against
	# cache.solnix.io hung > 8 min on a solnix build host (2026-10-29, past stalled-download-timeout), which would wedge the loop for good.
	# -f (a build): fwatch() runs beside it, and when it killed a hung download under the command, the command runs once more
	# (the fetch with it). Killed again, it fails with a line saying so in its output: the host's fault, never the out's.
	typeset s p w rc bdf= bdn=0 bdx	# bd*: name() functions share the caller's scope (fbuild's x, f)
	[[ $1 == -f ]] && { bdf=1; shift; }; s=$1; shift
	while :; do
		"$@" & p=$!
		{ sleep "$s"; kill "$p"; } > /dev/null 2>&1 & w=$!
		bdx=; [[ -n $bdf ]] && { fwatch "$p" > /dev/null 2>&1 & bdx=$!; }
		wait "$p"; rc=$?; kill "$w" $bdx 2> /dev/null
		[[ -n $bdf && -s $J/fetchkill.$p ]] || return $rc
		bdx=$(<"$J/fetchkill.$p"); rm -f "$J/fetchkill.$p"; (( rc != 0 )) || return 0
		(( (bdn += 1) < 2 )) || { print -r -- "solnix-builder: killed a hung download again ($bdx): the host's fault (nix 2.24 builtin:fetchurl), not the out's"; return $rc; }
		print -r -- "solnix-builder: killed a hung download ($bdx): running the step once more"
	done
}
# dnorm: `nix derivation show` JSON as nix 2.24 prints it (stdin to stdout).  Nix 2.34 wraps the drvs in .derivations, names
# them and their outputs without /nix/store/, keeps the input drvs in .inputs.drvs, and gives a fixed output no hashAlgo;
# every jq here reads the 2.24 shape, so the 2.34 one is rewritten to it and the 2.24 one passes through unchanged.
# NB: a fixed output under 2.34 may carry no path; only fixed-ness is read from those.
DNORM='if has("derivations") then .derivations | with_entries(.key |= (if startswith("/") then . else "/nix/store/" + . end) | .value |= (
	  .inputDrvs = ((.inputs.drvs // {}) | with_entries(.key |= (if startswith("/") then . else "/nix/store/" + . end)))
	  | .outputs |= with_entries(.value |= (if has("path") and (.path | startswith("/") | not) then .path = "/nix/store/" + .path else . end)
	      | if has("hash") and (has("hashAlgo") | not) then .hashAlgo = "sha256" else . end))) else . end'
dnorm() { jq -c "$DNORM"; }
fwatch() {	# fwatch <pid>, in the background beside bounded -f. nix 2.24 on illumos can hang a builtin:fetchurl child for good: its
	# curl worker deadlocks in FileTransfer::download after the fork, and stalled-download-timeout never fires (a solnix build host's
	# pre-submit --check sat 56 min to 4 h 51 min on a URL that answers 200, 2026-11-18). Every BUILDER_FETCH_POLL s it looks at each
	# nix or nix-store process under <pid> (a build's fetch child is forked from nix and never exec'd; the gate's own nix-store
	# --dump too). One whose CPU time, RSS and open-file bytes have not moved for BUILDER_FETCH_STALL s, with the hang on its stack
	# (builtinFetchurl, or a thread stuck in createInterruptCallback: a nix waiting on a quiet build has neither), is killed (-9), and what it was
	# fetching goes to $J/fetchkill.<pid> (for bounded) and $BUILDER_STATE/fetch-kills (for the operator). No pstack, no kill.
	# shortcut: root's nix builds without the daemon, so its children are under <pid>; a builder that goes through nix-daemon
	# (the zone's user) has them under the daemon, unwatched: walk from the daemon by drv if a zone builder ever hangs so.
	typeset -A fg ft; typeset fq fs fn ftn
	while sleep "$BUILDER_FETCH_POLL"; do
		kill -0 "$1" 2> /dev/null || return 0
		ftn=$(printf '%(%s)T' now)
		# up each nix's parents to <pid>, or to a root: init (ppid 0), or a non-global zone's zsched, its own parent (on a zoned
		# builder the walk spun for hours on every process outside the tree, 2026-11-26)
		for fq in $(ps -e -o pid= -o ppid= -o args= | nawk -v r="$1" '{p[$1] = $2; if ($3 ~ /(^|\/)nix(-store)?$/) c[$1]}
		    END {for (q in c) {x = p[q]; while (x > 1 && x != r && p[x] != x) x = p[x]; if (x == r) print q}}'); do
			fs="$(ps -o time= -o rss= -p "$fq") $(ls -lL "/proc/$fq/fd" 2> /dev/null | nawk '{s += $5} END {print s + 0}')"
			[[ ${fg[$fq]} == "$fs" ]] || { fg[$fq]=$fs ft[$fq]=$ftn; continue; }
			(( ftn - ft[$fq] >= BUILDER_FETCH_STALL )) && pstack "$fq" 2> /dev/null | egrep -q 'builtinFetchurl|createInterruptCallback' || continue
			fn=$(ls -l "/proc/$fq/path/cwd" 2> /dev/null | sed 's/.* -> //; s/.*\/nix-build-//; s/-[0-9]*$//')
			# the note first: nix may fail the build and exit (ending bounded's wait) the moment the child dies
			print -r -- "${fn:-pid $fq}, no progress for $(( ftn - ft[$fq] )) s" > "$J/fetchkill.$1"
			kill -9 "$fq" 2> /dev/null || { rm -f "$J/fetchkill.$1"; continue; }
			print -r -- "$(date -u +%Y-%m-%dT%H:%M:%SZ) $fq ${fn:-?} no progress for $(( ftn - ft[$fq] )) s" >> "$BUILDER_STATE/fetch-kills"
		done
	done
}

# plan: rows (the listing's JSON) x served recipes -> "<pname> <decision> <detail>" per row. Decisions:
# <outs> is every served row's out at that (pname, version, system), comma-separated: recipes.tsv has one row per output
# path, and rows from older solnix commits stay (jq 1.7.1 has two), so the gate builds the one BUILDER_FLAKE evaluates to.
#   BUILD <outs> <version> <commit>  a served recipe row matches (pname or pname-version, version, system) and the job is not
#                    met; <commit>: the row's `commit` (the solnix commit infra recorded for its batch), - when the listing has none
#                    (manpage-missing: only the outs cache.solnix.io does not serve yet)
#   MET <outs>       manpage-missing, and a served out already ships share/man/man* (nothing to do; tell infra)
#   MAN-GAP <outs>   manpage-missing, has_manpages=y, every out IS served and none has share/man: rebuilding the same
#                    out cannot add pages, so `done` would be false (a recipe fix)
#   NO-MAN <outs>    manpage-missing, but the recipe says has_manpages=n (a recipe change, not a rebuild)
#   NO-RECIPE        no served row at that (pname, version, system): not ours to guess
#   EVAL <attr> <version> <branch> <rev> [<outs> <commit>]  (BUILDER_EVAL on) the head <rev> of <branch> has packages.<system>.
#                    <attr> (drv_for's forms) whose drv pname and version ARE the job's; with a served row (unserved newest out,
#                    one output name), its BUILD fields after: the fallback
#   ATTR <attr> <out> <commit> <version|->  a job by attr
#   OTHER-SYSTEM     a system this host does not build
#   SKIP             the pname matches BUILDER_SKIP (seed rows: no solnix host builds them), or BUILDER_MEMORY_HEAVY says it needs
#                    more memory than this host has
memheavy() {	# memheavy <pname> <version>, in $(...): rc 0 and "<key> needs <GB> GB, this host has <MB> MB" when a BUILDER_MEMORY_HEAVY
	# entry ("<key>=<GB>", space-separated; the module's solnix.cache.build.memoryHeavy) asks for more than this host's memory
	# (BUILDER_MEM_MB, prtconf -m: physical memory; swap does not count, as a link paging through it runs for days). <key> (a
	# ksh93 pattern) matches the pname, or <pname>-<version> up to a . or - (nodejs-24: nodejs 24.18.0, not nodejs 22 or 240).
	typeset me mp mg
	[[ $BUILDER_MEM_MB == +([0-9]) ]] || return 1	# not known (prtconf -m failed): planned as before
	for me in ${BUILDER_MEMORY_HEAVY:-}; do mp=${me%=*} mg=${me##*=}
		[[ $mg == +([0-9]) && ( $1 == @($mp) || $1-$2 == @($mp)?([.-]*) ) ]] || continue
		(( mg * 1024 > BUILDER_MEM_MB )) && { print -r -- "$mp needs $mg GB, this host has $BUILDER_MEM_MB MB"; return 0; }
	done
	return 1
}
memrow() {	# memrow <out>, in $(...): memheavy for the (pname, version) of the served row that names <out> (an input or reference)
	typeset mr; mr=$(nawk -F'\t' -v o="$1" 'NR > 1 && $9 == o {print $1 "\t" $2; exit}' "$BUILDER_STATE/recipes.tsv" 2> /dev/null)
	[[ -n $mr ]] && memheavy "${mr%%$'\t'*}" "${mr#*$'\t'}"
}
plan() {	# in claim order (priority ascending, then oldest): /build-queue/rows lists priority DESC, so deferred rows would come first
	# IFS=tab collapses empty fields, so none is empty: "-" when the listing has none
	typeset sk=${BUILDER_SKIP:-} mh e; sk=${sk// /'|'}	# BUILDER_SKIP's patterns as one @(a|b) pattern
	jq -r '.rows | sort_by(.priority // 0, -(.age_secs // 0)) | .[] | [.commit, .pname, .target // .current, .system, .reasons, .attr, .out] |
	    map(if . == null or . == "" then "-" else . end) | @tsv' "$1" |
	while IFS=$'\t' read -r rc p v s why ja jo; do
		[[ $rc == +([0-9a-f]) && ${#rc} == 40 ]] || rc=-	# a full git sha or nothing: it goes into a flake URL
		[[ $s == "$BUILDER_SYSTEM" ]] || { print -r -- "$p OTHER-SYSTEM $s"; continue; }
		[[ -n $sk && $p == @($sk) ]] && { print -r -- "$p SKIP (BUILDER_SKIP)"; continue; }
		mh=$(memheavy "${p%-"$v"}" "$v") && { print -r -- "$p SKIP (BUILDER_MEMORY_HEAVY: $mh)"; continue; }
		[[ $ja != - ]] && {	# these go into a flake URL, file names and JSON
			[[ $p == +([A-Za-z0-9._+-]) && $ja == [A-Za-z0-9]*([A-Za-z0-9._+-]) && $jo == /nix/store/+([a-z0-9])-+([A-Za-z0-9._+?=-]) && $rc != - ]] &&
			    print -r -- "$p ATTR $ja $jo $rc $v" || print -r -- "$p SKIP (a job by attr with a malformed pname, attr, output or commit)"
			continue; }
		n=${p%-"$v"}; [[ $n == openssl3 ]] && n=openssl	# the queue's pname for openssl-3 (recipes.tsv says openssl)
		row=$(nawk -F'\t' -v n="$n" -v v="$v" -v s="$s" '$1==n && $2==v && $8==s {if (!f) f=$7; o=o (o ? "," : "") $9} END {if (o) print f "\t" o}' "$2")
		[[ -z $row ]] && { print -r -- "$p $(eplan "$n" "$v" "$p")"; continue; }
		outs=${row#*$'\t'} flags=${row%%$'\t'*} d=BUILD
		# M3: an allowed head's attr first, unless the newest row's out is served (the row path votes on it), or the rows list a
		# sibling output (-debug, -lib, -man: the row path publishes each, the eval path only the default output). A pending
		# eval proposal (pub/eval.<pname>) is followed to its end, as eplan follows it at its own commit.
		# shortcut: siblings keep the job on the row path; eval-anchor each output once pre-submit-check.sh --eval checks every one
		[[ $why != *manpage-missing* ]] && [[ $(print -r -- "$outs" | nawk -F, '{for (i = 1; i <= NF; i++) {x = $i; sub(/^\/nix\/store\/[^-]*-/, "", x); if (!(x in s)) {s[x]; c++}}} END {print c}') == 1 ]] &&
		    e=$(eplan "$n" "$v" "$p") && [[ $e == EVAL\ * ]] &&
		    { [[ -s $BUILDER_STATE/pub/eval.${p//[!A-Za-z0-9._+-]/_} ]] || ! served "${outs##*,}" > /dev/null; } &&
		    { print -r -- "$p $e $outs $rc"; continue; }
		if [[ $why == *manpage-missing* ]]; then
			[[ $flags == *has_manpages=n* ]] && { print -r -- "$p NO-MAN $outs"; continue; }
			b=; for o in ${outs//,/ }; do has_man "$o" && { d=MET; break; }; served "$o" > /dev/null || b=$b${b:+,}$o; done
			[[ $d == MET ]] && { print -r -- "$p MET $outs"; continue; }
			[[ -z $b ]] && { print -r -- "$p MAN-GAP $outs"; continue; }
			outs=$b	# only an unserved out can add pages: a served one rebuilt is the same bytes
		fi
		print -r -- "$p BUILD $outs $v $rc"
	done
}
eplan() {	# eplan <pname> <version> <row pname>, in $(...), for a job no served row has at (pname, version, system) (plan's
	# check; an older served version is a version bump, infra's rule too): "EVAL <attr> <version> <branch> <rev>" when an allowed
	# branch's head (eindex, in branch order) has an attr of drv_for's forms whose drv pname and version are exactly the job's
	# (pkg-config is not pkgconf, gate is not illumos-gate-proto); else NO-RECIPE, saying why
	typeset x=${1%-[0-9]*} c= w u z
	[[ $BUILDER_EVAL != 0 && -s $BUILDER_STATE/eindex ]] || { print -r -- "NO-RECIPE $1 $2"; return; }
	# a proposal pending from an earlier tick is followed at its own commit, even once the head has moved on or lost the attr
	x=$BUILDER_STATE/pub/eval.${3//[!A-Za-z0-9._+-]/_}; [[ -s $x ]] && { read -r c w u z < "$x"; print -r -- "EVAL $c $2 $w $u"; return; }
	x=${1%-[0-9]*} c=
	for w in ${x//-/ }; do if [[ -z $c ]]; then c=$w; else typeset -u u=${w:0:1}; c=$c$u${w:1}; fi; done
	nawk -F'\t' -v n="$1" -v v="$2" -v f=" $x ${x//-/_} $c " 'index(f, " " $3 " ") {
		if ($4 == n && $5 == v) { print "EVAL " $3 " " v " " $1 " " $2; ok = 1; exit }
		if (!m) m = "packages." $3 " at " $1 " is " $4 ($5 != "" ? " " $5 : "") }
	    END { if (!ok) print "NO-RECIPE " n " " v (m ? " (" m ": not this job)" : "") }' "$BUILDER_STATE/eindex"
}
eids() {	# eids <branch> <rev>: print $BUILDER_STATE/eval/<rev>.<system>.ids ("<attr>\t<pname>\t<version>" per packages.<system>
	# attr: the drv attr pname, else the name minus its version), evaluated once per rev and kept (an eval at a fixed rev never changes)
	typeset ik=$BUILDER_STATE/eval/$2.$BUILDER_SYSTEM.ids iu=${BUILDER_FLAKE%%\?*}
	mkdir -p "${ik%/*}"
	[[ -s $ik ]] || { bounded 900 nix eval --json "$iu?ref=$1&rev=$2#packages.$BUILDER_SYSTEM" --apply 'builtins.mapAttrs (n: d: let
	    t = builtins.tryEval (if builtins.isAttrs d then (let x = builtins.parseDrvName (d.name or "");
	      in "${toString (d.pname or x.name)}\t${toString (d.version or x.version)}") else "\t");
	    in if t.success then t.value else "\t")' 2> /dev/null | jq -r 'to_entries[] | "\(.key)\t\(.value)"' > "$ik.${J##*/}" &&
	    [[ -s $ik.${J##*/} ]] && mv "$ik.${J##*/}" "$ik"; rm -f "$ik.${J##*/}"; }
	[[ -s $ik ]] && print -r -- "$ik"
}
eindex() {	# eindex: $BUILDER_STATE/eindex = "<branch>\t<rev>\t<attr>\t<pname>\t<version>" for the heads of BUILDER_EVAL_BRANCHES (in
	# order; only main, 26.11 and wave6: the gates take no other), from the clone fetched here (onbranch() reads the same clone)
	typeset eb er ei eg=$BUILDER_STATE/solnix.git
	: > "$BUILDER_STATE/eindex"; [[ $BUILDER_EVAL != 0 && $BUILDER_FLAKE == git+* ]] || return 0; eclone
	for eb in $BUILDER_EVAL_BRANCHES; do
		[[ $eb == @(main|26.11|wave6) ]] || { log "eval: branch $eb is not main, 26.11 or wave6: never evaluated"; continue; }
		er=$(git -C "$eg" rev-parse -q --verify "refs/heads/$eb^{commit}" 2> /dev/null) && ei=$(eids "$eb" "$er") ||
		    { log "eval: no head or no packages.$BUILDER_SYSTEM eval for $eb"; continue; }
		nawk -v b="$eb" -v r="$er" '{print b "\t" r "\t" $0}' "$ei" >> "$BUILDER_STATE/eindex"
	done
	log "eval: $(wc -l < "$BUILDER_STATE/eindex" | tr -d ' ') attrs at the heads of $BUILDER_EVAL_BRANCHES"
}
eclone() {	# the bare clone of BUILDER_FLAKE's repo (origins() shares it), every head fetched now
	typeset eu=${BUILDER_FLAKE%%\?*} eg=$BUILDER_STATE/solnix.git
	[[ -d $eg ]] || bounded 300 git clone -q --bare --filter=blob:none "${eu#git+}" "$eg" > /dev/null 2>&1
	bounded 300 git -C "$eg" fetch -q origin '+refs/heads/*:refs/heads/*' > /dev/null 2>&1 || log "eval: cannot fetch ${eu#git+} (heads may be stale)"
}
onbranch() {	# onbranch <rev> <branch>: an allowed branch, and <rev> is its head or behind it in the clone eindex fetched (nix
	# evaluates ?ref=<b>&rev=<c> for ANY c it can fetch, measured with a wave6 commit: the ref proves nothing)
	[[ $2 == @(main|26.11|wave6) && " $BUILDER_EVAL_BRANCHES " == *" $2 "* && $1 == +([0-9a-f]) && ${#1} == 40 ]] &&
	    git -C "$BUILDER_STATE/solnix.git" merge-base --is-ancestor "$1" "refs/heads/$2" 2> /dev/null
}
has_man() { bounded 120 nix store ls --store "$BUILDER_CACHE" "$1/share/man" 2>/dev/null | grep -q '^\./man'; }
served() {	# served <out>: print the NarHash cache.solnix.io serves for <out> (sha256:<nix32>, the nix-store -q --hash form)
	typeset h=${1#/nix/store/}
	curl -sf -m 30 "$BUILDER_CACHE/${h%%-*}.narinfo" | nawk '/^NarHash: sha256:/ {print $2; f=1} END {exit !f}'
}

qhdr() {	# qhdr <method> <path> <body> <ts>: one attempt's auth headers, one a line. bearer: X-Solnix-Build. sshsig (infra
	# 2026-10-29, R7): X-Solnix-Sig = base64 (one line) of the armored `ssh-keygen -Y sign -n solnix-build-queue` by the
	# enrolled key over "<METHOD>\n<path>\n<sha256 hex of the body>\n<ts>\n" (the URL's path: /api/v1/build-queue/claim),
	# and X-Solnix-Timestamp: <ts>. both: all three. sshsig never reads the bearer file.
	typeset qp=${BUILDER_API#*://} qs
	[[ $BUILDER_QUEUE_AUTH == sshsig ]] || printf 'X-Solnix-Build: %s\n' "$(<"$BUILDER_BEARER_FILE")"
	[[ $BUILDER_QUEUE_AUTH == @(sshsig|both) ]] || return 0
	qp=/${qp#*/}$2
	qs=$(printf '%s\n%s\n%s\n%s\n' "$1" "$qp" "$(printf %s "$3" | digest -a sha256)" "$4" |
	    "$BUILDER_SSH_KEYGEN" -q -Y sign -n solnix-build-queue -f "$BUILDER_PUBLISH_KEY" 2> /dev/null | openssl base64 -A)
	[[ $qs == +([A-Za-z0-9+/=]) ]] || { log "queue $1 $2: cannot sign with $BUILDER_PUBLISH_KEY: sent without a signature" >&2; return 0; }
	printf 'X-Solnix-Sig: %s\nX-Solnix-Timestamp: %s\n' "$qs" "$4"
}
api() {	# api <method> <path> [json-body]: body in $J/resp (the job's own), HTTP code in $code (called directly, never in
	# $(...), so $code reaches the caller). The headers go to curl on stdin (-H @-), never in its arguments: psargs is
	# world-readable on illumos. Each attempt has its own headers: a signed request is single-use (infra R8: a resend is a
	# 403 replay) and ed25519 signs the same bytes the same way, so a retry signs anew at a later ts.
	typeset aqn=0 aqt=0 aqs
	while :; do
		while aqs=$(printf '%(%s)T' now); (( aqs <= aqt )); do sleep 1; done; aqt=$aqs
		code=$(qhdr "$1" "$2" "${3:-}" "$aqt" | curl -sS -m 60 -o "$J/resp" -w '%{http_code}' \
		    -X "$1" -H @- -H 'Content-Type: application/json' ${3:+--data-binary "$3"} "$BUILDER_API$2" 2>"$J/curl.err")
		[[ $code == @(000|502|503|504) ]] && (( (aqn += 1) < BUILDER_RETRIES )) || return 0
		log "queue $1 $2 -> $code: retry $aqn in $(( aqn * BUILDER_RETRY_WAIT )) s, signed anew"; sleep $(( aqn * BUILDER_RETRY_WAIT ))
	done
}
egress() {	# egress: register this host's egress address for its enrolled key (infra 2026-11-04 s3; logged by infra, not enforced
	# yet): POST <api>/builder/egress with exactly {version, kind, keyid, ip, ts, sig}, sig = the armored `ssh-keygen -Y sign
	# -n solnix-builder` over "solnix-builder-egress-v1\n<keyid>\n<ip>\n<ts>\n". The ip must be the one the request comes from,
	# which only the server sees: the last one registered ($BUILDER_STATE/egress), else 192.0.2.1 (TEST-NET-1), and after a 400
	# the reply's `seen`, signed anew, once. No third-party IP echo. Logged; never fails the builder. Not registered: tried again
	# BUILDER_EGRESS_WAIT s later, BUILDER_EGRESS_TRIES in all. At boot the first try runs the second network/physical is done,
	# before the DHCP lease, route and DNS: curl 000 "Could not resolve host" on a solnix build host and melody (fleet12, 2026-11-12).
	typeset egi egs egr egt egn=0 egk=0 egf=$BUILDER_STATE/egress
	[[ $BUILDER_EGRESS == 1 ]] || return 0
	egi=$(cut -d' ' -f2 "$egf" 2> /dev/null); [[ $egi == +([0-9a-fA-F.:]) ]] || egi=192.0.2.1
	while :; do
		egt=$(printf '%(%s)T' now)
		egs=$(printf 'solnix-builder-egress-v1\n%s\n%s\n%s\n' "$BUILDER_PUBLISH_ID" "$egi" "$egt" |
		    "$BUILDER_SSH_KEYGEN" -q -Y sign -n solnix-builder -f "$BUILDER_PUBLISH_KEY" 2> /dev/null) && [[ $egs == -----BEGIN* ]] ||
		    { log "egress: cannot sign with $BUILDER_PUBLISH_KEY: not registered"; return 0; }
		: > "$egf.resp"	# curl leaves the last reply in place when it gets none (a 000 logged the earlier "registered")
		egr=$(jq -nc --arg k "$BUILDER_PUBLISH_ID" --arg ip "$egi" --argjson ts "$egt" --arg sig "$egs"$'\n' \
		    '{version: 1, kind: "builder_egress", keyid: $k, ip: $ip, ts: $ts, sig: $sig}' |
		    curl -sS -m 30 -o "$egf.resp" -w '%{http_code}' -H 'Content-Type: application/json' --data-binary @- "${BUILDER_API%/build-queue}/builder/egress" 2> "$egf.err")
		log "egress: $BUILDER_PUBLISH_ID $egi -> $egr $(tr -d '\n' < "$egf.resp" 2> /dev/null | cut -c1-300)$([[ $egr == 000 ]] && cut -c1-200 "$egf.err")"
		[[ $egr == 200 ]] && { print -r -- "$egt $egi" > "$egf"; return 0; }
		egs=$(jq -r '.seen // empty' "$egf.resp" 2> /dev/null)
		[[ $egr == 400 && $egn == 0 && $egs == +([0-9a-fA-F.:]) && $egs != "$egi" ]] && { egi=$egs egn=1; continue; }	# the address the server saw
		(( (egk += 1) < BUILDER_EGRESS_TRIES )) || return 0
		log "egress: not registered (try $egk of $BUILDER_EGRESS_TRIES): again in $BUILDER_EGRESS_WAIT s"; sleep "$BUILDER_EGRESS_WAIT"
	done
}
size() {	# "<jobs> <cores> <busy>" for this tick. busy: CPUs busy over a 5 s sample. None of ours runs between ticks, so that
	# is OTHER work; the 1-min load average would still count the last tick's builds. In a zone the per-CPU tick kstats
	# are still the machine's (pools off), while avenrun counts only the zone's threads (kstat_fr.c).
	typeset b=${BUILDER_BUSY:-$(vmstat 5 2 | nawk -v n="$BUILDER_NCPU" 'END {printf "%.2f", (100 - $NF) * n / 100}')} c=$BUILDER_CORES k
	(( c > 0 )) || { [[ $BUILDER_JOBS == auto ]] && c=4 || c=$(( BUILDER_NCPU / BUILDER_JOBS )); }; (( c > 0 )) || c=1
	k=$(nawk -v n="$BUILDER_NCPU" -v b="$b" -v c="$c" -v j="$BUILDER_JOBS" -v m="$BUILDER_LOAD_MAX" -v sh="$BUILDER_SHARE" 'BEGIN {
		k = int((n - b) * sh / 100 / c); if (j != "auto" && k > j + 0) k = j + 0
		if (m != "auto") k = (b >= m + 0) ? 0 : (k < 1 ? 1 : k)	# a numeric loadMax: the old gate, at least one job
		print (k < 0 ? 0 : k) }')
	print -r -- "$k $c $b"
}

complete() {	# complete <id> <token> <result-json>, with `commit` (infra v2b §5: 40 lowercase hex, else a 400) when the job's
	# evaluated commit is known ($crev, set by ready)
	typeset cb="\"agent_id\":\"$BUILDER_AGENT\",\"claim_token\":\"$2\",$3"
	[[ $crev == +([0-9a-f]) && ${#crev} == 40 ]] && cb="$cb,\"commit\":\"$crev\""; [[ -n $cx ]] && cb="$cb,$cx"
	api POST "/$1/complete" "{$cb}"
	log "complete $1 -> $code $(<"$J/resp") ($3)"
}
origins() {	# origins <recipes.tsv>: "<out>\t<commit>" for every served out: the first commit (any branch, oldest first) whose
	# docs/registry/recipes.tsv lists it, i.e. the commit that ADDED the row. Each batch's rows come from their own commit
	# (T1 540d65c, T2a b04d9ec, W0-W2 b080459 on wave5 ...), and one commit's tree may not evaluate another batch's outs, so a
	# row is evaluated at ITS commit, never at one pin for the whole file. Metadata + the recipes.tsv blobs only: a blobless
	# bare clone ($BUILDER_STATE/solnix.git, ~2 MB; 13 s to build the map once per served file, then read from <it>.origins.<blob>).
	# shortcut: the clone keeps the first BUILDER_FLAKE's URL; delete $BUILDER_STATE/solnix.git after changing the repo.
	typeset og=$BUILDER_STATE/solnix.git ou=${BUILDER_FLAKE#git+} ob oc	# o*: ksh93 name() functions share the caller's scope
	[[ $BUILDER_FLAKE == git+* ]] || return 1
	ob=$(git hash-object "$1") || return 1
	[[ -s $og.origins.$ob ]] && { cat "$og.origins.$ob"; return 0; }	# the same served file: the same map
	[[ -d $og ]] || bounded 300 git clone -q --bare --filter=blob:none "${ou%%\?*}" "$og" > /dev/null 2>&1 || return 1
	bounded 300 git -C "$og" fetch -q origin '+refs/heads/*:refs/heads/*' > /dev/null 2>&1
	for oc in $(git -C "$og" log --all --reverse --topo-order --format=%H -- docs/registry/recipes.tsv); do
		bounded 120 git -C "$og" show "$oc:docs/registry/recipes.tsv" 2> /dev/null | nawk -F'\t' -v c="$oc" 'NR > 1 && $9 ~ /^\/nix\/store\// {print $9 "\t" c}'
	done | nawk -F'\t' '!s[$1]++' > "$og.origins.new" && mv "$og.origins.new" "$og.origins.$ob" && cat "$og.origins.$ob"
}
revs() {	# revs <outs>: the commits a job's candidates come from: BUILDER_FLAKE's head (the commit whose inputs are most likely
	# served), then rows[].commit ($rowc: the newest row's) when the listing has it, else each out's origin commit, newest
	# first ($BUILDER_STATE/origins is in commit order, oldest first). ready() tries the candidates newest row first.
	# (fleet9) the newest row's origin comes right after: with rows[].commit, only it (the listing's commit may not evaluate to it)
	typeset v=head k
	[[ $rowc == +([0-9a-f]) ]] && v="$v $rowc"
	for k in $(nawk -F'\t' -v o=",$1," -v w="${1##*,}" -v r="$rowc" 'index(o, "," $1 ",") {c[++n] = $2; if ($1 == w) t = $2}
	    END {if (t) print t; if (r !~ /^[0-9a-f]+$/) while (n) print c[n--]}' "$BUILDER_STATE/origins" 2> /dev/null); do
		[[ " $v " == *" $k "* ]] || v="$v $k"; done
	print -r -- "$v"
}
drv_for() {	# drv_for <pname> <outs> <rev|head>: one "<out> <drv>^<output>" line for EVERY output of the packages attr that is one of
	# <outs>, in the drv's output order (the default output first: the first line is the job's primary, what its completion
	# names). A row may name a non-default output (gcc's -lib, a wave6 -debug/-man). Evaluated at <rev> of BUILDER_FLAKE (head: this
	# tick's locked head; evattr keeps the answer per rev). The out must match, so a wrong commit (or attr) only declines.
	typeset n=${1%-[0-9]*} a r f=$3 c= w u s= e k d
	[[ $n == openssl3 ]] && n=openssl
	for w in ${n//-/ }; do if [[ -z $c ]]; then c=$w; else typeset -u u=${w:0:1}; c=$c$u${w:1}; fi; done	# gcc-wrapper -> gccWrapper
	[[ $f == head ]] && f=$flake || { [[ $BUILDER_FLAKE == *\?* ]] && f="$BUILDER_FLAKE&rev=$f" || f="$BUILDER_FLAKE?rev=$f"; }
	# the pname as is first: a trailing -<digit> can be part of the name (tinyxml-2), not a version
	for a in "$1" "${1//-/_}" "$n" "${n//-/_}" "$c"; do
		[[ " $s " == *" $a "* ]] && continue; s="$s $a"
		r=$(evattr "$f" "$a") || continue
		# one line per output ("<out> <drv>^<output>"): every one that is one of <outs>
		r=$(print -r -- "$r" | nawk -v o=",$2," 'index(o, "," $1 ",")'); [[ -n $r ]] && { print -r -- "$r"; return 0; }
	done
	# Then any attr whose drv is named for one of <outs> (go_1_27 for go-1.27.4, clang-unwrapped for clang-23.1.4-debug, while `go`
	# and `clang` evaluate to other versions or a wrapper); evattr keeps only those that evaluate to one of <outs>. The candidates
	# come from an eval index, never a new eval of an old commit's whole packages set (the fetch of its inputs alone took minutes):
	# the rev's own (eids: "<attr> <pname> <version>", kept per rev), made here for the tick's head only, once per head (a lock, so
	# the tick's jobs run it once); at an older rev, the one kept from an earlier eval, else the heads' (eindex) attrs of this
	# pname, any version (an attr name outlives its versions). A git rev only (path: flakes have none).
	[[ $f == git+*[?\&]rev=+([0-9a-f])* ]] || return 1
	r=${f##*[?\&]rev=}; r=${r%%\&*} k=$BUILDER_STATE/eval/$r.$BUILDER_SYSTEM.ids w=$k.none e=main
	[[ $BUILDER_FLAKE == *[?\&]ref=* ]] && { e=${BUILDER_FLAKE##*[?\&]ref=}; e=${e%%\&*}; }
	if [[ ! -s $k && $f == "$flake" && ! ( -e $w && $(find "$w" -mtime -1 2> /dev/null) == "$w" ) ]]; then
		mkdir -p "$BUILDER_STATE/pub"; d=0	# a head whose packages set did not evaluate (900 s) is not tried again for a day
		until mkdir "$BUILDER_STATE/pub/lock.eids.$r" 2> /dev/null; do (( (d += 1) < 200 )) || return 1; sleep 5; done
		eids "${e:-main}" "$r" > /dev/null || { mkdir -p "${w%/*}"; : > "$w"; }; rmdir "$BUILDER_STATE/pub/lock.eids.$r"
	fi
	if [[ -s $k ]]; then c=$(nawk -F'\t' -v o="$2" 'BEGIN {n = split(o, z, ","); for (i = 1; i <= n; i++) {sub(/^\/nix\/store\/[^-]*-/, "", z[i]); w[z[i]]}}
	    $2 != "" && $3 != "" {k = $2 "-" $3; for (q in w) if (q == k || index(q, k "-") == 1) {print $1; break}}' "$k")
	else c=$(nawk -F'\t' -v p="$1" -v n="$n" '$4 == p || $4 == n {print $3}' "$BUILDER_STATE/eindex" 2> /dev/null | sort -u); fi
	for a in $c; do
		[[ " $s " == *" $a "* ]] && continue; s="$s $a"
		r=$(evattr "$f" "$a") || continue
		r=$(print -r -- "$r" | nawk -v o=",$2," 'index(o, "," $1 ",")'); [[ -n $r ]] && { print -r -- "$r"; return 0; }
	done
	return 1
}
evattr() {	# evattr <flake URL> <attr>, in $(...): one "<out> <drv>^<output>" line per output of packages.<system>.<attr> there, the
	# default output (outPath) first. With a rev in the URL the answer is kept ($BUILDER_STATE/eval/<rev>.<system>.<attr>.outs, a
	# week) unless a GC took its .drv; a miss only for the tick. (.outs: the one-line default-output caches before it are ignored)
	typeset k= r d e=$BUILDER_STATE/eval
	[[ $1 == *[?\&]rev=+([0-9a-f])* ]] && { k=${1##*[?&]rev=}; k=$e/${k%%&*}.$BUILDER_SYSTEM.$2.outs; }
	if [[ -n $k && -s $k ]]; then r=$(<"$k"); d=${r%%$'\n'*}; d=${d#* }; [[ -e ${d%^*} ]] && { print -r -- "$r"; return 0; }; elif [[ -n $k && -e $k.miss ]]; then return 1; fi
	# the attr is ONE key, quoted as infra's evaluator quotes it (solnix-evaluator.py `packages.<system>."<attr>"`): a dotted
	# name (a queue job for a set member, llvmPackages_21.clang) is never walked as a path into a nested set, which infra could
	# never evaluate and so never accept
	r=$(bounded 900 nix eval --raw "$1#packages.$BUILDER_SYSTEM.\"$2\"" --apply 'd: builtins.concatStringsSep "\n" (map (o: d.${o}.outPath + " " + d.drvPath + "^" + o) (d.outputs or ["out"]))' 2>/dev/null) ||
	    { [[ -n $k ]] && { mkdir -p "$e"; : > "$k.miss"; }; return 1; }
	[[ -n $k ]] && { mkdir -p "$e"; print -r -- "$r" > "$k.${J##*/}" && mv "$k.${J##*/}" "$k"; }	# per job: jobs run in parallel
	print -r -- "$r"
}
cand() {	# cand <out> <drv>^<output> <rev> [root], run in $(...): rc 0 and the served NarHash when this candidate can be rebuilt here
	# from served inputs alone (its drv then rooted in $J/<root>, root-drv), else why not, and rc 1: <out> is served but cannot be
	# rebuilt here (an older candidate may be); 2: <out> is not served and cannot be published here now (no key, or inputs
	# to wait for); 3: <out> is not served and was refused here (memo'd: a human fixes or retires the row); 4: <out> is not served
	# and its dry run would build inputs here that served rows name: deps() publishes them first ($J/deps-<rev>). Never memo'd here.
	typeset d=$2 m x f ins h y=$J/dry-${3:0:12} e=1 xl= xd xo xn t
	h=$(served "$1") || { pubok || { print -r -- "$1 is not served (a first build is a submission: needs the submit key)"; return 2; }; h=first e=2; }
	# hold the evaluated drv (and the drvs it references) until the job ends: an eval's temporary root dies with it
	# a string, not a path literal: a store path may hold '=' (tomlc99-0.pre+date=2022-04-04), which ends a Nix path literal
	nix-instantiate --add-root "$J/${4:-root-drv}" --expr "import \"${d%^*}\"" > /dev/null 2>&1 || { print -r -- "cannot root $d"; return $e; }
	m=$BUILDER_STATE/tried/${d##*/}	# shortcut: a failed build is never retried for that drv; rm the file to retry
	[[ -f $m && $(<"$m") != ok ]] && { print -r -- "$(<"$m")"; return $(( e == 2 ? 3 : 1 )); }
	# submitted on an earlier tick (served by now or not): first() polls that submission instead of building again
	[[ -s $BUILDER_STATE/pub/${1##*/} ]] && pubok && { print first; return 0; }
	[[ $h == first ]] && refused "$m" "$1" && { print -r -- "$(<"$m.pub")"; return 3; }
	# the dry run covers the leaf AND its inputs: a dry run of a substitutable leaf alone lists nothing to build
	bounded 300 nix derivation show "${d%^*}" > "$J/drv.raw" 2>&1 && dnorm < "$J/drv.raw" > "$J/drv.json" && ins=$(jq -r '.[].inputDrvs | to_entries[] |
	    .key + "^" + ((if (.value|type) == "array" then .value else .value.outputs end) | join(","))' "$J/drv.json") &&
	    bounded 600 nix build --dry-run --no-link "$d" $ins > "$y" 2>&1 || { print -r -- "dry run of $d failed ($y)"; return $e; }
	# fixed-output inputs (source tarballs, vendor dirs) may build here: their outputs are checked against the pinned
	# hash, so where they are fetched does not matter (NixOS fetches them on any builder). Any other input must substitute.
	x=0; for f in $(nawk -v d="${d%^*}" '/will be built/ {b=1; next} /will be fetched/ {b=0} b && $1 ~ /\.drv$/ && $1 != d {print $1}' "$y"); do
		# a builtin:unpack-channel drv (go.nix srcTree) only unpacks its one FOD input in the daemon: as fetchable as that FOD
		bounded 120 nix derivation show "$f" 2> /dev/null | dnorm | jq -e '[.[] | ([.outputs[] | has("hash") or has("hashAlgo")] | all) or
		    (.builder == "builtin:unpack-channel" and (.inputDrvs | length) <= 1)] | all' > /dev/null || { x=$((x + 1)) xl="$xl $f"; }
	done
	(( x == 0 )) && { print -r -- "$h"; return 0; }
	x="the dry run would build $x non-fixed-output derivations here first ($y)"
	[[ $h == first ]] || { print -r -- "$x"; return $e; }
	# a first publish (pub8): the drvs with an output a served row names are published here first (rc 4), bottom-up: in
	# $J/deps-<rev>, "<out> <drv>^<output>" per rowed output, fewest to-build drvs in its closure first. Any other drv must lie in
	# the closure of such a drv (nix substitutes it once that is published; its own cand says whether IT may be built): else this
	# out needs it built here and no served row names it, a plain decline (it waits) naming it, never built here.
	t=$J/tb-${3:0:12}; print -r -- "$xl" | tr ' ' '\n' | sed '/^$/d' > "$t"; : > "$t.c"
	for xd in $xl; do bounded 120 nix derivation show "$xd" 2> /dev/null | dnorm | jq -r --arg d "$xd" '.[].outputs | to_entries[] | select(.value.path) | .value.path + " " + $d + "^" + .key'
	done | while read -r xo xd; do rowed "$xo" || continue
		nix-store -qR "${xd%^*}" 2> /dev/null | nawk 'NR == FNR {t[$1]; next} $1 in t' "$t" - > "$t.1"; cat "$t.1" >> "$t.c"
		print -r -- "$(nawk 'END {print NR}' "$t.1") $xo $xd"
	done | sort -n | cut -d' ' -f2- > "$J/deps-${3:0:12}"
	xn=; for xd in $xl; do grep -qxF -- "$xd" "$t.c" || xn="$xn ${xd#/nix/store/}"; done; rm -f "$t" "$t".*
	[[ -s $J/deps-${3:0:12} && -z $xn ]] || { print -r -- "$x (no served row names:${xn:- any of them})"; return 2; }
	print -r -- "$x: the ones served rows name are published here first (deps first)"; return 4
}
rown() { print -r -- "$2" | nawk -v o="$1" 'BEGIN {n = split(o, a, ","); for (i = 1; i <= n; i++) p[a[i]] = i} {if (p[$1] > k) k = p[$1]} END {print k + 0}'; }	# rown <outs> <drv_for lines>: the newest row (index in <outs>) of the lines' outs
pubok() {	# may this host first-publish? BUILDER_PUBLISH=1 (with the bearer: it claims after) or dry; the key; the gates; never site-team
	[[ $BUILDER_PUBLISH == @(1|dry) && -r $BUILDER_PUBLISH_KEY && -f $BUILDER_GATES/scripts/cache-submit.py && $BUILDER_PUBLISH_ID != site-team ]] &&
	    [[ $BUILDER_PUBLISH == dry || -s $BUILDER_BEARER_FILE ]]
}
rowed() { nawk -F'\t' -v o="$1" 'NR > 1 && $9 == o {f = 1} END {exit !f}' "$BUILDER_STATE/recipes.tsv" 2> /dev/null; }	# a served row names <out>
rowsha() { nawk -F'\t' -v o="$1" 'NR > 1 && ($9 == o || $10 == o)' "$BUILDER_STATE/recipes.tsv" 2> /dev/null | digest -a sha256; }	# the served rows naming <out>
refused() {	# refused <tried/drv^o> <out>: is the refusal memo <m>.pub still in force? A memo stands while the served rows naming <out>
	# are the ones it was made against (<m>.pub.row: "<epoch> <rowsha>") and for BUILDER_REFUSAL_SECS (1 day); a changed row (infra fixed
	# its deps: the sparcv9 builder zlib-debug, 2026-11-11) or an old memo is retried once, as if never refused. A memo with no .row is stamped now.
	# infra's "eval input not published" judges the eval path's walk, not the out (the aarch64 builder, A18 2026-11-16: 6 attrs held a day after
	# their rows were served): it ends at once when a served row names <out> (the row path has no such walk) or the input it names is served.
	typeset rft rfr rfs rfn rfe	# rf*: name() functions share the caller's scope
	[[ -f $1.pub ]] || return 1
	if grep -q 'eval input not published' "$1.pub" && { rowed "$2" && rfe="a served row names it" ||
	    { rfe=$(nawk 'sub(/.*eval input not published[^:]*: */, "") {print $1; exit}' "$1.pub") && [[ $rfe == /nix/store/* ]] &&
	      served "$rfe" > /dev/null && rfe="$rfe is served now"; }; }; then
		log "${2#/nix/store/}: its eval refusal ($(head -1 "$1.pub" | cut -c1-200)) no longer stands: $rfe: retried" >&2
		mv -f "$1.pub" "$1.pub.expired"; rm -f "$1.pub.row"; return 1
	fi
	rfn=$(printf '%(%s)T' now) rfs=$(rowsha "$2")
	[[ -s $1.pub.row ]] || { print -r -- "$rfn $rfs" > "$1.pub.row"; return 0; }
	read -r rft rfr < "$1.pub.row"
	[[ $rfr == "$rfs" ]] && (( rfn - rft < ${BUILDER_REFUSAL_SECS:-86400} )) && return 0
	log "${2#/nix/store/}: its refusal ($(head -1 "$1.pub" | cut -c1-200)) expired: $([[ $rfr != "$rfs" ]] && print 'the served row changed' ||
	    print "older than ${BUILDER_REFUSAL_SECS:-86400} s"): retried" >&2	# stderr: cand runs in $(...)
	mv -f "$1.pub" "$1.pub.expired"; rm -f "$1.pub.row"; return 1
}
ultimate() { [[ $(nix path-info --json "$1" 2> /dev/null | jq -r '.[].ultimate') == true ]]; }	# built by this host's daemon
# started <log> <drv>^<o>: did the build of the drv itself begin? If not, an input failed first (a fetch: hackage's "range not
# delivered", github's 429 as a hash mismatch; a stalled substitution killed at BUILDER_BUILD_SECS): never the out's fault (idle1)
# shortcut: an input that fails for good is retried every tick (a fetch error costs seconds, a stall BUILDER_BUILD_SECS); give it
# a short-lived memo if one ever shows up
started() { grep -qF -e "building '${2%^*}'" -e "checking outputs of '${2%^*}'" -e "builder for '${2%^*}'" -e "derivation '${2%^*}' may not be deterministic" "$1"; }
unserved() { [[ -s $BUILDER_STATE/pub/${1##*/} ]] || ! served "$1" > /dev/null; }	# not served, or our submission of it is pending
wsw() {	# wsw <pname> <drv>: sweep that drv's fixed W (/var/tmp/<kind>-<buildKey>) by its key, unless its owner runs a process (root,
	# BUILDER_WSWEEP); $wk = the key (empty: none)
	wk=$(bounded 120 nix derivation show "$2" 2> /dev/null | dnorm | jq -r '.[].env.buildKey // empty'); [[ $wk == +([0-9a-f]) ]] || wk=
	[[ -n $wk && -n ${BUILDER_WSWEEP:-} && $(/usr/bin/id -u) == 0 ]] && /usr/bin/ksh93 "$BUILDER_WSWEEP" 0 "$wk" | while read -r l; do log "$1: $l"; done
	return 0
}
nowsrv() {	# nowsrv <pname> <out> <step>: is <out> served now (another publisher's, while this job built or gated it)? Then rc 0,
	# fserved=1, logged: the step and those after it are skipped (ghc-9.10.3 on a solnix build host, 2026-11-18: 2 h 53 min in the NAR
	# scan of an out another publisher had served for hours). Never memo'd; firsts() counts it as served, so the job votes as usual.
	served "$2" > /dev/null || return 1
	fserved=1; log "$1: $2 is served now (published elsewhere): $3 and what follows are skipped here"
}
fbuild() {	# fbuild <pname> <out> <drv>^<output>: the first build and every gate before a submission; rc 0 with the stage dir in $fst.
	# fwait=<the unserved references> when it only waits for them (firsts() retries it after a sibling or a dependency publishes);
	# fserved=1 when the out was served elsewhere meanwhile (nowsrv)
	typeset fm=$BUILDER_STATE/tried/${3##*/} f x= w h k fr= fy=
	# a copy that came from elsewhere (not ultimate) is rebuilt here against itself: SAME makes it this host's build too
	nix-store --check-validity "$2" 2> /dev/null && ! ultimate "$2" && fr=--rebuild
	# --rebuild checks EVERY output against the copy here, and nix refuses when one is missing ("some outputs of ... are not valid,
	# so checking is not possible": a solnix host harfbuzz, melody glib, memo'd 11-11): build the missing ones first; the next tick compares
	[[ -n $fr ]] && for f in $(nix-store -q --outputs "${3%^*}"); do nix-store --check-validity "$f" 2> /dev/null || { fr=; break; }; done
	# deps first BEFORE the build when the out is here already (its references are known): no (re)build that ends waiting for them
	if nix-store --check-validity "$2" 2> /dev/null; then
		for f in $(nix-store -q --references "$2"); do [[ $f == "$2" ]] || served "$f" > /dev/null || x="$x ${f#/nix/store/}"; done
		[[ -z $x ]] || { fwait=$x; log "$1: $2 waits for its references to be served first:$x"; return 1; }
	fi
	nowsrv "$1" "$2" "the first build" && return 1
	log "$1: first build of $3 ($C cores)${fr:+ (--rebuild: the copy here was not built here)}"
	bounded -f "$BUILDER_BUILD_SECS" nice -n "$BUILDER_NICE" nix build --option cores "$C" $fr --out-link "$J/root-pub" "${3%^*}^*" > "$fm.publog" 2>&1 ||
	    { x="the first build of $3 failed${fr:+ or differs from the copy here} ($fm.publog)"
	      # a killed or ENOSPC'd build leaves its fixed W (no EXIT trap ran), and the next build of this drv, maybe as another nixbld
	      # uid, cannot remove it (melody nodejs 18 GB, 11-15; desk11 llvm-clang): swept now by key, while its owner is idle
	      wsw "$1" "${3%^*}"
	      if egrep -q "No space left on device|is not valid|are not valid, so checking|cannot remove '/var/tmp/[a-z]+-[0-9a-f]+'|killed a hung download again|/\.lock exists \(another build" "$fm.publog" || ! started "$fm.publog" "$3"
	      then log "decline $1: $x: the host or an input, not the out (the drv itself $(started "$fm.publog" "$3" && print started || print 'never started')): not memo'd, a later tick retries"
	      else print -r -- "$x" > "$fm.pub"; log "decline $1: $x"; fi; return 1; }
	[[ -n $fr ]] || ultimate "$2" || { log "decline $1: $2 was not built here (not ultimate)"; return 1; }
	# this store's copy intact (never repaired here: --repair-path on a shared host is forbidden)
	nix-store --verify-path "$2" > /dev/null 2>&1 || { print -r -- "nix-store --verify-path $2 failed: this store's copy is damaged" > "$fm.pub"; log "decline $1: $(<"$fm.pub")"; return 1; }
	# every served sibling output of the drv is the NAR built here: one NOT valid here was just built by drv^*, and --check below
	# compares only this host's two builds, so it cannot see an out of this build next to a -lib/-debug of another (measured)
	for f in $(nix-store -q --outputs "${3%^*}"); do [[ $f == "$2" ]] && continue; h=$(served "$f") || continue
		k=$(nix-store -q --hash "$f" 2> /dev/null) || { log "decline $1: its served sibling $f is not valid here (a later tick)"; return 1; }
		[[ $h == "$k" ]] && continue
		print -r -- "cache.solnix.io serves its sibling $f with $h, this host built $k: $2 would be from another build" > "$fm.pub"; log "decline $1: $(<"$fm.pub")"; return 1
	done
	# deps first: every reference already served, else wait (not memo'd: a later tick, or another publisher, serves them)
	for f in $(nix-store -q --references "$2"); do [[ $f == "$2" ]] || served "$f" > /dev/null || x="$x ${f#/nix/store/}"; done
	[[ -z $x ]] || { fwait=$x; log "$1: $2 waits for its references to be served first:$x"; return 1; }
	# pre-submit-check.sh --leaf: the second build (--check SAME), drv-gate --leaf, publish-gate, store, closure, log, deps, the
	# stamp. A drv-leaf stamp for this out and NarHash from an earlier tick stands (a store path never changes): no third build.
	typeset fk=drv-leaf fa=--leaf; [[ -n ${EA:-} ]] && fk="drv-closure" fa="--eval $EA $BUILDER_SYSTEM $EC $EB"
	[[ -n ${EA:-} ]] && { rowed "$2" && fk=drv-leaf; fk=$fk$'\t'"eval:$EA:$BUILDER_SYSTEM:$EC:$EB"; }
	h=$(nix-store -q --hash "$2"); k=$BUILDER_STATE/stamps/${h#sha256:}.ok
	if [[ -s $k && $(cut -f1 "$k") == "$2" && $(cut -f5- "$k") == "$fk" ]]; then log "$1: pre-submit-check ${fa%% *} passed on an earlier tick ($k)"
	elif nowsrv "$1" "$2" "pre-submit-check (--check, the NAR scan)"; then return 1
	else
		# the --check builds in this drv's fixed W (/var/tmp/<kind>-<buildKey>) again, maybe as another nixbld uid, which cannot remove
		# a W the first build left (the aarch64 host a64t openssl, 2026-11-04: 13 h memo'd). NixOS's sandbox gives each build its own /build; here
		# that W goes first, unless its owner runs any process (a live build). The tick-start sweep cannot: this tick's first build made it.
		wsw "$1" "${3%^*}"; x=$wk
		# --check builds with this job's cores, as the first build did: with nix.conf cores = 0, NIX_BUILD_CORES is 0, and a recipe's
		# `gmake -j${NIX_BUILD_CORES:-8}` is `gmake -j0`, which fails (a solnix host pcre2 (B), 2026-11-06). NIX_CONFIG reaches pre-submit's nix-store.
		( export GATE_STAMP_DIR=$BUILDER_STATE/stamps GATE_PYTHON=$BUILDER_PYTHON GATE_FLAKE=$BUILDER_FLAKE NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG
}cores = $C"; bounded -f "$BUILDER_BUILD_SECS" bash "$BUILDER_GATES/scripts/pre-submit-check.sh" $fa "$2" ) > "$fm.presubmit" 2>&1; f=$?
		if (( f != 0 )) || ! grep -q "^PASS $2 " "$fm.presubmit"; then
			w=$(grep -E '^  [a-z]+: FAIL' "$fm.presubmit" | cut -d: -f1 | tr -d ' ' | paste -sd, -)
			# the host, not the out: a full disk, a path GC'd mid-check, or a W of another uid in the way. pre-submit keeps one line of
			# a failed --check, so the check's log (nix log: the last build's, measured on chef2) is read for this drv's OWN W only,
			# which fails a build at its first line (rm; mkdir: GNU or illumos wording): a check that prints another key's W and then
			# DIFFERS is still memo'd. A host failure is not memo'd: a later tick retries.
			# (the drv gate's served-state probe blind: the cache did not answer it, which says nothing of the out)
			fy=$(grep -E "No space left on device|is not valid|killed a hung download again|leaf mode cannot judge" "$fm.presubmit" | head -1)
			[[ -z $fy && -n $x && ,$w, == *,check,* ]] && fy=$(bounded 120 nix log "${3%^*}" 2> /dev/null | grep -E "/var/tmp/[a-z]+-${x}['\"]?[:;] (Permission denied|File exists)" | head -1)
			[[ -z $fy && ,$w, == *,check,* ]] && fy=$(bounded 120 nix log "${3%^*}" 2> /dev/null | egrep '/\.lock exists \(another build' | head -1)
			[[ -n $fy ]] && { log "decline $1: the host, not the out, failed pre-submit-check.sh ${fa%% *} $2 (${fy:0:200}; $fm.presubmit): not memo'd, a later tick retries"; return 1; }
			# rc 2 = setup (no python, served file unreachable), or only deps (served since our check): not the out's fault
			(( f == 1 )) && [[ ${w:-deps} != @(deps|inputs|deps,inputs) ]] && print -r -- "pre-submit-check.sh ${fa%% *} failed: ${w:-?} ($fm.presubmit)" > "$fm.pub"
			log "decline $1: pre-submit-check.sh ${fa%% *} $2 rc=$f (${w:-setup}; $fm.presubmit)"; return 1
		fi
	fi
	# the cap (subpoll): built and gated (the stamp stands), staged and submitted once fewer are in flight (first1's slot is the check)
	x=$(inflight); (( x < BUILDER_PUBLISH_SLOTS )) ||
	    { log "$1: $x submissions in flight, the cap (BUILDER_PUBLISH_SLOTS=$BUILDER_PUBLISH_SLOTS): $2 is submitted on a later tick"; return 1; }
	nowsrv "$1" "$2" "the stage" && return 1
	# every input this store holds for the drv is intact: root's writes land in the store unseen (2026-11-29: an llvm built and
	# published against a python with stray __pycache__), and --check above rebuilt from those same inputs
	x=$(nix-store -qR --include-outputs "${3%^*}" 2> /dev/null | grep -v '\.drv$' | while read -r f; do
		nix-store --check-validity "$f" 2> /dev/null && print -r -- "$f"; done | xargs nix-store --verify-path 2>&1 > /dev/null) ||
	    { log "decline $1: an input of ${3%^*} fails nix-store --verify-path, so its build is not this drv's ($(print -r -- "$x" | head -1 | cut -c1-200)): not memo'd, a later tick retries"; return 1; }
	# the stage: a file:// cache holding the out's NAR and narinfo, with its references' served narinfos (nix copy needs them valid there)
	fst=$(mktemp -d "$BUILDER_STATE/pub/stage.XXXXXX") || return 1
	for f in $(nix-store -q --references "$2"); do [[ $f == "$2" ]] && continue; x=${f#/nix/store/}
		curl -sf -m 30 -o "$fst/${x%%-*}.narinfo" "$BUILDER_CACHE/${x%%-*}.narinfo" || { log "decline $1: cannot fetch the served narinfo of $f"; return 1; }; done
	print -r -- "$2" > "$fst.paths"; nix path-info --json "$2" > "$fst.pathinfo" 2> /dev/null &&
	    bounded 1800 nix copy --no-recursive --to "file://$fst?compression=xz" "$2" > "$fst.log" 2>&1 || { log "decline $1: cannot stage $2 ($fst.log)"; return 1; }
}
inflight() {	# submissions in flight: this tick's submitter calls (pub/slot.*) and earlier submissions validation has not answered yet
	# (pub/<out>: last state not proposed|approved|promoted|rejected), each for at most BUILDER_PUBLISH_POLL s (one the site lost frees it)
	# One that is served has its answer, though no tick has asked for it yet: a long tick would hold its slot for all that time.
	typeset ifp
	{ ls -d "$BUILDER_STATE"/pub/slot.* 2> /dev/null | sed 's/.*/slot/'; for ifp in "$BUILDER_STATE"/pub/????????????????????????????????-*; do
		[[ -f $ifp ]] && ! served "/nix/store/${ifp##*/}" > /dev/null && cat "$ifp"; done; } |
	    nawk -F'\t' -v t="$(printf '%(%s)T' now)" -v c="$BUILDER_PUBLISH_POLL" '$0 == "slot" || (NF >= 5 && $4 !~ /^(proposed|approved|promoted|rejected)$/ && t - $5 < c) {n++} END {print n + 0}'
}
slot() {	# slot: take a publish slot ($BUILDER_STATE/pub/slot.<n>: $fn) while fewer than BUILDER_PUBLISH_SLOTS are in flight ($fq), counted
	# and taken under pub/lock.slots so the parallel jobs of a tick never overshoot (the tick-start sweep removes a killed tick's lock.*)
	typeset fsw=0
	until mkdir "$BUILDER_STATE/pub/lock.slots" 2> /dev/null; do (( (fsw += 1) < 120 )) || { fq='?'; return 1; }; sleep 1; done
	fq=$(inflight) fn=0
	(( fq < BUILDER_PUBLISH_SLOTS )) && while (( (fn += 1) <= BUILDER_PUBLISH_SLOTS )); do mkdir "$BUILDER_STATE/pub/slot.$fn" 2> /dev/null && break; done
	rmdir "$BUILDER_STATE/pub/lock.slots"; (( fn >= 1 && fn <= BUILDER_PUBLISH_SLOTS ))
}
fsubmit() {	# fsubmit <out> <log> <cache-submit.py args>: the submitter (BUILDER_SUBMIT: a test hook); sets fres (its result) and fsid
	typeset o=$1 l=$2; shift 2	# a --poll in the args overrides the default (the last one wins)
	set -- --key "$BUILDER_PUBLISH_KEY" --builder "$BUILDER_PUBLISH_ID" --poll "$BUILDER_PUBLISH_POLL_FIRST" "$@"
	if [[ -n ${BUILDER_SUBMIT:-} ]]; then set -- $BUILDER_SUBMIT "$@"; else set -- "$BUILDER_PYTHON" "$BUILDER_GATES/scripts/cache-submit.py" "$@"; fi
	bounded $(( BUILDER_PUBLISH_POLL + 900 )) "$@" > "$l" 2>&1	# the ceiling: the upload of a large NAR runs inside it too
	fsid=$(sed -n 's/^  submission \([^ ]*\) .*/\1/p; s/^STATUS \([^ ]*\)$/\1/p' "$l" | tail -1)
	fres=$(sed -n 's/^  result: //p' "$l" | tail -1)
	[[ -n $fres ]] || fres="plan $(nawk -v p="$o" '$2 == p && $1 ~ /^[A-Z][A-Z-]+$/ && $1 !~ /^(SUBMIT|DRY-RUN|STATUS)$/ {print $1}' "$l")"	# its plan line
}
fverify() {	# fverify <out> <NarHash built here>: cache.solnix.io serves <out> with that NarHash, an 8UNr-only client fetches and
	# verifies the NAR, and a key that signs nothing is refused (a check that cannot fail proves nothing). The CDN may lag.
	typeset fh fx ft=0 fn fo=$2
	while :; do
		fx=$(mktemp -d "$BUILDER_STATE/pub/xdg.XXXXXX")	# an empty narinfo cache: a stale local answer cannot pass
		fh=$(served "$1") && [[ $fh != "$fo" ]] && { log "decline ${1#/nix/store/}: cache.solnix.io serves $fh, this host built $fo (another build was published)"; find "$fx" -depth -delete; return 1; }
		[[ -n $fh ]] && ( export XDG_CACHE_HOME=$fx; bounded 1800 nix store verify --store "$BUILDER_CACHE" --trusted-public-keys "$BUILDER_CACHE_KEY" "$1" ) > "$fx.ok" 2>&1 &&
		    ! ( export XDG_CACHE_HOME=$fx/n; bounded 300 nix store verify --no-contents --store "$BUILDER_CACHE" \
		          --trusted-public-keys bogus-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= "$1" ) > "$fx.neg" 2>&1 &&
		    grep -q untrusted "$fx.neg" && { find "$fx" -depth -delete; rm -f "$fx".*; return 0; }
		fn="served ${fh:-nothing}; 8UNr: $(tail -1 "$fx.ok" 2> /dev/null | cut -c1-160); bogus key: $(tail -1 "$fx.neg" 2> /dev/null | cut -c1-120)"
		find "$fx" -depth -delete; rm -f "$fx".*
		(( (ft += 1) < 8 )) || { log "decline ${1#/nix/store/}: the client check failed: $fn"; return 1; }
		sleep "${BUILDER_VERIFY_WAIT:-20}"
	done
}
settle() {	# settle: a pending submission (pub/<out>) that is served, and that no job asked about since the last tick began ($BUILDER_STATE/tick),
	# still gets first1's check: the served NarHash is this host's and an 8UNr-only client verifies it. Then its record goes. A
	# dependency needs this: once served it is in no dry run, so deps() never comes back to it. A record an eval pin names is its job's.
	# In the background: JOBMAX as in job(), and first()'s lock, so a job never polls the record at the same time.
	JOBMAX=0; typeset sf so sn sh
	for sf in "$BUILDER_STATE"/pub/????????????????????????????????-*; do
		[[ -s $sf && $sf -ot $BUILDER_STATE/tick.last ]] || continue; so=/nix/store/${sf##*/}
		grep -qsF -- "$so" "$BUILDER_STATE"/pub/eval.* && continue
		sh=$(served "$so") && mkdir "$BUILDER_STATE/pub/lock.${so##*/}" 2> /dev/null || continue
		sn=$(cut -f3 "$sf")
		if [[ $sh != "$sn" ]]; then rm -f "$sf"; log "WARN: ${so#/nix/store/} is served with $sh, this host submitted $sn: another build was published"
		elif fverify "$so" "$sn"; then rm -f "$sf"; log "settled ${so#/nix/store/}: served with this host's NarHash $sn, an 8UNr-only client verified it"; fi
		rmdir "$BUILDER_STATE/pub/lock.${so##*/}"
	done
}
first() {	# first <pname> <out> <drv>^<output>: first1, holding $BUILDER_STATE/pub/lock.<out>, so two jobs of one tick (an out's own job and
	# a dependent's, deps first; two dependents of one reference) never build and submit the same out at once: the second goes on
	typeset flk=$BUILDER_STATE/pub/lock.${2##*/} flr fdk=${3%^*}; fdk=$BUILDER_STATE/pub/lock.drv.${fdk##*/}
	mkdir -p "$BUILDER_STATE/pub"; mkdir "$flk" 2> /dev/null || { log "$1: ${2#/nix/store/} is being published by another job of this tick"; return 1; }
	# and pub/lock.drv.<drv>: its outputs share one build log, which nix empties when any build of the drv starts, so one job's --check
	# leaves another's gate nothing to judge (gcc's out and lib, 2026-12-31)
	mkdir "$fdk" 2> /dev/null || { log "$1: another output of ${3#/nix/store/} is being gated by another job of this tick"; rmdir "$flk"; return 1; }
	first1 "$@"; flr=$?; rmdir "$flk" "$fdk"; return $flr
}
first1() {	# first1 <pname> <out> <drv>^<output>: publish this host's first build of a served row's unserved out. rc 0 when it is
	# served with our NarHash and the client check passed ($nar: the served NarHash; the caller claims), else 1 (logged).
	typeset fm=$BUILDER_STATE/tried/${3##*/} fp=$BUILDER_STATE/pub/${2##*/} fb=$BUILDER_STATE/pub/backoff fl fst= fsid= fres= fz fn fq fss fv
	mkdir -p "$BUILDER_STATE/pub" "$BUILDER_STATE/stamps" "${fm%/*}"; fl=$fm.submit
	[[ -n ${EA:-} ]] || rowed "$2" || { log "decline $1: $2 is not an out of the served recipes.tsv: never published from here"; return 1; }
	if [[ -s $fp ]]; then fsubmit "$2" "$fl" --status="$(cut -f1 "$fp")" --poll 0	# one request: the next tick asks again (a 429 is /begin's)
		# pub/<out>: <id> <submitted, UTC> <NarHash> <last state> <submitted, epoch> (an entry from before subpoll gets its epoch now)
		fss=$(sed -n 's/^  status: \([^ ]*\).*/\1/p' "$fl" | tail -1); [[ $fss == +([a-z_]) ]] || fss=	# a state, not "HTTP 503"
		[[ -n $fss ]] && fz=$(nawk -F'\t' -v s="$fss" -v t="$(printf '%(%s)T' now)" 'BEGIN {OFS = "\t"} NR == 1 {$4 = s; if ($5 == "") $5 = t; print}' "$fp") && print -r -- "$fz" > "$fp"
	else
		fz=$(printf '%(%s)T' now); [[ -s $fb ]] && (( $(<"$fb") > fz )) && { log "$1: new submissions back off for $(( $(<"$fb") - fz )) s more (429)"; return 1; }
		# never the seed path (an eval job's deps first first-published solnix-seed-build-tools from a solnix host, 2026-11-24). The
		# drv gate's verdict line on the drv itself, --closure (no served-state probe); none (killed, unreadable): not now, no memo.
		fv=$( export GATE_PYTHON=$BUILDER_PYTHON; bounded 600 bash "$BUILDER_GATES/scripts/drv-gate.sh" --closure "${3%^*}" 2>&1 | grep -F "${3%^*} (closure mode: ")
		[[ $fv == @(PASS|FAIL)\ * ]] || { log "decline $1: the drv gate gave no verdict on ${3%^*} (the seed check): a later tick retries"; return 1; }
		[[ $fv == *'the root itself is EXEMPT'* ]] &&
		    { print -r -- "${3%^*} is exempt in the drv gate (the seed path): infra publishes it, never a builder" > "$fm.pub"; log "decline $1: $(<"$fm.pub")"; return 1; }
		fbuild "$1" "$2" "$3" || { [[ -n $fst ]] && { find "$fst" -depth -delete; rm -f "$fst".*; }; return 1; }
		slot || { find "$fst" -depth -delete; rm -f "$fst".*
			log "$1: $fq submissions in flight, the cap (BUILDER_PUBLISH_SLOTS=$BUILDER_PUBLISH_SLOTS): $2 is submitted on a later tick"; return 1; }
		set -- "$1" "$2" "$3" --cache-dir "$fst" --paths "$fst.paths" --pathinfo "$fst.pathinfo" --stamps "$BUILDER_STATE/stamps"
		[[ -n ${EA:-} ]] && set -- "$@" --eval "$EA" "$BUILDER_SYSTEM" "$EC" "$EB" ${EN:+--flake-nar-hash "$EN"}
		[[ $BUILDER_PUBLISH == 1 ]] && set -- "$@" --submit
		log "$1: submitting $2 as $BUILDER_PUBLISH_ID$([[ $BUILDER_PUBLISH == dry ]] && print ' (BUILDER_PUBLISH=dry: no /begin)')"
		fsubmit "$2" "$fl" "${@:4}"
		# /begin's 403 "address not registered": the egress address changed under a registration (infra's Traefik edge, 2026-11-16 19:57Z:
		# the sparcv9 builder 403'd until a restart registered it anew): register now, then submit once more (the same stage and slot)
		[[ $fres == begin-failed && $BUILDER_EGRESS == 1 ]] && grep -q '^  begin: HTTP 403 .*not registered' "$fl" &&
		    { log "$1: /begin answered 403 (address not registered): registering egress, then submitting $2 once more"; egress; fsubmit "$2" "$fl" "${@:4}"; }
		fss=$(sed -n 's/^  status: \([^ ]*\).*/\1/p' "$fl" | tail -1); [[ $fss == +([a-z_]) ]] || fss=
		# not resolved in BUILDER_PUBLISH_POLL_FIRST s (finalizing: the site validates; or tier 1's proposed): later ticks ask its
		# status (never a second submission of the same out). Written before the slot is let go, so inflight never misses it.
		# shortcut: a submission that never resolves stays pending; rm $BUILDER_STATE/pub/<out> to submit again
		[[ -n $fsid && $fres == @(proposed|approved|finalized*) ]] && printf '%s\t%s\t%s\t%s\t%s\n' "$fsid" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(nix-store -q --hash "$2")" \
		    "${fss:-${fres%-timeout}}" "$(printf '%(%s)T' now)" > "$fp" &&
		    [[ -n ${EA:-} ]] && printf '%s\t%s\t%s\t%s\n' "$EA" "$EB" "$EC" "$2" > "$BUILDER_STATE/pub/eval.${1//[!A-Za-z0-9._+-]/_}"	# later ticks: this commit
		rmdir "$BUILDER_STATE/pub/slot.$fn"; find "$fst" -depth -delete; rm -f "$fst".*
	fi
	case $fres in
	promoted|'plan PUBLISHED')
		fverify "$2" "$([[ -s $fp ]] && cut -f3 "$fp" || nix-store -q --hash "$2")" || return 1
		rm -f "$fp" "$BUILDER_STATE/pub/eval.${1//[!A-Za-z0-9._+-]/_}"; print ok > "$fm"; nar=$(served "$2"); : > "$J/worked"	# tried/<drv> ok: the rebuild path never builds it again
		log "$1: published $2 ($fres${fsid:+ $fsid}), NarHash $nar: an 8UNr-only client verified it"; return 0 ;;
	proposed|approved) log "$1: $2 is $fres (${fsid:-?}): waiting for review (tier 1); polled on later ticks"; return 1 ;;
	finalized*|unknown-timeout) [[ -s $fp ]] && { log "$1: $2 is ${fss:-not answered} (${fsid:-?}): the site validates it; its status is asked on a later tick"; return 1; }
		log "$1: submission of $2 ${fsid:+$fsid }ended '$fres' ($fl); submitted again on a later tick"; return 1 ;;
	rejected) print -r -- "rejected (${fsid:-?}): $(grep '^  status:' "$fl" | tail -1 | cut -c11-400)" > "$fm.pub"; rm -f "$fp" "$BUILDER_STATE/pub/eval.${1//[!A-Za-z0-9._+-]/_}"; log "decline $1: $(<"$fm.pub")"; return 1 ;;
	backoff\ +([0-9])) print $(( $(printf '%(%s)T' now) + ${fres#backoff } )) > "$fb"; log "$1: /begin answered 429: backing off ${fres#backoff } s"; return 1 ;;
	'plan READY') log "dry run: would submit $2 as $BUILDER_PUBLISH_ID ($fl)"; return 1 ;;
	'plan DRV-GATE-FAIL'|'plan BAD-LOCAL') print -r -- "cache-submit.py planned ${fres#plan } ($fl)" > "$fm.pub"; log "decline $1: $(<"$fm.pub")"; return 1 ;;
	*) log "$1: submission of $2 ${fsid:+$fsid }ended '${fres:-nothing}' ($fl); $([[ -s $fp ]] && print polled || print submitted again) on a later tick"; return 1 ;;
	esac
}
firsts() {	# firsts <pname> <drv_for lines>: first-publish every unserved listed output of one drv, one submission each (first()), the
	# primary (line 1) last, so a sibling refused here stops the job before the primary is offered; in passes until one makes no
	# progress: an out that references an unserved sibling waits (fbuild sets fwait) and goes in a later pass, after it (deps first).
	# Deps first (fleet9): an out that waits for an unserved reference a served row names (fdep) first-publishes that reference
	# in a pass before it: the newest row's out of another (pname, version) whose job voted an older row, or has no job (A2).
	# rc 0: every listed out is served and the primary was published now ($nar: claim it); 2: every listed out is served and the
	# primary was served before (the rebuild path proves it; no build when this host's own build is the served NAR); 1: not yet
	typeset g gx gt= gz gk= gw gq gr gs= gn=1 gy= gl=${2%%$'\n'*} gp gd; gp=${gl%% *} gd=${gl#* }
	# "<out>@<drv>^<output>" pairs: '@' is in no store path, while '=' is (tomlc99-0.pre+date=2022-04-04)
	for g in $(print -r -- "$2" | nawk '{l[NR] = $1 "@" $2} END {for (i = NR; i > 0; i--) print l[i]}'); do gx=${g%@*} gs="$gs $gx"
		unserved "$gx" || continue
		# refused here before (rejected, a failed gate): this host cannot complete the job; held before any build (a human's)
		[[ ! -s $BUILDER_STATE/pub/${gx##*/} ]] && refused "$BUILDER_STATE/tried/${g##*/}" "$gx" &&
		    { log "held $1: newest $gx refused here ($(<"$BUILDER_STATE/tried/${g##*/}.pub"))"; return 1; }
		gt="$gt $g"
	done; gz=$gt gs="$gs "
	while (( gn )) && [[ -n $gt ]]; do gn=0 gw= gq=
		for g in $gt; do fwait= fserved=
			if first "$1" "${g%@*}" "${g#*@}"; then gn=1 gk="$gk ${g%@*}"; [[ ${g%@*} == "$gp" ]] && gy=$nar
			elif [[ -n $fserved ]]; then gn=1 gk="$gk ${g%@*}"	# served elsewhere meanwhile: as good as published, for what waits on it
			elif refused "$BUILDER_STATE/tried/${g##*/}" "${g%@*}"; then	# refused now (first() logged why): a human's, or a row fix
				[[ " $gz " == *" $g "* ]] && gx="newest ${g%@*}" || gx="its reference ${g%@*}"
				log "held $1: $gx refused here ($(<"$BUILDER_STATE/tried/${g##*/}.pub"))"; return 1
			elif [[ -n $fwait ]]; then gw="$gw $g"	# waits for a sibling or a reference: retried after this pass
				for gr in $fwait; do gr=/nix/store/$gr; [[ $gs == *" $gr "* ]] && continue; gs="$gs$gr "
					fdep "$1" "$gr" && gq="$gq${fdv:+ $fdv}" gn=1; done
			fi
		done; gt="$gq$gw"	# deps before what waits for them; a proposal, a 429, no slot: polled on a later tick
	done
	# each out unserved at the start published AND client-verified now (a promoted out that fails the 8UNr check is served too)
	for g in $gz; do [[ " $gk " == *" ${g%@*} "* ]] || { [[ $2 == *$'\n'* ]] && log "$1: ${g%@*} is not published yet: the job is claimed once every listed out is"; return 1; }; done
	[[ -n $gy ]] && { nar=$gy; return 0; }
	nar=$(served "$gp") || return 1
	ultimate "$gp" && [[ ! -f $BUILDER_STATE/tried/${gd##*/} && $(nix-store -q --hash "$gp" 2> /dev/null) == "$nar" ]] &&
	    { print ok > "$BUILDER_STATE/tried/${gd##*/}"; log "$1: $gp was built here and is the served NAR $nar"; }
	return 2
}
fdep() {	# fdep <pname> <ref>: may firsts() first-publish <ref>, an unserved reference of an out it publishes? A served row names it,
	# its deriver is in this store, and it passes cand (served inputs only, never refused here); then fdv="<ref>@<drv>^<output>"
	# (rc 0, the drv rooted for the job; fdv empty when it is served now), else rc 1 (it waits; `held` when refused here: a human's)
	typeset xv xo xc; fdv=	# x*: name() functions share the caller's scope (fverify has an fo)
	rowed "$2" && xv=$(nix-store -q --deriver "$2" 2> /dev/null) && [[ $xv == /nix/store/*.drv && -e $xv ]] || return 1
	xc=$(memrow "$2") && { log "$1: its reference $2: $xc: never built here (it waits)"; return 1; }
	xo=$(bounded 120 nix derivation show "$xv" 2> /dev/null | dnorm | jq -r --arg p "$2" '.[].outputs | to_entries[] | select(.value.path == $p) | .key') && [[ -n $xo ]] || return 1
	xc=$(cand "$2" "$xv^$xo" "dep-${2:11:12}" "root-dep.${2:11:32}"); case $? in
	# shortcut: only a reference valid here (built here as the waiter's input) gets this far; one that is not makes the waiter's dry
	# run build it (cand rc 2: it waits). Deps first on the drv graph (publish the input before the dry run) if that is ever needed.
	0) [[ $xc == first ]] || { log "$1: its reference $2 is served now"; return 0; }	# (another job published it): retry the waiter
	   log "$1: deps first: first-publishing its reference $2 ($xv^$xo), the out of a served row"; fdv="$2@$xv^$xo" ;;
	3) log "held $1: its reference $2 refused here ($xc)"; return 1 ;;
	*) log "$1: its reference $2 cannot be published here yet: $xc"; return 1 ;;
	esac
}
deps() {	# deps <pname> <cand's $J/deps-<rev>>: deps first on the drv graph (pub8). One pass, bottom-up: first-publish (firsts) each
	# unserved out listed whose own dry run builds nothing here now (cand: served inputs only), so an input published in the pass
	# lets the next one go in it. One that waits (its inputs are pending, or have no row) is passed over by every job for the rest of
	# the tick (pub/lock.wait.<out>), and at most BUILDER_DEPS_MAX new builds start a tick (pub/lock.dep.<n>); the tick-start sweep
	# removes both. A BUILDER_SKIP row's out (a seed row), or one BUILDER_MEMORY_HEAVY rules out here, is never built here: it waits.
	# rc 0: an out was published (the caller dry-runs again); 3: one is refused here (`held`); 1: none.
	typeset ux ul uc ud=1 ui us=${BUILDER_SKIP:-} up um	# u*: name() functions share the caller's scope (ready's, firsts' and fbuild's differ)
	us=${us// /'|'}; mkdir -p "$BUILDER_STATE/pub"
	for ux in $(nawk '{print $1 "@" $2}' "$2"); do ul=${ux#*@} ux=${ux%%@*}	# a list, not `read`: nothing below may eat it from stdin
		unserved "$ux" && [[ ! -d $BUILDER_STATE/pub/lock.${ux##*/} && ! -d $BUILDER_STATE/pub/lock.wait.${ux##*/} ]] || continue
		up=$(nawk -F'\t' -v o="$ux" 'NR > 1 && $9 == o {print $1; exit}' "$BUILDER_STATE/recipes.tsv")
		[[ -n $us && $up == @($us) ]] && { mkdir "$BUILDER_STATE/pub/lock.wait.${ux##*/}" 2> /dev/null &&
		    log "$1: deps first: its input $ux is $up's, a BUILDER_SKIP row: never built here (it waits)"; continue; }
		um=$(memrow "$ux") && { mkdir "$BUILDER_STATE/pub/lock.wait.${ux##*/}" 2> /dev/null &&
		    log "$1: deps first: its input $ux is $up's: $um: never built here (it waits)"; continue; }
		uc=$(cand "$ux" "$ul" "dep-${ux:11:12}" "root-dep.${ux:11:32}"); case $? in
		0) [[ $uc == first ]] || continue ;;	# served now
		3) log "held $1: its input $ux refused here ($uc)"; return 3 ;;
		*) mkdir "$BUILDER_STATE/pub/lock.wait.${ux##*/}" 2> /dev/null && log "$1: deps first: its input $ux waits: $uc"; continue ;;
		esac
		if [[ ! -s $BUILDER_STATE/pub/${ux##*/} ]]; then	# a new build (a pending submission is only polled): one of this tick's
			ui=0; while (( (ui += 1) <= BUILDER_DEPS_MAX )); do mkdir "$BUILDER_STATE/pub/lock.dep.$ui" 2> /dev/null && break; done
			(( ui <= BUILDER_DEPS_MAX )) || { mkdir "$BUILDER_STATE/pub/lock.wait.${ux##*/}" 2> /dev/null &&
			    log "$1: deps first: this tick's BUILDER_DEPS_MAX=$BUILDER_DEPS_MAX input builds are taken: $ux waits for a later tick"; break; }
		fi
		log "$1: deps first: first-publishing its input $ux ($ul), the out of a served row"
		firsts "$1" "$ux $ul"; (( $? == 1 )) || ud=0
	done
	return $ud
}
ready() {	# ready <pname> <outs>: 0 when the out ($out) was rebuilt here and is the NAR cache.solnix.io serves ($nar); else log why not.
	# A job lists every served out of its (pname, version), from several batches. Each commit (revs) that evaluates to one of
	# them is a candidate, tried newest row first (fleet9: <outs> is in recipes.tsv order): a served one whose dry run builds no
	# non-FOD input here is rebuilt (a vote); an unserved one is first-published (cand says `first`). An older candidate is tried
	# only after a newer SERVED one that cannot be rebuilt here: an unserved newer one that cannot be published here now stops
	# the job (it waits; a vote on the older would close the job and strand the newer row), one refused here holds it (`held`).
	typeset d ds m nh r c why= seen= qu qx kk=0 ki kj; nar= out= crev=; unset ka kr kn
	for r in $(revs "$2"); do
		ds=$(drv_for "$1" "$2" "$r") || continue
		d=${ds%%$'\n'*}	# the primary: the drv's first listed output (its default output when the job lists it)
		[[ " $seen " == *" ${d#* } "* ]] && continue; seen="$seen ${d#* }"
		ka[kk]=$ds kr[kk]=$r kn[kk]=$(rown "$2" "$ds"); kk=$((kk + 1))
	done; d=
	for ki in $(kj=0; while (( kj < kk )); do print "${kn[kj]} $kj"; kj=$((kj + 1)); done | sort -k1,1nr -k2,2n | cut -d' ' -f2); do
		ds=${ka[ki]} r=${kr[ki]} d=${ds%%$'\n'*}
		c=$(cand "${d%% *}" "${d#* }" "$r"); kj=$?
		# past a newer SERVED candidate (why is set only by those), an unserved older one is superseded: never published or waited for
		[[ -n $why ]] && (( kj >= 2 || kj == 0 )) && [[ $kj != 0 || $c == first ]] && kj=1 c="${d%% *} is not served, a newer row's out is: superseded"
		# its inputs first (pub8): publish them (deps), then dry-run again; still unpublished ones (pending, capped) make the job wait
		while (( kj == 4 )); do deps "$1" "$J/deps-${r:0:12}"; case $? in 0) c=$(cand "${d%% *}" "${d#* }" "$r"); kj=$? ;; 3) return 1 ;; *) kj=2 c="$c: it waits for them" ;; esac; done
		(( kj == 0 )) && { nar=$c; break; }
		why="$why${why:+; }$c [${r:0:12}]" d=
		(( kj == 1 )) && continue	# served, but not rebuildable here: an older candidate may be
		(( kj == 3 )) && { log "held $1: newest ${ds%% *} refused here ($c)"; return 1; }
		log "decline $1: $c [${r:0:12}]$( (( kk > 1 )) && print ': the job waits for it (no vote on an older row)')"; return 1
	done
	[[ -n $d ]] || { log "decline $1: ${why:-no packages.$BUILDER_SYSTEM attr at its commit(s) or $flake evaluates to $2}"; return 1; }
	# the newest row's out, unserved, and no commit here evaluates to it (so no candidate stopped above): wait for it all the same
	qx=${2##*,}; print -r -- "$ds" | nawk -v o="$qx" '$1 == o {f = 1} END {exit !f}' || ! unserved "$qx" ||
	    { log "decline $1: the newest row's $qx is not served, and no commit here evaluates to it: the job waits for it (no vote on an older row)"; return 1; }
	out=${d%% *} d=${d#* }; set -- "$1" "$out"
	# sent with the completion: the commit this candidate was evaluated at (head: this tick's locked rev), never rows[].commit:
	# the listing gives the newest row's commit, whatever out was rebuilt (infra 2026-11-05: nasm voted 52d9c3a's out, sent W12's).
	# The commit that added the out's row (origins: infra's batch commit) instead, when it evaluates to the same drv.
	crev=$r; [[ $r == head ]] && { crev=${flake##*[?&]rev=}; crev=${crev%%&*}; }
	qx=$(nawk -F'\t' -v o="$out" '$1 == o {print $2; exit}' "$BUILDER_STATE/origins" 2> /dev/null)
	[[ $qx == +([0-9a-f]) && ${#qx} == 40 && $qx != "$crev" && $(drv_for "$1" "$out" "$qx" | nawk 'NR == 1 {print $2}') == "$d" ]] && crev=$qx
	# the job lists every served out of its drv (gcc's out and -lib, wave6's out and -debug): one completion, with the primary,
	# once every one is served (infra 2026-11-04). A host that may publish first-publishes the unserved ones; any other declines.
	qu=; for qx in $(print -r -- "$ds" | nawk 'NR > 1 {print $1}'); do unserved "$qx" && qu="$qu ${qx#/nix/store/}"; done
	if [[ $nar == first || -n $qu ]]; then
		[[ $nar == first ]] || pubok || { log "decline $1: $2 is served, its sibling output(s)$qu not: the job is claimed once every listed out is (a first publish needs the submit key)"; return 1; }
		if [[ -z $qu ]]; then qx="$2 is not served yet"; elif [[ $nar == first ]]; then qx="$2 and its sibling(s)$qu are not served yet"
		else qx="its sibling(s)$qu are not served yet, $2 is"; fi
		log "$1: candidate ${r:0:12} $d (first publish: $qx)${why:+ (skipped: $why)}"
		firsts "$1" "$ds"; c=$?; (( c == 2 )) || return $c
	fi
	log "$1: candidate ${r:0:12} $d${why:+ (skipped: $why)}"
	m=$BUILDER_STATE/tried/${d##*/}
	[[ -s $BUILDER_BEARER_FILE ]] || { log "dry run: would fetch $2 and rebuild $d"; return 1; }	# no fetch or CPU for what it cannot claim
	# --rebuild compares the new build with the LOCAL copy, so that copy must be the served NAR (a copied-in one may not be).
	# Rooted for the job's life ($J/root-out) so a GC (min-free) cannot delete it before --rebuild compares against it.
	bounded 1800 nix-store --add-root "$J/root-out" -r "$2" > /dev/null 2>&1 && nh=$(nix-store -q --hash "$2") || { log "decline $1: cannot fetch the served $2"; return 1; }
	[[ $nh == "$nar" ]] || { log "decline $1: the local $2 has $nh, cache.solnix.io serves $nar"; return 1; }
	[[ -f $m ]] && { log "$1: rebuilt and matched on an earlier tick ($m)"; return 0; }
	mkdir -p "${m%/*}"; log "$1: rebuilding $d ($C cores)"
	bounded -f "$BUILDER_BUILD_SECS" nice -n "$BUILDER_NICE" nix build --option cores "$C" --no-link --rebuild "$d" > "$m.log" 2>&1 ||
	    { print -r -- "nix build --rebuild $d failed rc=$? ($m.log)" > "$m"
	      # a full disk or a store path GC'd mid-job says nothing about the recipe: no memo, so a later tick tries again
	      # (or a fixed W=/var/tmp/<kind>-<buildKey> left by a build killed in a reboot, owned by another nixbld: swept at start)
	      { egrep -q "No space left on device|not valid, so checking is not possible|cannot remove '/var/tmp/[a-z]+-[0-9a-f]+'|killed a hung download again" "$m.log" || ! started "$m.log" "$d"; } &&
	          { rm -f "$m"; log "decline $1: the host, not the recipe, failed the rebuild ($m.log; or an input: the drv never started); will retry"; return 1; }
	      log "decline $1: $(<"$m")"; return 1; }
	print ok > "$m"; : > "$J/worked"; log "$1: rebuilt $2 here, identical to the served NAR $nar"
}
unpin() {	# unpin <pname> <why>: drop an eval pin (pub/eval.<pname>: attr, branch, commit, out) and its submission's pub/<out>.
	# A pin from before the out column names its out through the eval cache at its commit, when that is still kept.
	typeset unp=$BUILDER_STATE/pub/eval.${1//[!A-Za-z0-9._+-]/_} una unb unc uno unc2
	read -r una unb unc uno < "$unp" 2> /dev/null || return 0
	unc2=$BUILDER_STATE/eval/$unc.$BUILDER_SYSTEM.$una.outs; [[ -z $uno && -s $unc2 ]] && { uno=$(<"$unc2"); uno=${uno%% *}; }
	# (a served out keeps its record: settle() verifies it; the queue may close a job by attr as soon as its out is served)
	[[ $uno == /nix/store/* ]] && ! served "$uno" > /dev/null && rm -f "$BUILDER_STATE/pub/${uno##*/}"
	rm -f "$unp"; log "$1: dropped its eval pin ($una at $unb ${unc:0:12}): $2"
}
eready() {	# eready <pname> <attr> <version> <branch> <rev>: 0 when packages.<system>.<attr> at <rev> of <branch> was built here,
	# gated, promoted as an eval proposal and verified ($out, $nar, $crev = the commit); else log why not. A proposal pending
	# from an earlier tick is followed at the commit it was submitted with (pub/eval.<pname>), never the moving head.
	# rc 3: not eval-anchored here before anything was submitted (ejob runs the row path when the job has a served row)
	typeset ep=$BUILDER_STATE/pub/eval.${1//[!A-Za-z0-9._+-]/_} en=${1%-"$3"} r d m f x i nr ds fb=3 gm=--closure; nar= out= crev=
	EA=$2 EB=$4 EC=$5; [[ -s $ep ]] && { read -r EA EB EC x < "$ep"; fb=1; log "$1: eval proposal pending: $EA at $EB ${EC:0:12}"; }
	pubok || { log "decline $1: eval-anchored needs this host's publish key and gates (BUILDER_PUBLISH 1|dry)"; return $fb; }
	onbranch "$EC" "$EB" || { log "decline $1: $EC is not on $EB here (allowed: $BUILDER_EVAL_BRANCHES): never an eval anchor"; return $fb; }
	f="${BUILDER_FLAKE%%\?*}?ref=$EB&rev=$EC"
	# the job's identity at THIS commit: drv pname = the job's pname, version = its target (gate is not illumos-gate-proto)
	# (a job by attr names its output instead, checked below)
	[[ -n $AO ]] || { x=$(eids "$EB" "$EC") && i=$(nawk -F'\t' -v a="$EA" '$1 == a {print $2 " " $3; exit}' "$x") && [[ $i == "$en $3" ]] ||
	    { log "decline $1: packages.$BUILDER_SYSTEM.$EA at ${EC:0:12} is '${i:-nothing}', not $en $3"
	      # a pin of the package at another version (the queue's target moved on): the next tick plans from the heads
	      [[ $fb == 1 && ${i%% *} == "$en" ]] && { unpin "$1" "it is for ${i#* }, the job is now $3"; return 3; }
	      return $fb; }; }
	ds=$(evattr "$f" "$EA") || { log "decline $1: packages.$BUILDER_SYSTEM.$EA does not evaluate at $EB ${EC:0:12}"; return $fb; }
	# shortcut: only the default output is eval-anchored here; a -debug sibling stays unpublished until infra lists them per output
	r=${ds%%$'\n'*}	# the default output: what packages.<system>.<attr>.outPath is, and what infra's evaluator anchors
	out=${r%% *} d=${r#* } crev=$EC m=$BUILDER_STATE/tried/${d##*/}
	[[ -z $AO || $out == "$AO" ]] || { log "decline $1: packages.$BUILDER_SYSTEM.$EA at ${EC:0:12} is $out, the job wants $AO"
		[[ $fb == 1 ]] && unpin "$1" "main has moved on"; return 3; }
	nix-instantiate --add-root "$J/root-first" --expr "import \"${d%^*}\"" > /dev/null 2>&1 || { log "decline $1: cannot root $d"; return $fb; }
	if [[ ! -s $BUILDER_STATE/pub/${out##*/} ]]; then	# not submitted yet
		served "$out" > /dev/null && { log "decline $1: $out is served already (another publish): a row, then a rebuild vote, later"
			[[ $fb == 1 ]] && unpin "$1" "its out is served (another publish)"; return 3; }
		refused "$m" "$out" && { log "decline $1: its first publish was refused here: $(<"$m.pub")"; return 3; }
		# the drv gate first (no build needed). Not memo'd. --closure, the strict one, unless a reviewed row names the out (--leaf,
		# as the row path).
		rowed "$out" && gm=--leaf
		( export GATE_PYTHON=$BUILDER_PYTHON; bounded 600 bash "$BUILDER_GATES/scripts/drv-gate.sh" $gm "${d%^*}" ) > "$J/eval-closure" 2>&1 ||
		    { log "decline $1: drv-gate $gm FAILs ${d%^*} ($(grep -c '^FAIL A' "$J/eval-closure") findings, first: $(nawk '/^FAIL A/ {print; exit}' "$J/eval-closure" | cut -c1-200))"; return 3; }
		# deps first on the drv graph: every non-fixed-output input out is published (or waits for a later tick)
		i=$("$BUILDER_PYTHON" "$BUILDER_GATES/scripts/gate-checks.py" inputs "${d%^*}" 2> /dev/null) || { log "decline $1: cannot read the inputs of $d"; return 3; }
		x=; for r in $i; do served "$r" > /dev/null || x="$x ${r#/nix/store/}"; done
		# deps first (idle1): an unserved input that a served row names and whose drv is here is first-published now, the row way
		# (no queue job lists it: glib for cairo/pango, hdf5-cpp for matio). A subshell: fdep/first share this scope (d, f, m, x, EA).
		# shortcut: only an input whose drv is here (built as this job's input) gets this far, as for fdep on the row path.
		for r in $x; do ( EA= EB= EC= EN=; fdep "$1" "/nix/store/$r" && [[ -n $fdv ]] && first "$1" "${fdv%%@*}" "${fdv#*@}" ); done
		x=; nr=; for r in $i; do served "$r" > /dev/null || { x="$x ${r#/nix/store/}"; rowed "$r" || nr="$nr ${r#/nix/store/}"; }; done
		[[ -z $x ]] || { log "$1: eval $EA waits for non-FOD inputs to be published first:$x${nr:+ (no served row names:$nr)}"; return 3; }
		EN=$(bounded 300 nix flake metadata --json "${BUILDER_FLAKE%%\?*}?rev=$EC" 2> /dev/null | jq -r '.locked.narHash // empty')
		[[ -n $EN ]] || { log "decline $1: no flake narHash for $EC"; return 3; }
	fi
	log "$1: eval candidate packages.$BUILDER_SYSTEM.$EA at $EB ${EC:0:12} = $out ($d)"
	nar=first; first "$1" "$out" "$d"
}
ejob() {	# ejob <pname> <attr> <version> <branch> <rev> [<row outs> <row commit>]: one EVAL row, in its own state dir, in the
	# background (as job). With a served row (M3) the row path (ready) runs when eready says this job is not eval-anchored here.
	JOBMAX=0; typeset rowc=${7:--} er
	J=$BUILDER_STATE/job/${1//[!A-Za-z0-9._+-]/_}; mkdir -p "$J" || return 1
	[[ $BUILDER_EVAL == dry ]] && BUILDER_PUBLISH=dry	# this job only (a subshell): every step up to /begin
	eready "$1" "$2" "$3" "$4" "$5"; er=$?
	if (( er == 0 )); then claim "$1" "$out" "$3" "$nar"
	elif (( er == 3 )) && [[ -n ${6:-} ]]; then EA= EB= EC= EN=; log "$1: the served row's path instead"; ready "$1" "$6" && claim "$1" "$out" "$3" "$nar"; fi
	rm -f "$J"/root-*
}
ajob() {	# ajob <attr> <out> <commit> <version|-> <pname>: one job by attr, in its own state dir, in the background (as job). It is
	# attr.<attr> in the log and in its pin: a job by pname can have the same name and another version (nix 2.35.6 beside main's 2.24.15)
	JOBMAX=0; AO=$2; typeset av=${4#-} ak=attr.$1 al=$BUILDER_STATE/pub/lock.pname.$5
	J=$BUILDER_STATE/job/$ak; mkdir -p "$J" "${al%/*}" || return 1
	# two outputs of one pname can build in one fixed directory (kernelNd, kernelNdSof): never both at once
	mkdir "$al" 2> /dev/null || { log "$ak: another job for $5 is running: a later tick"; return 1; }
	[[ $BUILDER_EVAL == dry ]] && BUILDER_PUBLISH=dry
	eready "$ak" "$1" "$av" main "$3" && claim "$ak" "$out" "$av" "$nar" outs
	rmdir "$al"; rm -f "$J"/root-*
}
vote() {	# vote <attr> <commit> <branch> <NarHash> [pname]: the second vote on an eval proposal (condition 4): build packages.<system>.
	# <attr> at <commit> here (a fresh build, or --rebuild of a copy already here: a second build dir), and only if its NarHash
	# is the proposal's, claim the job and complete it done with that NarHash and commit. If this host built or proposed the out
	# itself, the vote says "independence":"same-host" (the aarch64 host, the only aarch64 host). Claims only with BUILDER_EVAL=1.
	typeset va=$1 vc=$2 vb=$3 vh=$4 vn=${5:-} vi vr vd vo vm vs=; J=$BUILDER_STATE/job/vote.${1//[!A-Za-z0-9._+-]/_}; mkdir -p "$J" "$BUILDER_STATE/tried"
	eclone; onbranch "$vc" "$vb" || { log "vote $va: $vc is not on $vb (allowed: $BUILDER_EVAL_BRANCHES): no vote"; return 1; }
	vi=$(eids "$vb" "$vc") && vi=$(nawk -F'\t' -v a="$va" '$1 == a {print $2 " " $3; exit}' "$vi") && [[ -n ${vi%% *} && -n ${vi#* } ]] ||
	    { log "vote $va: no packages.$BUILDER_SYSTEM.$va with a pname and version at ${vc:0:12}"; return 1; }
	[[ -z $vn || $vn == "${vi%% *}" ]] || { log "vote $va: at ${vc:0:12} it is ${vi%% *}, not $vn: no vote"; return 1; }
	vr=$(evattr "${BUILDER_FLAKE%%\?*}?ref=$vb&rev=$vc" "$va") || { log "vote $va: does not evaluate at ${vc:0:12}"; return 1; }
	vr=${vr%%$'\n'*}	# the default output (the proposal's out)
	vo=${vr%% *} vd=${vr#* } vm=$BUILDER_STATE/tried/${vd##*/}.vote
	[[ -s $BUILDER_STATE/pub/${vo##*/} ]] && vs=1; grep -qs "^$vo"$'\t' "$BUILDER_STATE"/stamps/*.ok && vs=1
	if nix-store --check-validity "$vo" 2> /dev/null; then
		[[ $(nix path-info --json "$vo" 2> /dev/null | jq -r '.[].ultimate') == true ]] && vs=1	# built here before: same-host
		log "vote $va: rebuilding $vd (a second build dir: --rebuild of the copy here)"
		bounded -f "$BUILDER_BUILD_SECS" nice -n "$BUILDER_NICE" nix build --no-link --rebuild "$vd" > "$vm.log" 2>&1 || { log "vote $va: --rebuild failed or differs ($vm.log): no vote"; return 1; }
	else log "vote $va: building $vd"
		bounded -f "$BUILDER_BUILD_SECS" nice -n "$BUILDER_NICE" nix build --out-link "$J/root-vote" "$vd" > "$vm.log" 2>&1 || { log "vote $va: the build failed ($vm.log): no vote"; return 1; }
	fi
	nar=$(nix-store -q --hash "$vo"); out=$vo crev=$vc
	[[ $nar == "$vh" ]] || { log "vote $va: $vo has $nar here, the proposal says $vh: no vote (tell infra: not reproducible)"; return 1; }
	[[ -n $vs ]] && cx='"independence":"same-host"'
	log "vote $va: $vo reproduced here, NarHash $nar ($([[ -n $vs ]] && print 'same-host: this host built or proposed it' || print 'a different builder'))"
	[[ $BUILDER_EVAL == 1 ]] || { log "dry run: BUILDER_EVAL=$BUILDER_EVAL: would claim ${vi%% *} ${vi#* } and complete it with commit $vc${cx:+ and $cx}"; return 0; }
	# by its output when the queue has a job by attr for it, else by pname
	curl -sSf -m 30 "$BUILDER_API/rows?system=$BUILDER_SYSTEM&buildable=1&attrs=1" | jq -e --arg o "$vo" 'any(.rows[]; .out == $o)' > /dev/null 2>&1 && vs=outs || vs=
	claim "${vi%% *}" "$vo" "${vi#* }" "$nar" $vs
}
claim() {	# claim <pname> <out> <version> <nar_hash> [outs]: claim exactly that job, then complete it done. outs: the job by attr
	# for <out> (<pname> is then only its name in the log)
	typeset cm=${5:-pnames} cq=$1; [[ $cm == outs ]] && cq=$2
	[[ -s $BUILDER_BEARER_FILE ]] || { log "dry run: no $BUILDER_BEARER_FILE, not claiming $1"; return 0; }
	api POST /claim "{\"agent_id\":\"$BUILDER_AGENT\",\"systems\":[\"$BUILDER_SYSTEM\"],\"max\":1,\"lease_secs\":$BUILDER_LEASE,\"$cm\":[\"$cq\"]}"
	[[ $code == 200 ]] || { log "claim $1 -> $code $(<"$J/curl.err")"; return 0; }
	cp "$J/resp" "$J/claim.json"	# the token, should anything below die (0700 dir)
	jq -e '.jobs | length > 0' "$J/claim.json" > /dev/null || { log "claim $1 -> no job (another builder has it)"; return 0; }
	jq -r '.jobs[] | [.id, .claim_token, .pname, .out // "-", .target_version // .current_version] | @tsv' "$J/claim.json" |
	while IFS=$'\t' read -r id tok p co v; do
		log "claimed $id $p $v"
		# never expected (the server filters on pnames or outs): report what happened instead of completing a job we did not build
		[[ $v == "$3" && ( ( $cm == pnames && $p == "$1" && $co == - ) || ( $cm == outs && $co == "$2" ) ) ]] ||
		    { complete "$id" "$tok" "\"status\":\"failed\",\"error\":\"$BUILDER_AGENT claimed $cm=[$cq] $3 and was given $p $v\""; continue; }
		api POST "/$id/heartbeat" "{\"agent_id\":\"$BUILDER_AGENT\",\"claim_token\":\"$tok\"}"; log "heartbeat $id -> $code"
		complete "$id" "$tok" "\"status\":\"done\",\"version\":\"$v\",\"nar_hash\":\"$4\",\"store_path\":\"$2\""; [[ $code == 200 ]] && : > "$J/worked"
	done
}
rows() {	# rows <out.json> <recipes.tsv>: this system's listing window (500 rows, mostly nixpkgs attrs with no recipe), plus
	# every row of each pname the served recipes have for this system (?pname=, 100 a call), so no job it could do is
	# past the window. A queried pname's rows come only from its own query: each row once, a real duplicate kept.
	typeset o=$1 f q i=0
	curl -sSf -m 30 -o "$o.w" "$BUILDER_API/rows?system=$BUILDER_SYSTEM" || return 1; f="$o.w"
	{ nawk -F'\t' -v s="$BUILDER_SYSTEM" 'NR > 1 && $8 == s && $1 ~ /^[A-Za-z0-9._+-]+$/ {print $1; if ($1 == "openssl") print "openssl3"}' "$2"
	  [[ $BUILDER_EVAL != 0 ]] && nawk -F'\t' '$4 ~ /^[A-Za-z0-9._+-]+$/ {print $4}' "$BUILDER_STATE/eindex" 2> /dev/null
	  ls "$BUILDER_STATE/pub" 2> /dev/null | sed -n 's/^eval\.//p'; } | sort -u > "$o.q"
	while q=$(nawk -v i="$i" 'NR > i && NR <= i + 100' "$o.q" | sed 's/+/%2B/g' | paste -sd, -); [[ -n $q ]]; do
		curl -sSf -m 30 -o "$o.p$i" "$BUILDER_API/rows?system=$BUILDER_SYSTEM&pname=$q" || return 1; f="$f $o.p$i"; i=$((i + 100))
	done
	# the jobs by attr, on their own: a server that doesn't know them lists none
	print '{"rows":[]}' > "$o.a"; [[ $BUILDER_EVAL == 0 ]] ||
	    curl -sSf -m 30 -o "$o.a" "$BUILDER_API/rows?system=$BUILDER_SYSTEM&buildable=1&attrs=1" || return 1
	jq -s --slurpfile a "$o.a" --rawfile q "$o.q" '($q | split("\n") | map(select(. != "") | {(.): true}) | add // {}) as $Q |
	    {rows: ((.[0].rows | map(select($Q[.pname] | not))) + ([.[1:][].rows] | add // []) + ($a[0].rows | map(select(.attr != null))))}' $f > "$o"
}
job() {	# job <pname> <outs> <version> <commit|->: one BUILD row, start to finish, in its own state dir. Runs in the background.
	JOBMAX=0	# inherited from the tick: at 1, bounded()'s own watchdog `&` would wait behind the command it guards
	typeset rowc=$4	# rows[].commit (drv_for evaluates it first)
	J=$BUILDER_STATE/job/${1//[!A-Za-z0-9._+-]/_}; mkdir -p "$J" || return 1
	ready "$1" "$2" && claim "$1" "$out" "$3" "$nar"
	rm -f "$J"/root-*	# the next GC may take them; a later tick re-fetches, re-evaluates or rebuilds
}
tick() {	# rc 0 when a job rebuilt or completed something: the loop then re-ticks soon
	typeset rows=$BUILDER_STATE/rows.json rec=$BUILDER_STATE/recipes.tsv z k c b p
	credmark || return 1
	# a killed build leaves its fixed W (/var/tmp/<kind>-<buildKey>, the same path on every host) owned by its nixbld uid, and the next build
	# of that drv, as another uid, cannot replace it. Older than the longest build and no process of its owner in it: remove (wave4, uv on the OI build host).
	[[ -n ${BUILDER_WSWEEP:-} && $(/usr/bin/id -u) == 0 ]] && /usr/bin/ksh93 "$BUILDER_WSWEEP" $(( BUILDER_BUILD_SECS + 3600 )) | while read -r l; do log "$l"; done
	z=$(size); k=${z%% *} z=${z#* } c=${z%% *} b=${z#* }
	(( k > 0 )) || { log "not idle ($b of $BUILDER_NCPU CPUs busy; loadMax $BUILDER_LOAD_MAX, $c cores a job)"; return 1; }
	eindex	# BUILDER_EVAL off: empty (plan then says NO-RECIPE, as before)
	curl -sS -m 60 -o "$rec" "$BUILDER_RECIPES" && rows "$rows" "$rec" || { log "listing unavailable"; return 1; }
	for p in $(ls "$BUILDER_STATE/pub" 2> /dev/null | sed -n 's/^eval\.//p'); do
		jq -e --arg p "$p" --arg s "$BUILDER_SYSTEM" 'any(.rows[]; (if .attr then "attr." + .attr else .pname end) == $p and .system == $s)' "$rows" > /dev/null ||
		    unpin "$p" "the queue lists no $BUILDER_SYSTEM job for it now"
	done
	plan "$rows" "$rec" > "$BUILDER_STATE/plan"; log "plan: $(cut -d' ' -f2 "$BUILDER_STATE/plan" | sort | uniq -c | tr -s ' \n' ' ')"
	[[ -s $BUILDER_BEARER_FILE ]] || log "dry run: no $BUILDER_BEARER_FILE, never claiming"
	[[ -e $BUILDER_STATE/tick ]] && mv "$BUILDER_STATE/tick" "$BUILDER_STATE/tick.last"; : > "$BUILDER_STATE/tick"
	egrep ' (BUILD|EVAL|ATTR) ' "$BUILDER_STATE/plan" > "$BUILDER_STATE/builds" || { ( settle ); return 1; }
	# every job evaluates the same commit, fetched once
	flake=$(bounded 300 nix flake metadata --json "$BUILDER_FLAKE" 2> /dev/null | jq -r '.url // empty'); : ${flake:=$BUILDER_FLAKE}
	# each served out's origin commit (the commit that added its row); a row's job evaluates there first
	origins "$rec" > "$BUILDER_STATE/origins" || : > "$BUILDER_STATE/origins"
	[[ -d $BUILDER_STATE/eval ]] && find "$BUILDER_STATE/eval" -type f \( -name '*.miss' -o -mtime +7 \) -exec rm -f {} +	# a miss may have been a timeout
	log "row origins: $(cut -f2 "$BUILDER_STATE/origins" | sort -u | wc -l | tr -d ' ') commits for $(wc -l < "$BUILDER_STATE/origins" | tr -d ' ') served outs"
	log "up to $k jobs of $c cores ($b of $BUILDER_NCPU CPUs busy), $flake"
	C=$c; rm -f "$BUILDER_STATE"/job/*/worked "$BUILDER_STATE"/job/*/root-*; JOBMAX=$k	# roots of a killed tick's jobs
	[[ -d $BUILDER_STATE/pub ]] && find "$BUILDER_STATE/pub" \( -name 'slot.*' -o -name 'stage.*' -o -name 'xdg.*' -o -name 'lock.*' \) -prune -exec rm -r {} +	# a killed tick's
	settle < /dev/null &
	typeset ts=$(printf '%(%s)T' now)
	while read -r bp bd bo bv br bx bro brc; do
		# what this tick submitted is claimed, and what waits for it is built, only by the next one: a long plan is cut here
		(( $(printf '%(%s)T' now) - ts < BUILDER_TICK_SECS )) || { log "this tick has started jobs for $BUILDER_TICK_SECS s: the rest wait for the next one"; break; }
		[[ $bd == ATTR ]] && { ajob "$bo" "$bv" "$br" "$bx" "$bp" < /dev/null & continue; }
		# pnames filters by pname only: with two rows of one pname the server may hand out the other one
		[[ $(jq --arg p "$bp" --arg s "$BUILDER_SYSTEM" '[.rows[] | select(.pname == $p and .system == $s and .attr == null)] | length' "$rows") == 1 ]] ||
		    { log "decline $bp: more than one $BUILDER_SYSTEM row for it"; continue; }
		if [[ $bd == EVAL ]]; then ejob "$bp" "$bo" "$bv" "$br" "$bx" "${bro:-}" "${brc:--}" < /dev/null &
		else job "$bp" "$bo" "$bv" "${br:--}" < /dev/null & fi
	done < "$BUILDER_STATE/builds"
	wait; JOBMAX=0
	ls "$BUILDER_STATE"/job/*/worked > /dev/null 2>&1
}
pause() {	# pause [busy]: seconds to the next tick
	typeset lo=$BUILDER_TICK_MIN hi=$BUILDER_TICK_MAX
	[[ $1 == busy ]] && lo=$BUILDER_BUSY_TICK_MIN hi=$BUILDER_BUSY_TICK_MAX
	print -r -- $(( lo + (RANDOM * 32768 + RANDOM) % (hi - lo + 1) ))
}
nap() {	# nap <secs>: sleep until a deadline, in steps of at most BUILDER_NAP_STEP (60) s. ksh93's SECONDS is wall-clock (gettimeofday,
	# measured with dtrace on a solnix build host): after a suspend the next step sees the deadline passed (`sleep <secs>` lost 5 h on the X1 Extreme Gen 5 11-05).
	# A clock stepped back (more left than asked for, past a second of float slack) ends it too, rather than waiting it out.
	typeset -F nd=$(( SECONDS + $1 )) ns
	while (( (ns = nd - SECONDS) > 0 && ns <= $1 + 1 )); do sleep $(( ns < ${BUILDER_NAP_STEP:-60} ? ns : ${BUILDER_NAP_STEP:-60} )); done
}
case $1 in
plan) plan "$2" "$3"; exit ;;
rows) rows "$2" "$3"; exit ;;
size) size; exit ;;
pause) pause "$2"; exit ;;
once) mkdir -p "$BUILDER_STATE" && tick; exit ;;
eindex) mkdir -p "$BUILDER_STATE" && eindex; exit ;;
egress) mkdir -p "$BUILDER_STATE" && egress; exit ;;	# by hand: register now
vote) mkdir -p "$BUILDER_STATE" && vote "$2" "$3" "$4" "$5" "${6:-}"; exit ;;	# by hand (until infra lists eval proposals)
ready) mkdir -p "$BUILDER_STATE" && curl -sS -m 60 -o "$BUILDER_STATE/recipes.tsv" "$BUILDER_RECIPES" && ready "$2" "$3"; exit ;;	# by hand: never claims
esac
mkdir -p "$BUILDER_STATE" || exit 1
# at start (boot, restart), none of our builds runs yet: every fixed build dir whose owner has no process is from a killed build,
# whatever its age (a solnix host 2026-11-02 17:04Z: a reboot mid-tick left 7 cargo dirs, and their next builds as other uids failed)
[[ -n ${BUILDER_WSWEEP:-} && $(/usr/bin/id -u) == 0 ]] && /usr/bin/ksh93 "$BUILDER_WSWEEP" 0 | while read -r l; do log "$l"; done
# opportunistic: cap the project at BUILDER_CAP_SHARE% of the machine (it runs in it now, so the project is active), so builds
# that started while it was quiet stay within 2/3 of it when the user gets busy (prctl: replace, or add if none is set).
if [[ -n ${BUILDER_CAP_SHARE:-} ]]; then
	v=$(( BUILDER_NCPU * BUILDER_CAP_SHARE ))
	prctl -n project.cpu-cap -r -v "$v" -i project solnix-builder 2> /dev/null ||
	    prctl -n project.cpu-cap -t privileged -v "$v" -e deny -i project solnix-builder || log "cannot set project.cpu-cap $v"
	log "opportunistic: project.cpu-cap $v (${BUILDER_CAP_SHARE}% of $BUILDER_NCPU CPUs)"
fi
egl=0	# the last egress try: at start, then at the first tick boundary BUILDER_EGRESS_SECS later (a registration lasts 24 h)
while :; do (( $(printf '%(%s)T' now) - egl >= BUILDER_EGRESS_SECS )) && { egress; egl=$(printf '%(%s)T' now); }
	if tick; then nap "$(pause busy)"; else nap "$(pause)"; fi; done
