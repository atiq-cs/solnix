#!/usr/bin/ksh93
# test-builder.sh -- solnix-builder on illumos (ksh93, nix, curl; jq from the store as the module has it). Run as a user
# nix-daemon accepts, e.g. on dixi: PATH=/usr/bin ksh93 scripts/test-builder.sh [builder.sh]   (last line: RESULT:)
# 1. the planner against fixed rows + a fixed recipes file (the real cache answers has_man/served), and the live listing;
# 2. the build-first gate with REAL nix: a fixture flake (deterministic, nondeterministic, mismatched, needs-a-local-dep,
#    unserved, duplicated, no attr) served from a file:// cache, against a fake queue (curl on PATH answers only
#    http://queue.invalid and logs every request). Only a job rebuilt here identical to the served NAR is claimed, by pname;
# 3. live: jq at the real solnix main through the real gate (no bearer).
# 4. parallel (qbuild4): the listing as ?system= + ?pname= queries, per-tick sizing, N jobs at once with their own state,
#    --option cores, the N=1 rebuild bound, the busy re-tick.
# 5. fleet1: a git fixture whose head moved past the served outs, with two batches from two commits on two branches: each row
#    is built at the commit that added it (one pin for the file fails one batch: negative control); rows[].commit first;
#    pname-with-dashes -> camelCase attr; a GC between fetch and --rebuild; a full disk is not memo'd.
# 6. fleet2: a job's candidates (head, then each out's origin commit, newest first): the first that builds from served inputs wins.
# 7. fleet3: first publish (BUILDER_PUBLISH) of a served row's unserved out with the host's key, against a fixture cache and a
#    submitter hook running the real cache-submit.py planner; the tier-1 states (proposed, 429), and the negative controls.
#    OLD_BUILDER=<a builder before fleet3 (26105b0^)>: it must never submit (else that control is SKIPped, not passed).
# 8. fleet4: eval-anchored jobs (BUILDER_EVAL, protocol v2 (B)) against a git fixture with main, 26.11, wave6 (fleet7: only
#    when BUILDER_EVAL_BRANCHES lists it) and an unpublished branch (wave5): an attr-only job takes the eval path (dry, then
#    a proposal followed at its commit after main moves, claimed with it); the identity rule (gate is not illumos-gate-proto,
#    pkg-config is not pkgconf); the negative controls (off-branch, --closure, an unpublished input, eval off, a mutant
#    without the identity rule, a mutant without wave6); the second vote.
#    MAIN_BUILDER=<origin/main's solnix-builder.sh, before fleet4>: it must never take an eval job (else SKIPped, not passed).
#    A version bump (fleet7): an older served version of the pname does not stop the eval path, a served row at the target does.
#    EV7_BUILDER=<c49a27f's solnix-builder.sh (any served row of the pname refused the eval)>: NO-RECIPE there (else SKIPped).
#    M3 (eval by default): a job with a served row whose (pname, version) is an attr at an allowed head plans EVAL (the row's
#    outs after it: the fallback), when the row's out is unserved; no eval match, a served row's out, or BUILDER_EVAL=0: BUILD;
#    BUILDER_SKIP (the seed rows): SKIP; rows with a sibling output (-debug): BUILD (the row path publishes each); one tick submits the rowed out with the eval object (drv-leaf stamp); an eval job that
#    cannot go (its head out served elsewhere) runs the row path. A stale pin (the queue dropped the job, or the target moved
#    to another version) is dropped. M3_BUILDER=<origin/main's solnix-builder.sh, before M3>: BUILD for the first case, and the
#    stale pin holds the newer version (else SKIPped, not passed).
# 9. fleet5: a job listing several outputs of one drv (gcc's out and -lib, wave6's out and -debug): each unserved one first-
#    published as its own submission, deps first; one claim once every listed out is served, completed with the primary.
#    F5_BUILDER=<origin/main's solnix-builder.sh, before fleet5 (2c13182)>: it must loop on the gcc shape (else SKIPped).
# 10. fleet6: queue requests signed with sshsig (infra R7), a retry signed anew (R8), the egress registration (s3), tried
#    again when not registered (egress1: at boot the first try has no DNS yet).
#    PRESIG_BUILDER=<a builder before fleet6>: in sshsig mode it must fail the signature check (else SKIPped, not passed).
# 11. fleet8 (root): a fixed build dir (W=/var/tmp/srcpkg-<buildKey>) left 0700 by another build uid fails pre-submit's --check:
#    the host's failure, never memo'd as the out's refusal (read from the check's nix log); the per-drv sweep right before the
#    --check removes it (also one left inside the same tick), never one whose owner runs a process; a genuine DIFFERS still memos.
#    F8_BUILDER=<origin/main's solnix-builder.sh, before fleet8 (e4aea94)>: it must memo the stale-W failure (else SKIPped).
#    WSWEEP=<solnix-wsweep.ksh> (default: this tree's).
# 12. fleet9: newest row first. A job's outs from two batches (b1 on main, b2 on a later commit): the newest row's out is first-
#    published when unserved (and this host may), voted on when served; an older row is voted on only when no newer out is
#    unserved (a non-publishing host declines: it waits), and a newer out refused here holds the job (`held: newest ...`); the
#    completion's commit is the candidate's own; deps first (A2: pcre2 -> zlib's newest row, whose job voted the older one);
#    the per-out lock; BUILDER_SKIP (seed rows); UTC log stamps; nap's deadline across a suspend.
#    F9_BUILDER=<origin/main's solnix-builder.sh, before fleet9 (773733a)>: it votes the older rows (else SKIPped, not passed).
# 13. fleet9b (nix.conf cores = 0, NixOS's default and dixi's): pre-submit's --check builds with the job's cores, as the first
#    build did, so a recipe's `-j${NIX_BUILD_CORES:-8}` is never -j0: a fixture that fails at cores 0 passes, SAME, with no .pub memo.
#    F9B_BUILDER=<origin/main's solnix-builder.sh, before fleet9b (cae0e55)>: it memos the --check refusal (else SKIPped, not passed).
# 14. subpoll: a submission polls BUILDER_PUBLISH_POLL_FIRST s, then the tick goes on to its next job; a later tick asks the
#    status once (--poll 0) and claims on promoted. The fake site answers `finalizing` until FKVAL s after /begin (melody: 17 min
#    on average, up to 30 in finalizing). The negative control: POLL_FIRST=1800 blocks the job until validation answers, as before.
#    BUILDER_PUBLISH_SLOTS caps the submissions in flight (unanswered pub/<out> younger than BUILDER_PUBLISH_POLL), logged.
#    SP_MAIN_BUILDER=<origin/main's solnix-builder.sh, before subpoll>: it blocks the same way (else SKIPped, not passed).
# 7c. seed1: a drv the drv gate calls exempt itself (the seed path: name gzip-<v>, btPath "", a host PATH) is never submitted from
#    a builder, though a served row names its unserved out: declined before the build, memo'd. SEED_BUILDER=<origin/main's
#    solnix-builder.sh, before seed1>: it submits it (else SKIPped, not passed).
# 15. llvmset: an attr is one key, quoted as infra's evaluator quotes it: a dotted name is a literal key of packages.<system>,
#    never a walk into a nested set (evattr, eids, pre-submit-check --eval).
#    Q14_BUILDER=<origin/main's solnix-builder.sh, before this change>: it walks into the nested set (else SKIPped, not passed).
# 16. idle1: a refusal memo only for the out's own failure: a drv whose out is here and a sibling is not is built (never --rebuild,
#    which nix refuses: "some outputs ... are not valid"), an input that fails before the drv starts (a FOD download, a stalled
#    substitution) is not memo'd, the leaf's own failure still is; an eval job first-publishes an unserved input a served row names.
#    ID1_BUILDER=<origin/main's solnix-builder.sh, before this change>: it memos both (else SKIPped, not passed).
# 17. gatefix1 (pub8): deps first on the drv graph. A first publish whose dry run would build inputs here that served rows name
#    publishes them first, bottom-up, in the same tick (gfa <- gfb <- gfc), at most BUILDER_DEPS_MAX new builds a tick; an input
#    no served row names (directly, or under a rowed one) is never built: the job waits; one refused here holds it.
#    GF1_BUILDER=<origin/main's solnix-builder.sh, before this change>: it declines gfc "would build 2" (else SKIPped, not passed).
# 18. bld2 (in 7b and 11G): an "eval input not published" refusal memo ends once a served row names the out or the input it
#    names is served (any other reason stands); /begin's 403 "address not registered" registers egress and submits once more;
#    a failed first build's fixed W is swept by its key at once (root). BLD2_BUILDER=<origin/main's solnix-builder.sh, before
#    bld2>: it holds the memo, fails the 403 and keeps the W (else SKIPped, not passed).
# 19. bld3: a drv path holding '=' is rooted (tomlc99-0.pre+date=...).
#    A row's out from an attr not named for its pname (go_1_27 for go), found through the rev's eval index.
#    A hung FOD fetch (no progress for BUILDER_FETCH_STALL s, the hang on its stack) is killed and the step run once more.
#    BUILDER_MEMORY_HEAVY skips a job that needs more memory than BUILDER_MEM_MB.
#    An out served elsewhere meanwhile skips pre-submit and the stage.
#    The drv gate's probe-blind A0 FAIL is the host's, never memo'd.
#    BLD3_BUILDER=<origin/main's solnix-builder.sh, before bld3>: it fails each of these (else SKIPped, not passed).
#    fwatch's process walk ends in a non-global zone (zsched is its own parent). ZS_BUILDER=<origin/main's solnix-builder.sh, before
#    zw1>: its walk spins (else SKIPped, not passed).
# 20. guard1: a first publish whose drv has an input that fails nix-store --verify-path (root wrote into it, as the 11-29 __pycache__
#    did) is declined before the stage, never submitted, never memo'd; once the input verifies, the next tick publishes it.
#    G1_BUILDER=<origin/main's solnix-builder.sh, before guard1>: it submits it (else SKIPped, not passed).
# 21. attrjobs1 (8b): a job by attr (listed by rows?attrs=1, claimed by its output). Built at its commit and submitted under its attr;
#    claimed and completed by the output; never when the commit gives another output, a field is malformed, or the claim is lost.
#    ATTR_BUILDER=<the solnix-builder.sh of infra's diff, unfixed>: it drops the pin and shifts a field (else SKIPped, not passed).
S=${1:-$(dirname "$0")/../modules/config/community/solnix-builder.sh}
W=$(mktemp -d /tmp/bld.XXXXXX); trap 'find "$W" -depth -delete' EXIT
bad=0; ok() { print "ok: $1"; }; no() { print "FAIL: $1"; bad=1; }
# jq, as the module gives it (builder.nix BUILDER_PATH = pkgs.solnix.jq): a host's PATH has none. Override with JQ_BIN.
J=${JQ_BIN:-/nix/store/1fjqlkii7xmvhqrbryx59n7gbv46c3j5-jq-1.7.1/bin}
[[ -x $J/jq ]] || nix-store -r "${J%/bin}" >/dev/null 2>&1 || { print "FAIL: no jq at $J (nix-store -r ${J%/bin})"; exit 1; }
RC=$(whence -p curl) || { print "FAIL: no curl"; exit 1; }
PATH=$J:$PATH; export PATH
export BUILDER_STATE=$W/st BUILDER_BEARER_FILE=$W/bearer BUILDER_PATH=$PATH; mkdir -p "$W/st"
# a builder without the `rows`/`size` subcommands would fall into its SMF loop when asked for them: refuse it up front
for c in rows size; do grep -q "^$c) $c" "$S" || { print "FAIL: $S has no '$c' subcommand (an old builder)"; print "RESULT: FAIL"; exit 1; }; done
T=$'\t'; H="pname${T}version${T}url${T}sha256${T}buildsys${T}deps${T}flags${T}system${T}out${T}debug"
rec() { print -r -- "$1${T}$2${T}u${T}s${T}a${T}d${T}has_manpages=$3${T}x86_64-solaris${T}$4${T}"; }
{ print -r -- "$H"
  rec wget 1.24.5 y /nix/store/wd17vpnhxxj4p6jp2nq6qylrp6gm63dh-wget-1.24.5
  rec openssl 3.4.0 n /nix/store/arszvzha3cavkifl7qhhnqq67rqy8nhf-openssl-3.4.0
  rec jq 1.7.1 y /nix/store/n9aq9aa2bmg6jf7544r69p2zmipfqkaw-jq-1.7.1
  rec jq 1.7.1 y /nix/store/1fjqlkii7xmvhqrbryx59n7gbv46c3j5-jq-1.7.1
  rec zlib 1.3.2 y /nix/store/lkhrzj1xyvkg92z0d8j0din7lfqngk4s-zlib-1.3.2
  rec libc ac45d71fc2 y /nix/store/86qg1hqv9nk9s5s2g1bwdkp9fg7nhfyj-libc
  rec ghost 1 y /nix/store/00000000000000000000000000000000-ghost-1
} > "$W/r.tsv"
row() { print -n "{\"pname\":\"$1\",\"target\":\"$2\",\"current\":\"$2\",\"system\":\"${4:-x86_64-solaris}\",\"reasons\":\"$3\",\"attempts\":0}"; }
print "{\"count\":8,\"rows\":[$(row wget-1.24.5 1.24.5 manpage-missing),$(row openssl3 3.4.0 manpage-missing),$(row jq 1.7.1 outdated),$(row zlib 1.3.1 manpage-missing),$(row ninja 1.12.1 manpage-missing),$(row jq 1.7.1 outdated aarch64-solaris),$(row libc ac45d71fc2 manpage-missing),$(row ghost 1 manpage-missing)]}" > "$W/rows.json"
P=$(ksh93 "$S" plan "$W/rows.json" "$W/r.tsv"); print -r -- "$P" | sed 's/^/   /'
want() { print -r -- "$P" | egrep -q "$2" && ok "$1" || no "$1"; }
want "wget-1.24.5 (pname carries the version): served out already ships man1 -> MET" '^wget-1\.24\.5 MET /nix/store/wd17vpnh'
want "openssl3 -> openssl row, has_manpages=n -> NO-MAN" '^openssl3 NO-MAN /nix/store/arszvzha'
want "jq outdated, two served rows (one per solnix commit) -> BUILD <both outs> <version> - (no row commit)" '^jq BUILD /nix/store/n9aq9aa2[^ ]*,/nix/store/1fjqlkii[^ ]* 1\.7\.1 -$'
want "zlib 1.3.1 (only 1.3.2 served) -> NO-RECIPE" '^zlib NO-RECIPE zlib 1\.3\.1'
want "ninja (no row) -> NO-RECIPE" '^ninja NO-RECIPE'
want "aarch64 row on x86_64 -> OTHER-SYSTEM" '^jq OTHER-SYSTEM aarch64-solaris'
want "libc manpage-missing, served without share/man -> MAN-GAP (a rebuild of that out cannot add pages)" '^libc MAN-GAP /nix/store/86qg1hqv'
want "ghost manpage-missing, out not served -> BUILD (the gate decides)" '^ghost BUILD /nix/store/0{32}-ghost-1 1 -$'
[[ $(print -r -- "$P" | wc -l | tr -d ' ') == 8 ]] && ok "one decision per row" || no "rows: $(print -r -- "$P" | wc -l)"
# live: the real listing (this system's window + every served recipe pname, cache-api v44) + the served recipes.tsv must
# plan without error, every row decided
curl -sS -m 60 -o "$W/live.tsv" https://cache.solnix.io/registry/recipes.tsv && ksh93 "$S" rows "$W/live.json" "$W/live.tsv" || no "live rows"
L=$(ksh93 "$S" plan "$W/live.json" "$W/live.tsv"); n=$(jq '.rows|length' "$W/live.json")
(( n > 0 )) && [[ $(print -r -- "$L" | egrep -c ' (BUILD|MET|MAN-GAP|NO-MAN|NO-RECIPE|OTHER-SYSTEM|SKIP) ') == "$n" ]] && ok "live listing: $n rows, all decided: $(print -r -- "$L" | cut -d' ' -f2 | sort | uniq -c | tr -s ' \n' ' ')" || no "live: $n: $L"
print -r -- "$L" > "${LIVE_PLAN_OUT:-/dev/null}"

# --- the gate, with real nix. The fixture flake: one derivation per case; `needs` depends on a derivation nobody has.
mkdir -p "$W/flake" "$W/fk"; cat > "$W/flake/flake.nix" <<EOF
{ outputs = { self }: let
    mk = name: script: derivation { inherit name; system = "x86_64-solaris"; builder = "/bin/sh"; args = [ "-c" script ]; };
  in { packages.x86_64-solaris = {
    good = mk "qb-good-1" "echo good > \$out";
    flaky = mk "qb-flaky-1" "echo \$\$ > \$out";
    mism = mk "qb-mism-1" "echo mism > \$out";
    needs = mk "qb-needs-1" "cat \${mk "qb-dep-${W##*/}" "echo dep > \$out"} > \$out";
    unserved = mk "qb-unserved-${W##*/}" "echo unserved > \$out";
    dup = mk "qb-dup-1" "echo dup > \$out";
    # an input that is a FIXED-OUTPUT derivation nobody has (a source tarball): it may build here, the leaf is reproducible
    fodin = mk "qb-fodin-1" "read x < \${derivation { name = "qb-fod-${W##*/}"; system = "x86_64-solaris"; builder = "/bin/sh";
      args = [ "-c" "printf fod > \$out" ]; outputHashMode = "flat"; outputHashAlgo = "sha256";
      outputHash = "40c8c5469f953906025db90f6621bd41d33944e585aa4f39a487ebe7a5c69f5f"; }}; echo \$x > \$out";
    # parallel: four 4-second builds, and one whose out is the build's NIX_BUILD_CORES (served as built with cores = 3)
    p1 = mk "qb-par1-1" "sleep 4; echo p1 > \$out"; p2 = mk "qb-par2-1" "sleep 4; echo p2 > \$out";
    p3 = mk "qb-par3-1" "sleep 4; echo p3 > \$out"; p4 = mk "qb-par4-1" "sleep 4; echo p4 > \$out";
    cores3 = mk "qb-cores-1" "echo \$NIX_BUILD_CORES > \$out";
  }; }; }
EOF
F=path:$W/flake; o() { jq -r --arg a "$1" '.[$a]' "$W/outs.json"; }
nix eval --json "$F#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath)' > "$W/outs.json" 2>"$W/eval.err" &&
  nix build --no-link "$F#packages.x86_64-solaris."{good,flaky,mism,dup,p1,p2,p3,p4} > "$W/fixture.log" 2>&1 &&
  nix build --no-link --option cores 3 "$F#packages.x86_64-solaris.cores3" >> "$W/fixture.log" 2>&1 && [[ $(<$(o cores3)) == 3 ]] &&
  nix copy --to "file://$W/cache" $(o good) $(o flaky) $(o mism) $(o dup) $(o p1) $(o p2) $(o p3) $(o p4) $(o cores3) >> "$W/fixture.log" 2>&1 ||
  { no "fixture: $(tail -3 "$W/eval.err" "$W/fixture.log")"; print "RESULT: FAIL"; exit 1; }
hp() { h=${1#/nix/store/}; print -r -- "$W/cache/${h%%-*}.narinfo"; }
GH=$(nawk '/^NarHash:/ {print $2}' "$(hp $(o good))")
# mism: the cache serves another NarHash than the local copy has (the qbuild2 hazard: a copied-in local out is not the served one)
sed "s|^NarHash: .*|NarHash: sha256:0000000000000000000000000000000000000000000000000000|" "$(hp $(o mism))" > "$W/x" && mv "$W/x" "$(hp $(o mism))"
# needs: served (a narinfo), but building it here first needs qb-dep, which is neither valid nor served
printf 'StorePath: %s\nNarHash: %s\n' "$(o needs)" "$GH" > "$(hp $(o needs))"
# fodin: served and valid here, but its only input, a fixed-output drv with a per-run name, is not. The out is what a build
# gives (the file "fod\n"), imported from a hand-made NAR, so the gate's dry run lists exactly that FOD to build.
print fod > "$W/fod.txt"; chmod 444 "$W/fod.txt"; nix-store --dump "$W/fod.txt" > "$W/cache/fodin.nar"
fh=$(nix-hash --type sha256 --flat --base32 "$W/cache/fodin.nar"); fs=$(wc -c < "$W/cache/fodin.nar" | tr -d ' ')
printf 'StorePath: %s\nURL: fodin.nar\nCompression: none\nFileHash: sha256:%s\nFileSize: %s\nNarHash: sha256:%s\nNarSize: %s\nReferences: \n' \
  "$(o fodin)" "$fh" "$fs" "$fh" "$fs" > "$(hp $(o fodin))"
nix copy --no-check-sigs --from "file://$W/cache" $(o fodin) >> "$W/fixture.log" 2>&1 && [[ -e $(o fodin) ]] ||
  { no "fodin fixture: $(tail -3 "$W/fixture.log")"; print "RESULT: FAIL"; exit 1; }
{ print -r -- "$H"; rec good 1 y /nix/store/11111111111111111111111111111111-qb-good-1	# a stale row: the gate builds the evaluated out
  for a in good flaky mism needs unserved dup fodin p1 p2 p3 p4 cores3; do rec $a 1 y "$(o $a)"; done; rec noattr 1 y "$(o good)"; } > "$W/g.tsv"
print "{\"rows\":[$(row flaky 1 outdated),$(row good 1 outdated),$(row mism 1 outdated),$(row needs 1 outdated),$(row unserved 1 outdated),$(row noattr 1 outdated),$(row dup 1 outdated),$(row dup 1 outdated),$(row fodin 1 outdated)]}" > "$W/g.json"
# the fake queue: rows from $FKROWS, as cache-api v44 serves them: /rows?system=<s> is the window ($FKWIN, else $FKROWS),
# &pname=a,b narrows $FKROWS to those pnames, and a bare /rows is refused (curl -f: rc 22). claim grants pnames[0] (no
# pnames: $FKNEXT, as the server hands out its next job), FKEMPTY=1: no job (someone else has it); FKIDS=1: an id and token
# per pname; FKSLOW=<s>: the claim reply is written, then curl takes <s> more (two jobs sharing one reply file collide).
# Every request is logged, body included; everything else goes to the real curl.
cat > "$W/fk/curl" <<'FK'
#!/bin/sh
q=; for a; do case $a in http://queue.invalid*) q=1;; esac; done; [ -n "$q" ] || exec "$FKREAL" "$@"
o=; u=; d=; w=; while [ $# -gt 0 ]; do case $1 in -o) o=$2; shift;; --data-binary) d=$2; shift;; -w) w=1; shift;; -m|-X|-H) shift;; -*) ;; *) u=$1;; esac; shift; done
# FKREQ=<dir>: each request kept as <dir>/<n>/{url,hdr,body} (hdr: the -H @- lines; an egress POST's body is its stdin)
kp() { [ -n "$FKREQ" ] || { cat > /dev/null; return; }; n=$(( $(cat "$FKREQ/n" 2> /dev/null || echo 0) + 1 )); echo $n > "$FKREQ/n"
  mkdir -p "$FKREQ/$n"; echo "$u" > "$FKREQ/$n/url"; if [ "$1" = body ]; then cat > "$FKREQ/$n/body"; else cat > "$FKREQ/$n/hdr"; printf %s "$d" > "$FKREQ/$n/body"; fi; }
case $u in */rows*) ;; */builder/egress) kp body;; *) kp;; esac; echo "$u $d" >> "$FKLOG"
qs() { echo "$u" | sed -n "s/.*[?\&]$1=\([^&]*\).*/\1/p" | sed 's/%2B/+/g'; }
case $u in
*/rows) exit 22;;
*/rows\?*attrs=1*) jq --arg s "$(qs system)" '{rows: [.rows[] | select(.system == $s)]}' "$FKROWS" > "$o";;
*/rows\?*pname=*) jq --arg s "$(qs system)" --arg p ",$(qs pname)," '{rows: [.rows[] | select(.system == $s and .attr == null and (.pname as $n | $p | contains("," + $n + ",")))]}' "$FKROWS" > "$o";;
*/rows\?system=*) jq --arg s "$(qs system)" '{rows: [.rows[] | select(.system == $s and .attr == null)]}' "${FKWIN:-$FKROWS}" > "$o";;
*/claim) case $d in *'"outs":'*) p=$(echo "$d" | sed -n 's/.*"outs":\["\([^"]*\)".*/\1/p'); [ -z "$FKGIVE" ] || p=$FKGIVE
  if [ -n "$FKEMPTY" ]; then echo '{"jobs":[]}'; else jq --arg o "$p" '{jobs: [.rows[] | select(.out == $o) | {id: 43, claim_token: "tok-43", pname, attr, out, commit,
    current_version: .current, target_version: .target}]}' "$FKROWS"; fi > "$o"; printf %s 200; exit 0;; esac
  p=$(echo "$d" | sed -n 's/.*"pnames":\["\([^"]*\)".*/\1/p'); [ -n "$p" ] || p=$FKNEXT; [ -z "$FKGIVE" ] || p=$FKGIVE
  i=42 t=00000000-0000-4000-8000-000000000042; [ -z "$FKIDS" ] || { i=$(printf %s "$p" | cksum | cut -d' ' -f1); t=tok-$p; }
  if [ -n "$FKEMPTY" ]; then echo '{"jobs":[]}'; else echo '{"jobs":[{"id":'$i',"claim_token":"'$t'","pname":"'$p'","current_version":"1","target_version":"1"}]}'; fi > "$o"
  [ -z "$FKSLOW" ] || sleep "$FKSLOW";;
*/complete) [ -z "$FK409" ] || { echo '{"error":"conflict"}' > "$o"; printf %s 409; exit 0; }; echo '{"id":42,"attempt":1,"state":"done","publication_verified":false,"attestation_recorded":false}' > "$o";;
# egress: 400 with "seen" unless ip is $FKSEEN (198.51.100.7); FKE500=1: a 500; FKE000=<n>: the first n get no answer (no DNS)
*/builder/egress) i=$(jq -r .ip "$FKREQ/$n/body"); sn=${FKSEEN:-198.51.100.7}
  if [ "${n:-0}" -le "${FKE000:-0}" ]; then echo "curl: (6) Could not resolve host: queue.invalid" >&2; c=000
  elif [ -n "$FKE500" ]; then echo '{"error":"x"}' > "$o"; c=500; elif [ "$i" != "$sn" ]; then echo '{"error":"ip must be the address this request comes from","seen":"'$sn'"}' > "$o"; c=400
  else echo '{"status":"registered","keyid":"qbhost","ip":"'$sn'","addresses":1,"expires_in":86400}' > "$o"; fi;;
# FKFAIL=<file>: while it exists, the next heartbeat answers 503 (and removes it)
*) echo '{"claim_expires_at":"x"}' > "$o"; case $u in */heartbeat) [ -z "$FKFAIL" ] || [ ! -e "$FKFAIL" ] || { rm -f "$FKFAIL"; c=503; };; esac;;
esac; [ -z "$w" ] || printf %s "${c:-200}"
FK
chmod +x "$W/fk/curl"
tk() { env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=${FKROWS:-$W/g.json} FKNEXT=flaky BUILDER_API=http://queue.invalid/q \
  BUILDER_RECIPES=file://$W/g.tsv BUILDER_CACHE=file://$W/cache BUILDER_FLAKE=$F BUILDER_LOAD_MAX=1000 "$@" ksh93 "$S" once 2>&1; }
has() { print -r -- "$out" | egrep -q -- "$1"; }
claims() { grep -c '/claim ' "$W/fk/log" 2>/dev/null; }
# NEG dry run: no bearer -> the gate runs up to the fetch, nothing is rebuilt, nothing claimed
rm -f "$W/bearer"; : > "$W/fk/log"; out=$(tk BUILDER_STATE=$W/st0); print -r -- "$out" | sed 's/^/   0 /'
has 'dry run: would fetch .*qb-good-1 and rebuild' && ! has 'rebuilt |claimed |claim [a-z]+ ->' && [[ $(claims) == 0 && ! -d $W/st0/tried ]] &&
  ok "NEG no bearer: gate runs, would rebuild good, no rebuild, no claim" || no "no-bearer tick"
# no credential under SMF (B10): one WARN, the instance marked degraded (svcs -xv then names it); when the bearer appears,
# the mark is cleared (a restart) and that tick stops; an operator's own mark is left alone. svcs and svcadm are fakes.
mkdir -p "$W/smf"; print -r -- 'echo "$*" >> "$SMFLOG"; exit 0' > "$W/smf/svcadm"; print -r -- 'cat "$SMFST"' > "$W/smf/svcs"
chmod +x "$W/smf/svcadm" "$W/smf/svcs"
sm() { : > "$W/smf/log"; print "$1" > "$W/smf/st"; : > "$W/fk/log"; out=$(tk SMFLOG=$W/smf/log SMFST=$W/smf/st SMF_FMRI=svc:/site/qb:default \
  BUILDER_STATE=$W/stc BUILDER_PATH="$W/smf:$W/fk:$PATH"); sl=$(<"$W/smf/log"); }
sm online; print -r -- "$out" | grep -i 'credential' | sed 's/^/   c /'
has 'WARN: no queue credential' && has 'dry run: would fetch .*qb-good-1' && [[ $sl == 'mark degraded svc:/site/qb:default' && $(claims) == 0 ]] &&
  ok "no credential under SMF: one WARN, marked degraded, a dry run" || no "no-credential SMF mark: $sl"
print x > "$W/bearer"; sm degraded
[[ $sl == 'clear svc:/site/qb:default' && $(claims) == 0 ]] && ! has 'plan:' && ok "the credential appears: our mark cleared, that tick stops" ||
  no "credential back: $sl, $(claims) claims"
sm degraded; [[ -z $sl ]] && has 'plan:' && ok "NEG a degraded mark the builder did not set: left alone, the tick runs" || no "operator mark: $sl"
rm -f "$W/bearer"
print x > "$W/bearer"; : > "$W/fk/log"; out=$(tk); print -r -- "$out" | sed 's/^/   1 /'; c=$(<"$W/fk/log"); print -r -- "$c" | sed 's/^/   q /'
nc() { print -r -- "$c" | grep '/claim ' | grep -c "\"pnames\":\[\"$1\"\]"; }
[[ $(claims) -ge 1 && $(print -r -- "$c" | grep '/claim ' | grep -vc '"pnames":\["') == 0 ]] && ok "every claim carries pnames ($(claims) claims)" || no "a claim without pnames"
has 'decline flaky: nix build --rebuild .* failed' && [[ $(nc flaky) == 0 ]] && ! print -r -- "$c" | grep -q '"pnames":\[\]' &&
  ! print -r -- "$c" | grep '/claim ' | grep -vEq '"pnames":\["(good|fodin)"\]' && ok "NEG a failed (nondeterministic) rebuild: declined, no claim" || no "flaky was claimed or not rebuilt"
has 'decline mism: the local .*qb-mism-1 has sha256:.*, cache.solnix.io serves sha256:0000' && [[ $(nc mism) == 0 ]] && ok "NEG local NarHash != served NarHash: declined before any build, no claim" || no "mism"
has 'decline needs: the dry run would build 1 non-fixed-output derivations' && [[ $(nc needs) == 0 ]] && ok "NEG the dry run lists a local build of a non-FOD input: declined, no claim" || no "needs"
has 'fodin: rebuilt .* identical' && [[ $(nc fodin) == 1 ]] && ok "a leaf whose only local input is a fixed-output derivation (a tarball): built and claimed" || no "fodin: $(print -r -- "$out" | grep fodin | tail -2)"
has 'decline unserved: .* is not served' && [[ $(nc unserved) == 0 ]] && ok "NEG out not served: declined (a first build needs the submit key), no claim" || no "unserved"
has 'decline noattr: no packages.x86_64-solaris attr' && [[ $(nc noattr) == 0 ]] && ok "NEG no attr evaluates to the out: declined" || no "noattr"
has 'decline dup: more than one' && [[ $(nc dup) == 0 ]] && ok "NEG two rows of one pname: declined (pnames cannot choose)" || no "dup"
has 'good: rebuilt .*qb-good-1 here, identical' && [[ $(nc good) == 1 ]] && print -r -- "$c" | grep -q '/42/heartbeat' &&
  print -r -- "$c" | grep '/42/complete' | grep -q "\"claim_token\":\"00000000-0000-4000-8000-000000000042\",\"status\":\"done\",\"version\":\"1\",\"nar_hash\":\"$GH\",\"store_path\":\"$(o good)\"" &&
  ok "good: rebuilt identical, then claimed pnames=[good] max 1, heartbeat, complete done with the served NarHash" || no "good"
: > "$W/fk/log"; out=$(tk FKEMPTY=1); print -r -- "$out" | sed 's/^/   2 /'; c=$(<"$W/fk/log")
has 'good: rebuilt and matched on an earlier tick' && has 'claim good -> no job' && ! print -r -- "$c" | grep -q 'complete' &&
  has 'decline flaky: nix build --rebuild' && ! has 'identical to the served' && ok "tick 2: no rebuild repeated (memo), empty claim -> nothing completed" || no "tick 2"
# a job the server should never hand out (not the pname asked for) is reported failed with the reason, never done
print "{\"rows\":[$(row good 1 outdated)]}" > "$W/g1.json"; : > "$W/fk/log"; out=$(tk FKROWS=$W/g1.json FKGIVE=flaky); c=$(<"$W/fk/log")
print -r -- "$c" | grep '/42/complete' | grep -q '"status":"failed","error":"[^"]*claimed pnames=\[good\] 1 and was given flaky 1"' &&
  ! print -r -- "$c" | grep -q '"status":"done"' && ok "a job other than the one asked for: completed failed with the reason, never done" || no "wrong job: $out"
# a hung `nix store ls` (seen on dixi 2026-10-29: > 8 min) must not wedge the plan: has_man gives up after 120 s
mkdir -p "$W/hang"; printf '#!/bin/sh\ncase $1 in store) exec sleep 100000;; esac\nexec %s "$@"\n' "$(whence -p nix)" > "$W/hang/nix"; chmod +x "$W/hang/nix"
print "{\"rows\":[$(row wget 1.24.5 manpage-missing)]}" > "$W/h.json"; SECONDS=0
env BUILDER_PATH="$W/hang:$PATH" ksh93 "$S" plan "$W/h.json" "$W/r.tsv" > "$W/h.out" 2>&1 & hp=$!
{ sleep 400; kill $hp; } > /dev/null 2>&1 & hw=$!; wait $hp; kill $hw 2> /dev/null; t=${SECONDS%.*}
grep -q '^wget MAN-GAP' "$W/h.out" && (( t < 300 )) && ok "a hung nix store ls: plan still decides in ${t}s ($(<"$W/h.out"))" || no "hung nix store ls: ${t}s: $(<"$W/h.out")"
out=$(env BUILDER_LOAD_MAX=0 ksh93 "$S" once 2>&1); print -r -- "$out" | grep -q 'not idle' && ok "NEG busy (load >= 0): does nothing" || no "busy: $out"
# live: jq through the real gate: the real served recipes (two jq rows), solnix main (BUILDER_FLAKE's default) and
# cache.solnix.io, bearer present so the gate goes as far as it can (claims go to the fake queue).
print x > "$W/bearer"; print "{\"rows\":[$(row jq 1.7.1 outdated)]}" > "$W/l.json"; : > "$W/fk/log"
out=$(env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/l.json BUILDER_API=http://queue.invalid/q BUILDER_STATE=$W/stl BUILDER_LOAD_MAX=1000 ksh93 "$S" once 2>&1)
print -r -- "$out" | sed 's/^/   L /'
if has 'decline jq: the dry run would build [0-9]+ (non-fixed-output )?derivations'; then [[ $(claims) == 0 ]] && ok "live jq: the real dry run needs local builds of its inputs -> declined, no claim" || no "live jq claimed"
elif has 'decline jq: nix build --rebuild .* failed'; then [[ $(claims) == 0 ]] && ok "live jq: served, but its rebuild can't run here (an input such as gcc is not substitutable yet) -> declined, no claim" || no "live jq claimed after a failed rebuild"
elif has 'decline jq: no packages.x86_64-solaris attr of .* evaluates to'; then [[ $(claims) == 0 ]] && ok "live jq: main has moved past every served jq out (a rebuild wave not yet served) -> declined, no claim" || no "live jq claimed with no attr"
elif has 'decline jq: .* is not served'; then [[ $(claims) == 0 ]] && ok "live jq: main's jq out is not served yet (a wave not yet published) -> declined, no claim" || no "live jq claimed an unserved out"
elif has 'jq: rebuilt .* identical'; then [[ $(claims) == 1 ]] && ok "live jq: rebuilt identical to the served NAR -> one claim (a solnix host builds now)" || no "live jq"
else no "live jq"; fi
# plan order = claim order: priority ascending, oldest first (the public listing is priority DESC)
print '{"rows":[{"pname":"zz","target":"1","current":"1","system":"x86_64-solaris","reasons":"user-request","priority":100,"age_secs":5},{"pname":"aa","target":"1","current":"1","system":"x86_64-solaris","reasons":"outdated","priority":0,"age_secs":9},{"pname":"mm","target":"1","current":"1","system":"x86_64-solaris","reasons":"outdated","priority":0,"age_secs":99}]}' > "$W/o.json"
o=$(ksh93 "$S" plan "$W/o.json" "$W/r.tsv" 2>/dev/null < /dev/null | cut -d' ' -f1 | tr '\n' ' ')
[[ $o == "mm aa zz " ]] && ok "plan order: priority asc, oldest first ($o)" || no "plan order: $o"
# the pause between ticks: random, inside 10..30 min, so a fleet doesn't poll solnix.io in step (a script without
# `pause` falls into its loop: refuse it up front)
grep -q '^pause) pause' "$S" || no "no pause: the tick interval is fixed"
grep -q '^pause) pause' "$S" && { lo=99999; hi=0; for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do p=$(ksh93 "$S" pause < /dev/null); (( p < lo )) && lo=$p; (( p > hi )) && hi=$p; done
(( lo >= 600 && hi <= 1800 && hi > lo )) && ok "pause between ticks random in [600,1800] (saw $lo..$hi)" || no "pause: $lo..$hi"; }
# --- 4. parallel (qbuild4). The listing: ?system= window + ?pname= for every served recipe pname (100 a query).
print "{\"rows\":[$(row zzz 9 nixpkgs),$(row good 1 outdated aarch64-solaris)]}" > "$W/win.json"
print "{\"rows\":[$(row zzz 9 nixpkgs),$(row good 1 outdated),$(row openssl3 3.4.0 manpage-missing),$(row good 1 outdated aarch64-solaris)]}" > "$W/all.json"
{ cat "$W/g.tsv"; tail -n +2 "$W/r.tsv"; i=0; while (( (i += 1) <= 230 )); do rec x$i 1 y /nix/store/x; done; } > "$W/big.tsv"
: > "$W/fk/log"; env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/all.json FKWIN=$W/win.json BUILDER_API=http://queue.invalid/q \
  ksh93 "$S" rows "$W/m.json" "$W/big.tsv" > "$W/m.err" 2>&1; c=$(<"$W/fk/log")
[[ $(jq -c '[.rows[] | .pname + "@" + .system] | sort' "$W/m.json") == '["good@x86_64-solaris","openssl3@x86_64-solaris","zzz@x86_64-solaris"]' ]] &&
  print -r -- "$c" | grep -q '^http://queue.invalid/q/rows?system=x86_64-solaris $' && [[ $(print -r -- "$c" | grep -c 'rows?system=x86_64-solaris&pname=') == 3 ]] &&
  print -r -- "$c" | grep 'pname=' | grep -q '[=,]openssl3[,& ]' && print -r -- "$c" | grep 'pname=' | grep -q '[=,]x230[,& ]' &&
  ! print -r -- "$c" | grep -q '/rows ' && ok "rows: ?system= window + ?pname= (3 queries for 250 pnames, openssl3 too): good past the window seen once, no other system" ||
  no "rows: $(jq -c . "$W/m.json" 2>&1) $(<"$W/m.err") $c"
# size: jobs = floor((CPUs - busy) / cores), capped by BUILDER_JOBS; a numeric loadMax keeps the old gate (0 or >= 1 job)
sz() { env BUILDER_NCPU=$1 BUILDER_BUSY=$2 BUILDER_JOBS=$3 BUILDER_CORES=$4 BUILDER_LOAD_MAX=$5 ksh93 "$S" size; }
z="$(sz 32 0 auto 4 auto)|$(sz 32 10 auto 4 auto)|$(sz 32 30 auto 4 auto)|$(sz 32 0 4 0 auto)|$(sz 20 10 4 4 auto)|$(sz 32 1.5 1 0 2)|$(sz 32 2.5 1 0 2)|$(sz 32 0 1 0 2)"
[[ $z == "8 4 0|5 4 10|0 4 30|4 8 0|2 4 10|1 32 1.5|0 32 2.5|1 32 0" ]] && ok "size: dedicated 8 jobs idle, 5 with 10 CPUs busy, 0 with 30; lixi 2 of 4 with 10 busy; loadMax 2 gate as before" || no "size: $z"
# opportunistic: 2/3 (BUILDER_SHARE 66) of the CPUs other work leaves idle; it stops when the user is busy. A builder that ignores
# BUILDER_SHARE gives 10/6/1 here and fails.
so() { env BUILDER_NCPU=20 BUILDER_BUSY=$1 BUILDER_JOBS=auto BUILDER_CORES=2 BUILDER_LOAD_MAX=auto BUILDER_SHARE=66 ksh93 "$S" size; }
z="$(so 0)|$(so 8)|$(so 18)"
[[ $z == "6 2 0|3 2 8|0 2 18" ]] && ok "size: opportunistic lixi 6 jobs idle, 3 with 8 CPUs busy, 0 with 18 (2/3 of the idle CPUs)" || no "size opportunistic: $z"
z=$(ksh93 "$S" size); [[ $z == +([0-9])\ +([0-9])\ +([0-9.]) ]] && ok "size from a real vmstat sample: $z" || no "size (vmstat): $z"
# N=4: four 4 s builds at once, each its own state dir, its own claim (FKIDS: an id and token per pname), the claim reply
# slow (FKSLOW) so jobs sharing one reply file would read each other's; cores3's out is the build's NIX_BUILD_CORES (3)
print "{\"rows\":[$(row p1 1 outdated),$(row p2 1 outdated),$(row p3 1 outdated),$(row p4 1 outdated),$(row cores3 1 outdated)]}" > "$W/p.json"
win() { typeset a b; a=$(print -r -- "$out" | grep " builder: $1: rebuilding " | cut -d' ' -f1); b=$(print -r -- "$out" | grep " builder: $1: rebuilt " | cut -d' ' -f1)
  [[ -n $a && -n $b ]] && print $(printf '%(%s)T' "$a") $(printf '%(%s)T' "$b"); }
ovl() { typeset hs=0 le=9999999999 x a b; for x in p1 p2 p3 p4; do set -- $(win $x); [[ -n $2 ]] || return 2; (( $1 > hs )) && hs=$1; (( $2 < le )) && le=$2; done; (( hs < le )); }
pt() { : > "$W/fk/log"; SECONDS=0; out=$(tk FKROWS=$W/p.json FKIDS=1 FKSLOW=2 BUILDER_LOAD_MAX=auto BUILDER_BUSY=0 BUILDER_NCPU=12 BUILDER_CORES=3 "$@"); prc=$?; pd=${SECONDS%.*}; c=$(<"$W/fk/log"); }
pt BUILDER_JOBS=4 BUILDER_STATE=$W/stp; print -r -- "$out" | sed 's/^/   P /'
has 'up to 4 jobs of 3 cores' && ovl && ok "N=4: p1..p4 rebuilt at the same time (every build window overlaps the others; tick ${pd}s)" || no "N=4 overlap: $(for x in p1 p2 p3 p4; do print -n "$x=$(win $x) "; done)"
pc=0; for x in p1 p2 p3 p4 cores3; do id=$(printf %s "$x" | cksum | cut -d' ' -f1); nh=$(nawk '/^NarHash:/ {print $2}' "$(hp $(o $x))")
  [[ $(print -r -- "$c" | grep -c "/$id/complete .*\"claim_token\":\"tok-$x\",\"status\":\"done\",\"version\":\"1\",\"nar_hash\":\"$nh\",\"store_path\":\"$(o $x)\"") == 1 ]] && pc=$((pc + 1)); done
(( pc == 5 )) && ! print -r -- "$c" | grep -q '"status":"failed"' && [[ -s $W/stp/job/p3/claim.json && $(jq -r '.jobs[0].pname' "$W/stp/job/p3/claim.json") == p3 ]] &&
  ok "N=4: five jobs, five claims, each completed done with its own id, token, out and NarHash (no shared state)" || no "N=4 claims: $pc of 5 right: $(print -r -- "$c" | grep -E 'complete|claim ')"
has 'cores3: rebuilt .* identical' && ok "--option cores reaches the build: cores3 (out = NIX_BUILD_CORES = 3) rebuilt identical" || no "cores3: $(print -r -- "$out" | grep cores3)"
(( prc == 0 )) && ok "a tick that rebuilt and claimed returns 0 (the loop re-ticks soon)" || no "N=4 tick rc $prc"
# N=1, the same rows: one at a time, exactly as before qbuild4 (the overlap check can fail)
pt BUILDER_JOBS=1 BUILDER_STATE=$W/stp1; ovl; r=$?
has 'up to 1 jobs of 3 cores' && (( r == 1 && pd >= 16 )) && [[ $(print -r -- "$out" | grep -c ': rebuilt .* identical') == 5 ]] &&
  ok "N=1: the same five rebuilt one after another (no overlap, ${pd}s), all claimed" || no "N=1 serial: r=$r ${pd}s"
# N=1 (JOBMAX=1): a job's own rebuild bound must still fire. nice that hangs 30 s, BUILDER_BUILD_SECS=3
mkdir -p "$W/nice"; printf '#!/bin/sh\nexec sleep 30\n' > "$W/nice/nice"; chmod +x "$W/nice/nice"; print "{\"rows\":[$(row good 1 outdated)]}" > "$W/g1.json"
SECONDS=0; out=$(env BUILDER_PATH="$W/nice:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/g1.json BUILDER_API=http://queue.invalid/q BUILDER_RECIPES=file://$W/g.tsv \
  BUILDER_CACHE=file://$W/cache BUILDER_FLAKE=$F BUILDER_LOAD_MAX=1000 BUILDER_STATE=$W/stn BUILDER_BUILD_SECS=3 ksh93 "$S" once 2>&1); t=${SECONDS%.*}
# (the hung nice runs before nix, so the drv never starts: the host's failure, not memo'd, idle1)
has 'decline good: the host, not the recipe, failed the rebuild .*the drv never started' && ! ls "$W/stn/tried" 2> /dev/null | grep -q 'qb-good-1.*out$' && (( t < 25 )) &&
  ok "N=1: a hung rebuild is killed at BUILDER_BUILD_SECS (${t}s); the drv never started, so no memo" || no "N=1 bound: ${t}s $out"
# a tick with nothing to build returns non-zero: the loop backs off to the long pause
print "{\"rows\":[$(row ninja 1.12.1 outdated)]}" > "$W/n.json"; tk FKROWS=$W/n.json BUILDER_STATE=$W/stz > /dev/null; r=$?
lo=99999; hi=0; for i in 1 2 3 4 5 6 7 8 9 10 11 12; do p=$(BUILDER_BUSY_TICK_MIN=60 BUILDER_BUSY_TICK_MAX=300 ksh93 "$S" pause busy); (( p < lo )) && lo=$p; (( p > hi )) && hi=$p; done
(( r != 0 && lo >= 60 && hi <= 300 && hi > lo )) && [[ $(ksh93 "$S" pause busy) == +([0-9]) ]] && (( $(ksh93 "$S" pause busy) >= 600 )) &&
  ok "nothing to build: tick rc $r (long pause); busy pause random in the busy range ($lo..$hi), defaults to the long range" || no "pause: rc $r busy $lo..$hi"
# --- 5. fleet1: each row is evaluated at the commit that ADDED it (head has moved on), GC-safe rebuilds. A git fixture shaped like
# the real served file (2026-11-02: T1 from 540d65c on main, W0-W2 from b080459 on wave5, where gcc moved and T1's outs differ):
#   main: A adds pin1 (out A1), gcd, pin-camel; then B moves pin1 to B1 (head; never served).
#   side (from A): W moves "gcc", so pin1 there is W1 != A1; it adds wrow (out WW). The served file = side's: A's rows + wrow.
#   pin1 must build at A, wrow at W: one pin for the whole file (A or W) gets one of the two wrong, and head (B) has neither.
R=$W/repo; mkdir -p "$R/docs/registry"; gt() { git -C "$R" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
pf() { print -r -- "{ outputs = { self }: let mk = name: script: derivation { inherit name; system = \"x86_64-solaris\"; builder = \"/bin/sh\"; args = [ \"-c\" script ]; };
  in { packages.x86_64-solaris = { pin1 = mk \"qb-pin1-$1-${W##*/}\" \"echo $1 > \$out\"; gcd = mk \"qb-gcd-${W##*/}\" \"echo gcd > \$out\";
    pinCamel = mk \"qb-camel-${W##*/}\" \"echo c > \$out\"; ${2:-} }; }; }" > "$R/flake.nix"; gt add -A; }
po() { nix eval --raw "git+file://$R?rev=$(git -C "$R" rev-parse HEAD)#packages.x86_64-solaris.$1.outPath" 2> /dev/null; }
gt init -b main; pf A; gt commit -m A; A1=$(po pin1); AG=$(po gcd); AC=$(po pinCamel)
{ print -r -- "$H"; rec pin1 1 y "$A1"; rec gcd 1 y "$AG"; rec pin-camel 1 y "$AC"; } > "$R/docs/registry/recipes.tsv"; gt add -A; gt commit -m rowsA; RA=$(git -C "$R" rev-parse HEAD)
gt checkout -b side; pf W "wrow = mk \"qb-wrow-W-${W##*/}\" \"echo w > \$out\";"; gt commit -m W; W1=$(po pin1); WW=$(po wrow)
rec wrow 1 y "$WW" >> "$R/docs/registry/recipes.tsv"; gt add -A; gt commit -m rowsW; RW=$(git -C "$R" rev-parse HEAD)
gt checkout main; pf B; gt commit -m B; B1=$(po pin1); sed "s|$A1|$B1|" "$R/docs/registry/recipes.tsv" > "$W/x" && mv "$W/x" "$R/docs/registry/recipes.tsv"; gt add -A; gt commit -m rowsB
git -C "$R" show "$RA:docs/registry/recipes.tsv" > "$W/served.tsv"; git -C "$R" show "$RW:docs/registry/recipes.tsv" > "$W/servedW.tsv"
nix build --no-link "git+file://$R?rev=$RA#packages.x86_64-solaris."{pin1,gcd,pinCamel} "git+file://$R?rev=$RW#packages.x86_64-solaris.wrow" >> "$W/fixture.log" 2>&1 &&
  nix copy --to "file://$W/cache" "$A1" "$AG" "$AC" "$WW" >> "$W/fixture.log" 2>&1 &&
  [[ -n $A1 && -n $B1 && -n $W1 && -n $WW && $A1 != "$B1" && $A1 != "$W1" ]] || no "fixture: A=$A1 B=$B1 W=$W1 WW=$WW $(tail -2 "$W/fixture.log")"
print "{\"rows\":[$(row pin1 1 outdated),$(row gcd 1 outdated),$(row pin-camel 1 outdated)]}" > "$W/pin.json"
# nice, as the builder calls it before `nix build --rebuild`: for gcd it first deletes gcd's out AND its drv, as a min-free GC on a
# busy host would (nix-store --delete counts paths outside its set as alive, and keep-outputs keeps an out alive through its drv,
# so deleting the out alone is always refused); NOSPACE=1: the rebuild fails as a full disk does.
mkdir -p "$W/gcn"; printf '#!/bin/sh\ncase " $* " in *qb-gcd-*) nix-store --delete "$GCDEL" "$(nix-store -q --deriver "$GCDEL")" >> "$GCLOG" 2>&1;; esac\n[ -z "$NOSPACE" ] || { echo "error: writing to file: No space left on device" >&2; exit 1; }\n[ -z "$STALEW" ] || { echo "> rm: cannot remove '"'"'/var/tmp/cargo-597fba60e295d4fa'"'"': Permission denied" >&2; exit 1; }\nexec /usr/bin/nice "$@"\n' > "$W/gcn/nice"; chmod +x "$W/gcn/nice"
pk() { : > "$W/fk/log"; : > "$W/gc.log"; out=$(env BUILDER_PATH="$W/gcn:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/pin.json BUILDER_API=http://queue.invalid/q \
  BUILDER_CACHE=file://$W/cache BUILDER_FLAKE="git+file://$R?ref=main" BUILDER_LOAD_MAX=1000 GCDEL=$AG GCLOG=$W/gc.log "$@" ksh93 "$S" once 2>&1); c=$(<"$W/fk/log"); }
pk BUILDER_RECIPES=file://$W/served.tsv BUILDER_STATE=$W/stpin; print -r -- "$out" | sed 's/^/   N /'
has 'pin1: rebuilt .*qb-pin1-A-.* identical' && [[ $(nc pin1) == 1 ]] && print -r -- "$c" | grep '/complete' | grep -q "\"store_path\":\"$A1\"" &&
  ok "head moved past the served out: the builder evaluates pin1 at the commit that added its row ($RA), rebuilds out A, claims it" || no "origin: $(print -r -- "$out" | grep -E 'origins|pin1')"
has 'pin-camel: rebuilt .* identical' && ok "pname pin-camel -> attr pinCamel (gcc-wrapper -> gccWrapper)" || no "camel: $(print -r -- "$out" | grep camel)"
has 'gcd: rebuilt .* identical' && grep -q 'still alive' "$W/gc.log" && [[ -e $AG && -e $(nix-store -q --deriver "$AG") ]] &&
  ok "a GC between fetch and --rebuild cannot take the fetched served out or its drv (job roots): rebuilt identical" || no "gc root: $(<"$W/gc.log") $(print -r -- "$out" | grep gcd)"
[[ ! -e $W/stpin/job/gcd/root-out && ! -e $W/stpin/job/gcd/root-drv ]] && ok "the job's roots are dropped when the job ends" || no "job roots left behind"
# the served file mixes two batches from two commits on two branches (T1-like pin1 from A on main, W-like wrow from W on side):
# each row is built at its own commit, in the same tick
print "{\"rows\":[$(row pin1 1 outdated),$(row wrow 1 outdated)]}" > "$W/mix.json"
pk BUILDER_RECIPES=file://$W/servedW.tsv BUILDER_STATE=$W/stmix FKROWS=$W/mix.json; print -r -- "$out" | sed 's/^/   M /'
# the tick's sizing survives the origin map (ksh93 name() functions share the caller's scope: a helper's b/c once overwrote
# busy/cores with a commit sha, live on dixi 2026-11-02)
has 'up to [0-9]+ jobs of [0-9]+ cores \([0-9.]+ of [0-9]+ CPUs busy\)' && ! has 'jobs of [0-9]+ cores \([0-9a-f]{40} of' && ! has 'rebuilding .*\([0-9a-f]{12,} cores\)' &&
  ok "the origin map leaves the tick's busy and cores alone" || no "sizing clobbered: $(print -r -- "$out" | grep -E 'up to|cores\)' | head -2)"
has 'pin1: rebuilt .*qb-pin1-A-.* identical' && has 'wrow: rebuilt .*qb-wrow-W-.* identical' && [[ $(nc pin1) == 1 && $(nc wrow) == 1 ]] &&
  ok "two batches from two commits (main A, side W) in one served file: pin1 built at A, wrow at W, both claimed" || no "mixed: $(print -r -- "$out" | grep -E 'origins|pin1|wrow')"
# NEG: one pin for the whole file, either commit: the origin map says every out came from that commit (what a single blob pin does)
for x in A W; do eval "rv=\$R$x"; sed "s|\t[0-9a-f]\{40\}\$|\t$rv|" "$W/stmix/origins" > "$W/one.$x"; done
for x in A W; do  # a builder whose origins() is replaced by "every out came from $x": the single-pin behaviour
  sed "s|^origins() {|origins() { cat \"$W/one.$x\"; return 0; }; origins_unused() {|" "$S" > "$W/single-$x.sh"
  : > "$W/fk/log"; out=$(env BUILDER_PATH="$W/gcn:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/mix.json BUILDER_API=http://queue.invalid/q \
    BUILDER_CACHE=file://$W/cache BUILDER_FLAKE="git+file://$R?ref=main" BUILDER_LOAD_MAX=1000 BUILDER_RECIPES=file://$W/servedW.tsv BUILDER_STATE=$W/stone$x ksh93 "$W/single-$x.sh" once 2>&1); c=$(<"$W/fk/log")
  eval "n$x=\"\$(nc pin1) \$(nc wrow)\""
done
[[ $nA == "1 0" && $nW == "0 1" ]] && ok "NEG one pin for the whole file gets one batch wrong: at A wrow declines (1 0), at W pin1 declines (W moved it: 0 1)" || no "single pin: A=$nA W=$nW"
# NEG: no origin for a row (its out is in no commit's recipes.tsv) and head has moved on: declined, no claim
{ cat "$W/served.tsv"; } | sed "s|$A1|/nix/store/00000000000000000000000000000000-qb-pin1-A|" > "$W/served2.tsv"; pk BUILDER_RECIPES=file://$W/served2.tsv BUILDER_STATE=$W/stpin2
has 'decline pin1: no packages.x86_64-solaris attr at its commit' && [[ $(nc pin1) == 0 ]] &&
  ok "NEG a row whose out no commit added and head does not evaluate: declined, no claim" || no "neg origin: $(print -r -- "$out" | grep -E 'origins|pin1')"
# rows[].commit (infra 2026-11-02 §7): evaluated first. The origin map is emptied (BUILDER_FLAKE points at a repo that is not a
# git repo for origins), so only rows[].commit can bring pin1's out A; NEG: a commit that is not a full sha is ignored
rc() { print -n "{\"pname\":\"$1\",\"target\":\"1\",\"current\":\"1\",\"system\":\"x86_64-solaris\",\"reasons\":\"outdated\",\"attempts\":0,\"commit\":\"$2\"}"; }
print "{\"rows\":[$(rc pin1 "$RA")]}" > "$W/pinc.json"; print "{\"rows\":[$(rc pin1 "${RA:0:12}\$(id)")]}" > "$W/pinb.json"
mkdir -p "$W/nogit"; printf '#!/bin/sh\ncase "$*" in *hash-object*) exec %s "$@";; esac\nexit 1\n' "$(whence -p git)" > "$W/nogit/git"; chmod +x "$W/nogit/git"
pc() { : > "$W/fk/log"; out=$(env BUILDER_PATH="$W/nogit:$W/gcn:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log BUILDER_API=http://queue.invalid/q BUILDER_CACHE=file://$W/cache \
  BUILDER_FLAKE="git+file://$R?ref=main" BUILDER_LOAD_MAX=1000 BUILDER_RECIPES=file://$W/served.tsv "$@" ksh93 "$S" once 2>&1); c=$(<"$W/fk/log"); }
pc BUILDER_STATE=$W/stpc FKROWS=$W/pinc.json
has 'row origins: 0 commits' && has 'pin1: rebuilt .*qb-pin1-A-.* identical' && [[ $(nc pin1) == 1 ]] &&
  ok "rows[].commit: with no origin map, the row's commit alone brings out A: rebuilt, claimed" || no "row commit: $(print -r -- "$out" | grep -E 'origins|pin1')"
P2=$(ksh93 "$S" plan "$W/pinc.json" "$W/served.tsv" 2> /dev/null); P3=$(ksh93 "$S" plan "$W/pinb.json" "$W/served.tsv" 2> /dev/null)
[[ $P2 == "pin1 BUILD $A1 1 $RA" && $P3 == "pin1 BUILD $A1 1 -" ]] && ok "plan carries a full-sha row commit, drops anything else ($P3)" || no "plan commit: $P2 | $P3"
pc BUILDER_STATE=$W/stpb FKROWS=$W/pinb.json
has 'decline pin1: no packages.x86_64-solaris attr' && [[ $(nc pin1) == 0 ]] && ok "NEG a row commit that is not a full sha is ignored: declined, no claim" || no "bad commit: $(print -r -- "$out" | grep pin1)"
# a cached eval at a fixed rev is reused on the next tick (no nix eval): the second tick of stmix finds both in $BUILDER_STATE/eval
ls "$W/stmix/eval" 2> /dev/null | grep -q "^$RA\.x86_64-solaris\.pin1\.outs$" && ls "$W/stmix/eval" | grep -q "^$RW\.x86_64-solaris\.wrow\.outs$" &&
  ok "evals cached per (commit, system, attr): $(ls "$W/stmix/eval" | grep -vc miss) hits kept" || no "eval cache: $(ls "$W/stmix/eval" 2>&1)"
# a full disk during the rebuild is not the recipe's fault: no memo, the next tick tries again (a nondeterministic build IS memo'd, flaky above)
pk BUILDER_RECIPES=file://$W/served.tsv BUILDER_STATE=$W/stns NOSPACE=1
has 'decline pin1: the host, not the recipe, failed the rebuild' && [[ $(ls "$W/stns/tried" | grep -c 'pin1.*out$') == 0 && $(nc pin1) == 0 ]] &&
  ok "no space during the rebuild: declined, not memo'd, no claim" || no "nospace: $(print -r -- "$out" | grep pin1) $(ls "$W/stns/tried")"
# a fixed W dir left by a build killed in a reboot (another nixbld's, 0700): the rebuild fails on rm, which is the host's state, not the recipe
pk BUILDER_RECIPES=file://$W/served.tsv BUILDER_STATE=$W/stsw STALEW=1
has 'decline pin1: the host, not the recipe, failed the rebuild' && [[ $(ls "$W/stsw/tried" | grep -c 'pin1.*out$') == 0 ]] &&
  ok "a stale fixed build dir (rm Permission denied): declined, not memo'd" || no "stale W: $(print -r -- "$out" | grep pin1) $(ls "$W/stsw/tried")"
# at start (the SMF loop, before its first tick) the sweep runs with age 0. Checked on the script, since the loop never exits.
grep -q 'ksh93 "$BUILDER_WSWEEP" 0 |' "$S" && ok "the builder sweeps stale fixed build dirs at start, whatever their age" || no "no start sweep"
# --- 5b. a row may name a NON-DEFAULT output (gcc's -lib; every wave6 mk-src-pkg drv has out + debug, some man/info/doc):
# drv_for evaluates every output and returns <drv>^<that output>; the rebuild and its claim use that output. A builder that
# compares only .outPath (OLD_BUILDER, the pre-fleet3 one) MISSes the -debug row: negative control.
R5=$W/repo5; mkdir -p "$R5"; g5() { git -C "$R5" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
print -r -- "{ outputs = { self }: { packages.x86_64-solaris.mo = derivation { name = \"qb-mo-1\"; pname = \"mo\"; version = \"1\";
  system = \"x86_64-solaris\"; outputs = [ \"out\" \"debug\" ]; builder = \"/bin/sh\";
  args = [ \"-c\" \"echo mo-${W##*/} > \$out; echo dbg-${W##*/} > \$debug\" ]; }; }; }" > "$R5/flake.nix"
g5 init -b main; g5 add -A; g5 commit -m mo; R5H=$(git -C "$R5" rev-parse HEAD)
MO=$(nix eval --raw "git+file://$R5?rev=$R5H#packages.x86_64-solaris.mo.out.outPath" 2> /dev/null)
MD=$(nix eval --raw "git+file://$R5?rev=$R5H#packages.x86_64-solaris.mo.debug.outPath" 2> /dev/null)
MV=$(nix eval --raw "git+file://$R5?rev=$R5H#packages.x86_64-solaris.mo.drvPath" 2> /dev/null)
nix build --no-link "git+file://$R5?rev=$R5H#packages.x86_64-solaris.mo^*" >> "$W/fixture.log" 2>&1 && nix copy --to "file://$W/cache" "$MO" "$MD" >> "$W/fixture.log" 2>&1 &&
  [[ $MD == *-qb-mo-1-debug && -e $MD ]] || no "fixture 5b: MO=$MO MD=$MD $(tail -2 "$W/fixture.log")"
df5() { ( eval "$(sed -n '/^bounded() {/,/^}/p; /^evattr() {/,/^}/p; /^drv_for() {/,/^}/p' "${2:-$S}")"
  BUILDER_SYSTEM=x86_64-solaris BUILDER_STATE=$W/st5b BUILDER_FLAKE="git+file://$R5?ref=main" J=x; drv_for mo "$1" "$R5H" ); }
r=$(df5 "$MD") && [[ $r == "$MD $MV^debug" ]] && ok "drv_for: a -debug row (out + debug outputs): FOUND $MV^debug" || no "drv_for debug: '$r'"
r=$(df5 "/nix/store/00000000000000000000000000000000-qb-mo-1-debug,$MO") && [[ $r == "$MO $MV^out" ]] && ok "drv_for: the default out still FOUND ^out" || no "drv_for out: '$r'"
r=$(df5 "$MD,$MO") && [[ $r == "$MO $MV^out"$'\n'"$MD $MV^debug" ]] && ok "drv_for: a job listing both outputs gets both lines, the default output (the primary) first" || no "drv_for both: '$r'"
ls "$W/st5b/eval/$R5H.x86_64-solaris.mo"* 2> /dev/null | grep -q '\.outs$' && (( $(wc -l < "$W/st5b/eval/$R5H.x86_64-solaris.mo.outs") == 2 )) &&
  r=$(df5 "$MD") && [[ $r == "$MD $MV^debug" ]] && ok "the eval cache keeps every output per (rev, system, attr) (.outs, 2 lines), and a cache hit finds -debug" || no "cache: $(ls "$W/st5b/eval" 2>&1)"
! df5 /nix/store/00000000000000000000000000000000-qb-mo-2-debug > /dev/null && ok "NEG drv_for: an out no output of the attr has (another version): MISS" || no "drv_for wrong out FOUND"
if [[ -n ${OLD_BUILDER:-} ]]; then ! df5 "$MD" "$OLD_BUILDER" > /dev/null && ok "NEG a builder before this change ($OLD_BUILDER) MISSes the -debug row (the bug this fixes)" || no "old builder found -debug: the control cannot fail"
else print "SKIP drv_for negative control: OLD_BUILDER unset (not counted as a pass)"; fi
# a tick: the -debug row is rebuilt as <drv>^debug and claimed with the debug out and its served NarHash
{ print -r -- "$H"; rec mo 1 y "$MD"; } > "$W/mo.tsv"; print "{\"rows\":[$(row mo 1 outdated)]}" > "$W/mo.json"; print x > "$W/bearer"; : > "$W/fk/log"
out=$(env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/mo.json BUILDER_API=http://queue.invalid/q BUILDER_CACHE=file://$W/cache \
  BUILDER_FLAKE="git+file://$R5?ref=main" BUILDER_LOAD_MAX=1000 BUILDER_RECIPES=file://$W/mo.tsv BUILDER_STATE=$W/st5t ksh93 "$S" once 2>&1); c=$(<"$W/fk/log")
MH=$(nawk '/^NarHash:/ {print $2}' "$(hp "$MD")")
has "mo: rebuilding $MV\^debug" && has "mo: rebuilt $MD here, identical" && print -r -- "$c" | grep '/complete' | grep -q "\"nar_hash\":\"$MH\",\"store_path\":\"$MD\"" &&
  ok "a tick: the -debug row is rebuilt as drv^debug, identical, and the job completed with the debug out's NarHash" || no "tick 5b: $(print -r -- "$out" | grep ' mo')"
# --- 6. fleet2: a job lists outs from several commits; the builder rebuilds the first CANDIDATE (head, then origins newest first)
# whose out is served and whose dry run builds no non-FOD input here. Repo2: O adds rows, N adds more, head H moves on.
#   tw: O's out needs a dep nobody has, N's is clean -> N (origin/main tried O alone and declined: dixi gnupatch/libffi 2026-11-02)
#   tv: N's needs the dep, O's is clean -> O (the fallback goes both ways);  th: head evaluates O's served out -> head, first
#   tb: both need a dep -> declined with both reasons, nothing memo'd;  tg: an eval cached at N whose .drv a GC took -> re-evaluated
R2=$W/repo2; mkdir -p "$R2/docs/registry"; g2() { git -C "$R2" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
pf2() {	# pf2 <tw> <tv> <th> <tb> <tg>: each c<tag> (a clean build) or d<tag> (needs a per-run dep nobody has)
  typeset a n t s= i=0; set -A nm tw tv th tb tg
  for a; do n=${nm[i]} t=${a#?}; i=$((i + 1))
    if [[ $a == c* ]]; then s="$s $n = mk \"qb-$n-$t-${W##*/}\" \"echo $t > \$out\";"
    else s="$s $n = mk \"qb-$n-$t-${W##*/}\" \"cat \${mk \"qb-${n}dep-$t-${W##*/}\" \"echo dep > \$out\"} > \$out\";"; fi; done
  print -r -- "{ outputs = { self }: let mk = name: script: derivation { inherit name; system = \"x86_64-solaris\"; builder = \"/bin/sh\"; args = [ \"-c\" script ]; };
  in { packages.x86_64-solaris = {$s }; }; }" > "$R2/flake.nix"; g2 add -A; }
p2() { nix eval --raw "git+file://$R2?rev=$(git -C "$R2" rev-parse HEAD)#packages.x86_64-solaris.$1.outPath" 2> /dev/null; }
g2 init -b main; pf2 dO cO cO dO cO; g2 commit -m O; TO=$(p2 tw) VO=$(p2 tv) HO=$(p2 th) BO=$(p2 tb)
{ print -r -- "$H"; rec tw 1 y "$TO"; rec tv 1 y "$VO"; rec th 1 y "$HO"; rec tb 1 y "$BO"; } > "$R2/docs/registry/recipes.tsv"; g2 add -A; g2 commit -m rowsO; RO=$(git -C "$R2" rev-parse HEAD)
pf2 cN dN cN dN cN; g2 commit -m N; TN=$(p2 tw) VN=$(p2 tv) HN=$(p2 th) BN=$(p2 tb) GN=$(p2 tg)
{ rec tw 1 y "$TN"; rec tv 1 y "$VN"; rec th 1 y "$HN"; rec tb 1 y "$BN"; rec tg 1 y "$GN"; } >> "$R2/docs/registry/recipes.tsv"; g2 add -A; g2 commit -m rowsN; RN=$(git -C "$R2" rev-parse HEAD)
pf2 cH cH cO dH cH; g2 commit -m head; git -C "$R2" show "$RN:docs/registry/recipes.tsv" > "$W/served6.tsv"
nix build --no-link "git+file://$R2?rev=$RN#packages.x86_64-solaris."{tw,tg} "git+file://$R2?rev=$RO#packages.x86_64-solaris."{tv,th} >> "$W/fixture.log" 2>&1 &&
  nix copy --to "file://$W/cache" "$TN" "$GN" "$VO" "$HO" >> "$W/fixture.log" 2>&1 && [[ -n $TO && -n $TN && -n $VN && -n $BN && $TO != "$TN" && $HN != "$HO" ]] ||
  no "fixture 6: TO=$TO TN=$TN VN=$VN BN=$BN $(tail -2 "$W/fixture.log")"
for x in "$TO" "$VN" "$BO" "$BN"; do printf 'StorePath: %s\nNarHash: %s\n' "$x" "$GH" > "$(hp "$x")"; done	# served, as needs above
print "{\"rows\":[$(row tw 1 outdated),$(row tv 1 outdated),$(row th 1 outdated),$(row tb 1 outdated),$(row tg 1 outdated)]}" > "$W/six.json"
mkdir -p "$W/st6/eval"; print -r -- "$GN /nix/store/00000000000000000000000000000000-qb-tg-gone.drv^out" > "$W/st6/eval/$RN.x86_64-solaris.tg.outs"
six() { : > "$W/fk/log"; out=$(env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/six.json BUILDER_API=http://queue.invalid/q BUILDER_CACHE=file://$W/cache \
  BUILDER_FLAKE="git+file://$R2?ref=main" BUILDER_LOAD_MAX=1000 BUILDER_RECIPES=file://$W/served6.tsv BUILDER_STATE=$W/st6 ksh93 "${1:-$S}" once 2>&1); c=$(<"$W/fk/log"); }
six; print -r -- "$out" | sed 's/^/   6 /'
done6() { print -r -- "$c" | grep '/complete' | grep -q "\"status\":\"done\".*\"store_path\":\"$1\""; }
has "tw: candidate ${RN:0:12} .*qb-tw-N-" && has 'tw: rebuilt .*qb-tw-N-.* identical' && [[ $(nc tw) == 1 ]] && done6 "$TN" &&
  ok "two candidates, the older needs an unserved input: the newer ($RN) is rebuilt and claimed" || no "tw: $(print -r -- "$out" | grep ' tw')"
has "tv: candidate ${RO:0:12} .*qb-tv-O-.*skipped: the dry run would build 1 .*\[${RN:0:12}\]" && has 'tv: rebuilt .*qb-tv-O-.* identical' && [[ $(nc tv) == 1 ]] && done6 "$VO" &&
  ok "the newest candidate needs an unserved input: the older one is rebuilt, the skip logged" || no "tv: $(print -r -- "$out" | grep ' tv')"
# fleet9: th's newest row (N, unserved: nobody built it) waits; head's served O out (an older row) is not voted while it does
has "decline th: .*qb-th-N-.* is not served \(a first build .*\[${RN:0:12}\]: the job waits for it \(no vote on an older row\)" && [[ $(nc th) == 0 ]] && ! done6 "$HO" &&
  ok "NEG th: the newest row's out (N) is unserved and this host may not publish: declined, waits; head's older served out is never voted (fleet9)" || no "th: $(print -r -- "$out" | grep ' th')"
cm6() { print -r -- "$c" | grep '/complete' | grep "\"store_path\":\"$1\"" | grep -q "\"commit\":\"$2\""; }
cm6 "$TN" "$RN" && cm6 "$VO" "$RO" && ok "completions carry commit: the candidate's evaluated rev (tw: $RN; tv: $RO)" || no "commit: $(print -r -- "$c" | grep complete)"
has "decline tb: the dry run would build 1 .*\[${RN:0:12}\]; the dry run would build 1 .*\[${RO:0:12}\]" && [[ $(nc tb) == 0 ]] &&
  ! ls "$W/st6/tried" 2> /dev/null | egrep -q 'qb-(tb|tw-O|tv-N)-' && ok "NEG every candidate needs an unserved input: declined with each reason, no claim, no candidate memo'd" ||
  no "tb: $(print -r -- "$out" | grep ' tb') $(ls "$W/st6/tried" 2>&1)"
has 'tg: rebuilt .*qb-tg-N-.* identical' && [[ $(nc tg) == 1 ]] && ! grep -q 00000000000000000000000000000000 "$W/st6/eval/$RN.x86_64-solaris.tg.outs" &&
  ok "an eval cache hit whose .drv was GC'd is re-evaluated, not declined 'cannot root' (dixi nss, solnix-cputemp 2026-11-02)" || no "tg: $(print -r -- "$out" | grep ' tg')"
# --- 7. fleet3: first publish of a served row's unserved out with this host's own key (BUILDER_PUBLISH). The fixture cache
# is a python http.server over a file:// cache signed with a test key (it stands in for cache.solnix.io + 8UNr); the
# submitter hook runs the REAL cache-submit.py planner pointed at that cache (stage, pathinfo, stamp, drv-gate --leaf, refs),
# then answers as the server would, by name: promoted (it publishes + signs), proposed, rejected, 429, a forged signature.
# pre-submit-check.sh --leaf runs for real (GATE_CACHE = the fixture cache). Nothing here talks to builders.solnix.io.
GP=${GATE_PYTHON:-/nix/store/nwmx779ahmnyl692n6ibdlhifwaa8dwm-python3-3.13.9/bin/python3}
GG=${GATE_GREP_DIR:-/nix/store/hd2f25vypgb47i0p88m2k5v38c4j4bxw-gnugrep-3.11/bin}
OS=${OPENSSL_BIN:-/nix/store/gppisr3kxnrnnw73vw1pi49b9m2x8w7z-openssl-3.4.0/bin}
for x in "${GP%/bin/*}" "${GG%/bin}" "${OS%/bin}"; do [[ -e $x ]] || nix-store -r "$x" > /dev/null 2>&1; done
G=$(cd "$(dirname "$0")/.." && pwd); mkdir -p "$W/gates/scripts" "$W/gates/pkgs/illumos" "$W/hc" "$W/fkst" "$W/vp"
for f in cache-submit.py pre-submit-check.sh drv-gate.sh publish-gate.sh gate-checks.py not-for-cache.tsv gate2-exemptions.tsv; do cp "$G/scripts/$f" "$W/gates/scripts/"; done
cp "$G/pkgs/illumos/bootstrap-exempt.tsv" "$W/gates/pkgs/illumos/"
nix key generate-secret --key-name qb-test-1 > "$W/sk"; nix key convert-secret-to-public < "$W/sk" > "$W/pk"
nix key generate-secret --key-name qb-test-1 > "$W/sk2"	# the same key name, another key: a forged signature
ssh-keygen -q -t ed25519 -N '' -C qb-host -f "$W/hostkey" < /dev/null	# the host's builder key (0600)
print 'StoreDir: /nix/store' > "$W/hc/nix-cache-info"
PORT=$(( 20000 + RANDOM % 20000 )); HC=http://127.0.0.1:$PORT
"$GP" -m http.server --bind 127.0.0.1 "$PORT" --directory "$W/hc" > "$W/http.log" 2>&1 & HP=$!
trap 'kill $HP 2> /dev/null; find "$W" -depth -delete' EXIT
i=0; while (( (i += 1) < 30 )) && ! curl -sf -o /dev/null "$HC/nix-cache-info"; do sleep 1; done
# the fixture planner: cache-submit.py with the fixture cache, recipes and key in place of cache.solnix.io's (never --submit)
sed -e "s|^CACHE = .*|CACHE = \"$HC\"|" -e "s|^RECIPES = .*|RECIPES = \"$W/p.tsv\"|" -e "s|^KEY8UNR = .*|KEY8UNR = \"$(<"$W/pk")\"|" \
  -e 's|^API = .*|API = "http://127.0.0.1:9"|' "$W/gates/scripts/cache-submit.py" > "$W/gates/scripts/cs-fixture.py"
# a store copy that fails nix-store --verify-path (pubcorrupt): a wrapper, since a real one would need root to damage
{ print '#!/bin/sh'; print 'case "$1 $2" in "--verify-path "*pubcorrupt*) echo "path $2 was modified! expected hash sha256:0, got sha256:1" >&2; exit 1;; esac'
  print "exec $(whence -p nix-store) \"\$@\""; } > "$W/vp/nix-store"; chmod +x "$W/vp/nix-store"
mkdir -p "$W/pflake"; cat > "$W/pflake/flake.nix" <<PF
{ outputs = { self }: let
    mk = name: script: derivation { inherit name; system = "x86_64-solaris"; builder = "/usr/bin/bash"; args = [ "-c" script ]; };
    t = n: mk "qb-\${n}-${W##*/}" "echo building \${n}; echo \${n}-${W##*/} > \$out";
    dep = t "pubdep";
  in { packages.x86_64-solaris = {
    pubok = t "pubok"; pubok2 = t "pubok2"; pubok3 = t "pubok3"; pubprop = t "pubprop"; pubrej = t "pubrej"; pub429 = t "pub429";
    pubforge = t "pubforge"; pubcorrupt = t "pubcorrupt"; pubx = t "pubx"; pubmut = t "pubmut"; pubdep = dep;
    pubevm = t "pubevm"; pub403 = t "pub403";
    # the seed instance's shape (bootstrap-exempt.tsv marker seed: a seed tool's name, btPath "", a host PATH): exempt in the drv gate
    pubseed = derivation { name = "gzip-1.13"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; btPath = "";
      PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin"; args = [ "-c" "echo building; echo seed-${W##*/} > \$out" ]; };
    pubneeds = mk "qb-pubneeds-${W##*/}" "echo building; echo \${dep} > \$out";
    pubflaky = mk "qb-pubflaky-${W##*/}" "echo Compiling thiserror; echo \$RANDOM\$\$ > \$out";
    # the pre-wave6 legacy env PATH without the builder's PATH= first statement: drv-gate --leaf FAILs A1 (no ALLOW)
    pubgate = derivation { name = "qb-pubgate-${W##*/}"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
      PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin"; args = [ "-c" "echo building; echo g > \$out" ]; };
  }; }; }
PF
# the submitter hook (python: argument lists): the REAL planner (cs-fixture.py, dry), then the server's answer by out name
{ print "#!$GP"; cat <<'PY'
import os, sys, subprocess, shutil, tempfile
W, a = os.environ["FKW"], sys.argv[1:]
opt = lambda n: a[a.index(n) + 1] if n in a else next((x.split("=", 1)[1] for x in a if x.startswith(n + "=")), None)
b, sid, sub = opt("--builder"), opt("--status"), "--submit" in a
paths = open(opt("--paths")).read().split() if opt("--paths") else []
log = open(W + "/fk/sublog", "a")
log.write(f"CALL builder={b} key={opt('--key')} submit={int(sub)} status={sid} paths={' '.join(paths)}\n"); log.flush()
def promote(stage, p, key):
    h = os.path.basename(p)[:32]; os.makedirs(W + "/hc/nar", exist_ok=True)
    ni = open(f"{stage}/{h}.narinfo").read(); url = [l[5:] for l in ni.splitlines() if l.startswith("URL: ")][0]
    shutil.copy(f"{stage}/{url}", f"{W}/hc/{url}"); open(f"{W}/hc/{h}.narinfo", "w").write(ni)
    env = dict(os.environ, XDG_CACHE_HOME=tempfile.mkdtemp(dir=W + "/fkst"))
    subprocess.run(["nix", "store", "sign", "--store", "file://" + W + "/hc", "--key-file", key, p], env=env, check=True, capture_output=True)
import time
pl = [a[i + 1] for i, x in enumerate(a[:-1]) if x == "--poll"]; poll = float(pl[-1]) if pl else 600  # the last --poll wins (argparse)
def spw(f, p, t0, unknown):  # subpoll: poll_status's loop (a 1 s step for its 15 s): finalizing until FKVAL s after /begin, then promoted
    c0 = time.time(); dl = c0 + poll
    while True:
        r = "promoted" if time.time() - t0 >= float(os.environ.get("FKVAL") or 0) else None
        if r and not os.path.exists(f + ".done"):
            promote(f + ".stage", p, W + "/sk"); open(f + ".done", "w").close()
        print(f"  status: {r or 'finalizing'}")
        if r or time.time() >= dl:
            r = r or unknown + "-timeout"
            log.write(f"SPEND {os.path.basename(f)} {r} {time.time() - c0:.1f}\n"); log.flush(); return r
        time.sleep(1)
if sid and open(f"{W}/fkst/{sid}").read().startswith("sp "):
    f = f"{W}/fkst/{sid}"; _, p, t0 = open(f).read().split(); log.write(f"SPSTATUS {sid} poll={poll:g}\n"); log.flush()
    r = spw(f, p, float(t0), "unknown"); print(f"STATUS {sid}\n  result: {r}"); sys.exit(0)
if sid:
    f = f"{W}/fkst/{sid}"; st, p = open(f).read().split()
    if st == "proposed" and os.path.exists(W + "/fk/approve"):
        promote(f + ".stage", p, W + "/sk"); st = "promoted"; open(f, "w").write(f"{st} {p}\n")
    print(f"STATUS {sid}\n  status: {st}\n  result: {st}"); sys.exit(0)
r = subprocess.run([os.environ["FKGP"], W + "/gates/scripts/cs-fixture.py"] + [x for x in a if x != "--submit"], capture_output=True, text=True)
print(r.stdout + r.stderr, end="")
p = paths[0] if paths else ""
if not sub or not any(l.split()[:2] == ["READY", p] for l in r.stdout.splitlines()):
    sys.exit(0)
log.write(f"BEGIN {p} builder={b}\n"); log.flush()
nm = os.path.basename(p)[33:].split("-"); n = nm[1]; sid = "-".join(["sid", n] + nm[3:]); stage = opt("--cache-dir")  # sid-mprop-lib: one per output
if n == "pub403" and not os.path.exists(os.environ.get("BUILDER_STATE", "") + "/egress"):  # bld2: 403 until this state dir registered egress
    print('  begin: HTTP 403 {"error":"request from an address not registered for this builder"}\n  result: begin-failed'); sys.exit(0)
if n == "pub429":
    print('  begin: HTTP 429 {"error":"proposal backlog","proposed_bytes":2202009600,"cap":2147483648}\n  result: backoff 900'); sys.exit(0)
print(f"  submission {sid} staging http://staging.invalid")
for l in r.stdout.splitlines():
    if l.startswith("  begin body "): log.write("BODY " + l[13:] + "\n"); log.flush()
if n.startswith("sp"):
    t0 = time.time(); shutil.copytree(stage, f"{W}/fkst/{sid}.stage"); open(f"{W}/fkst/{sid}", "w").write(f"sp {p} {t0}\n")
    log.write(f"SPBEGIN {sid} poll={poll:g}\n"); log.flush(); print(f"  result: {spw(f'{W}/fkst/{sid}', p, t0, 'finalized')}"); sys.exit(0)
if "--eval" in a:
    shutil.copytree(stage, f"{W}/fkst/{sid}.stage"); open(f"{W}/fkst/{sid}", "w").write(f"proposed {p}\n")
    print("  status: proposed\n  result: proposed"); sys.exit(0)
if n == "pubrej":
    print("  status: rejected content gate REJECTED: FAIL build-host: /x: contains 'ip-10-0-1-23.ec2.internal'\n  result: rejected"); sys.exit(0)
if n == "pubprop" or (n == "mprop" and p.endswith("-lib")):
    shutil.copytree(stage, f"{W}/fkst/{sid}.stage"); open(f"{W}/fkst/{sid}", "w").write(f"proposed {p}\n")
    print("  status: proposed\n  result: proposed"); sys.exit(0)
if n in ("dzd", "dze"):  # fleet9's lock test: the first submission of a reference is slow, so a second job of the tick meets it
    import time; time.sleep(float(os.environ.get("FKSLOWSUB") or 0))
promote(stage, p, W + ("/sk2" if n == "pubforge" else "/sk"))  # pubforge: signed by another key under the same name
print("  status: promoted\n  result: promoted")
PY
} > "$W/fk/submit"; chmod +x "$W/fk/submit"
PF=path:$W/pflake; po7() { jq -r --arg a "$1" '.[$a]' "$W/pouts.json"; }
nix eval --json "$PF#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath)' > "$W/pouts.json" 2> "$W/peval.err" &&
  nix build --no-link "$PF#packages.x86_64-solaris.pubdep" >> "$W/fixture.log" 2>&1 || { no "fixture 7: $(tail -3 "$W/peval.err" "$W/fixture.log")"; }
P7="pubok pubok2 pubok3 pubprop pubrej pub429 pubforge pubcorrupt pubneeds pubflaky pubgate pubmut pubevm pub403"	# pubdep: no row (fleet9's deps first would publish a rowed one)
{ print -r -- "$H"; for a in $P7; do rec $a 1 y "$(po7 $a)"; done; } > "$W/p.tsv"	# pubx: no row (an unrowed out)
mkdir -p "$W/hc/registry"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"	# pre-submit-check.sh reads $GATE_CACHE/registry/recipes.tsv
r7() { typeset s= a; for a; do s="$s${s:+,}$(row $a 1 outdated)"; done; print "{\"rows\":[$s]}"; }
# tk7 [VAR=value...]: one tick, publish on, against the fake queue, the fixture cache (http) and the fixture key
tk7() { : > "$W/fk/log"; : > "$W/fk/sublog"; out=$(env BUILDER_PATH="$W/vp:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/p7.json FKW=$W FKGP=$GP \
  BUILDER_API=http://queue.invalid/q BUILDER_RECIPES=$HC/registry/recipes.tsv BUILDER_CACHE=$HC BUILDER_CACHE_KEY="$(<"$W/pk")" BUILDER_FLAKE=$PF BUILDER_LOAD_MAX=1000 \
  BUILDER_PUBLISH=1 BUILDER_PUBLISH_KEY=$W/hostkey BUILDER_AGENT=qbhost BUILDER_GATES=$W/gates BUILDER_PYTHON=$GP BUILDER_SUBMIT=$W/fk/submit \
  GATE_PYTHON=$GP GATE_GREP_DIR=$GG GATE_CACHE=$HC GATE_RECIPES= BUILDER_VERIFY_WAIT=1 BUILDER_PUBLISH_POLL=5 BUILDER_STATE=$W/st7 "$@" ksh93 "$S" once 2>&1)
  c=$(<"$W/fk/log"); sl=$(<"$W/fk/sublog"); }
begun() { print -r -- "$sl" | grep -c "^BEGIN .*qb-$1-"; }
PATH=$OS:$PATH; export PATH
# serial (BUILDER_JOBS 1), pub429 last: its back-off stops every LATER new submission (tick C checks that)
r7 pubok pubok2 pubprop pubrej pubforge pubcorrupt pubneeds pubflaky pubgate pub429 > "$W/p7.json"
print x > "$W/bearer"; tk7; print -r -- "$out" | sed 's/^/   7 /'; print -r -- "$sl" | sed 's/^/   s /'
sv7() { curl -sf "$HC/$(print -r -- "${1#/nix/store/}" | cut -c1-32).narinfo" | nawk '/^NarHash:/ {print $2}'; }
cl7() { print -r -- "$c" | grep '/claim ' | grep -c "\"pnames\":\[\"$1\"\]"; }
for a in pubok pubok2; do
  [[ $(begun $a) == 1 ]] && has "$a: published .*qb-$a-.*an 8UNr-only client verified it" && [[ $(cl7 $a) == 1 && -n $(sv7 "$(po7 $a)") ]] &&
    print -r -- "$c" | grep '/complete' | grep -q "\"status\":\"done\",\"version\":\"1\",\"nar_hash\":\"$(sv7 "$(po7 $a)")\",\"store_path\":\"$(po7 $a)\"" &&
    ok "$a: a served row's unserved out: built, pre-submit --leaf, submitted once, promoted, client-verified, claimed + completed done" || no "$a: $(print -r -- "$out" | grep " $a")"
done
print -r -- "$sl" | grep '^CALL' | grep -v "builder=qbhost key=$W/hostkey " | grep -q . && no "a submission without the host's own id and key" ||
  ok "every submission carries the host's builder id and key (never site-team)"
print -r -- "$c" | grep '/complete' | grep -q '"commit"' && no "commit sent for a path: flake (no git rev)" || ok "no commit in the body when the evaluated flake has no git rev"
[[ $(begun pubprop) == 1 && -s $W/st7/pub/$(basename "$(po7 pubprop)") && $(cl7 pubprop) == 0 ]] && has 'pubprop: .* is proposed .*waiting for review' &&
  ok "tier 1: proposed -> waits (marker kept), no claim, not a failure" || no "pubprop: $(print -r -- "$out" | grep pubprop)"
m7() { ls "$W/st7/tried/" 2> /dev/null | grep -c "qb-$1-.*\.drv\^out\.pub$"; }
[[ $(begun pubrej) == 1 && $(m7 pubrej) == 1 && $(cl7 pubrej) == 0 ]] && has 'decline pubrej: rejected \(sid-pubrej\)' &&
  ok "rejected: memo'd with the reason, no claim" || no "pubrej: $(print -r -- "$out" | grep pubrej)"
[[ $(begun pub429) == 1 && $(cl7 pub429) == 0 && -s $W/st7/pub/backoff && $(m7 pub429) == 0 ]] && (( $(<"$W/st7/pub/backoff") > $(printf '%(%s)T' now) + 800 )) &&
  has 'pub429: /begin answered 429: backing off 900 s' && ok "429 + Retry-After: backs off 900 s, not memo'd, no claim" || no "pub429: $(print -r -- "$out" | grep pub429)"
[[ $(begun pubforge) == 1 && $(cl7 pubforge) == 0 ]] && has 'decline .*qb-pubforge-.*: the client check failed' &&
  ok "NEG promoted but signed by another key: the 8UNr-style client check fails, no claim" || no "pubforge: $(print -r -- "$out" | grep pubforge)"
[[ $(print -r -- "$sl" | grep -c 'qb-pubflaky-') == 0 && $(m7 pubflaky) == 1 && $(cl7 pubflaky) == 0 ]] && has 'decline pubflaky: pre-submit-check.sh --leaf .* rc=1 \(check' &&
  grep -q '^  check: FAIL (error: derivation .*may not be deterministic' "$W/st7/tried/"*qb-pubflaky-*.presubmit &&
  ok "NEG --check DIFFERS (nondeterministic): never submitted, memo'd" || no "pubflaky: $(print -r -- "$out" | grep pubflaky)"
[[ $(print -r -- "$sl" | grep -c 'qb-pubgate-') == 0 && $(m7 pubgate) == 1 ]] && has 'decline pubgate: pre-submit-check.sh --leaf .* rc=1 \(drv' &&
  grep -q 'FAIL A1-path' "$W/st7/tried/"*qb-pubgate-*.presubmit && ok "NEG drv-gate --leaf FAILs (host env PATH): never submitted" || no "pubgate: $(print -r -- "$out" | grep pubgate)"
[[ $(print -r -- "$sl" | grep -c 'qb-pubcorrupt-') == 0 && $(m7 pubcorrupt) == 1 ]] && has 'decline pubcorrupt: nix-store --verify-path .* failed' &&
  ok "NEG this store's copy fails --verify-path: never submitted" || no "pubcorrupt: $(print -r -- "$out" | grep pubcorrupt)"
[[ $(print -r -- "$sl" | grep -c 'qb-pubneeds-') == 0 && $(m7 pubneeds) == 0 && $(cl7 pubneeds) == 0 ]] && has "pubneeds: .* waits for its references to be served first: .*qb-pubdep-" &&
  ! has 'deps first: first-publishing its reference .*qb-pubdep-' && ok "NEG deps first: a reference not served (and no served row names it) -> waits, not submitted, not memo'd" || no "pubneeds: $(print -r -- "$out" | grep pubneeds)"
# tick B: the dep is served now (published from elsewhere), the proposal approved: pubneeds publishes, pubprop is polled (not
# resubmitted) and claimed; a published out is not rebuilt or submitted again (its rebuild memo is ok); refused ones stay refused
mkdir -p "$W/hc/nar"; nix copy --to "file://$W/hc" "$(po7 pubdep)" >> "$W/fixture.log" 2>&1 &&
  ( export XDG_CACHE_HOME=$W/fkst/x; nix store sign --store "file://$W/hc" --key-file "$W/sk" "$(po7 pubdep)" ) >> "$W/fixture.log" 2>&1
# (tick A's 429 back-off is parked for this tick, so new submissions may start; tick C puts it back and checks it)
mv "$W/st7/pub/backoff" "$W/backoff.A"; : > "$W/fk/approve"; r7 pubok pubprop pubrej pubneeds pubflaky > "$W/p7.json"; tk7; print -r -- "$out" | sed 's/^/   B /'
mv "$W/backoff.A" "$W/st7/pub/backoff"
[[ $(begun pubneeds) == 1 && $(cl7 pubneeds) == 1 ]] && has 'pubneeds: published' && ok "deps first: once its reference is served, the next tick publishes it" || no "pubneeds B: $(print -r -- "$out" | grep pubneeds)"
[[ $(begun pubprop) == 0 && $(print -r -- "$sl" | grep -c 'status=sid-pubprop') == 1 && $(cl7 pubprop) == 1 && ! -e $W/st7/pub/$(basename "$(po7 pubprop)") ]] &&
  has 'pubprop: published .*sid-pubprop' && ok "an approved proposal: polled by id on the next tick (never resubmitted), then verified and claimed" || no "pubprop B: $(print -r -- "$out" | grep pubprop) $sl"
[[ $(print -r -- "$sl" | grep -c 'qb-pubok-') == 0 && $(cl7 pubok) == 1 ]] && has 'pubok: rebuilt and matched on an earlier tick' &&
  ok "published on an earlier tick: now served, so the verification path claims it again without a third build or a submission" || no "pubok B: $(print -r -- "$out" | grep ' pubok')"
[[ $(print -r -- "$sl" | grep -c 'qb-pub\(rej\|flaky\)-') == 0 ]] && has 'held pubrej: newest .*qb-pubrej-.* refused here \(rejected' &&
  ok "refused outs (rejected, --check differs) are not built or submitted again" || no "refused B: $(print -r -- "$out" | grep -E 'pubrej|pubflaky')"
# tick C: inside the 429 back-off no new submission starts; after it (backoff file in the past) pub429 is submitted again
r7 pubok3 pub429 > "$W/p7.json"; tk7
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 ]] && has 'new submissions back off for' && ok "inside the Retry-After window: no /begin at all" || no "429 window: $out"
print 1 > "$W/st7/pub/backoff"; tk7
[[ $(begun pub429) == 1 && $(begun pubok3) == 1 ]] && has 'pubok3: published' && ok "after the back-off: submissions resume (pub429 again: 429, pubok3 published)" || no "429 after: $(print -r -- "$out" | grep -E 'pub429|pubok3')"
# NEG controls on fresh outs (pubmut: a served row, unserved, clean): none of these may reach /begin
r7 pubmut > "$W/p7.json"
tk7 BUILDER_PUBLISH_ID=site-team BUILDER_STATE=$W/st7s
[[ -z $sl && $(cl7 pubmut) == 0 ]] && has 'decline pubmut: .* is not served' && ok "NEG builder id site-team: never submits from a host" || no "site-team: $out $sl"
tk7 BUILDER_PUBLISH=0 BUILDER_STATE=$W/st7z
[[ -z $sl && $(cl7 pubmut) == 0 ]] && has 'decline pubmut: .* is not served \(a first build' && ok "NEG BUILDER_PUBLISH=0 (the default): declines as before, nothing submitted" || no "publish 0: $out $sl"
tk7 BUILDER_PUBLISH_KEY=$W/nokey BUILDER_STATE=$W/st7k
[[ -z $sl ]] && has 'decline pubmut: .* is not served' && ok "NEG no readable host key: declines, nothing submitted" || no "no key: $out $sl"
if [[ -n ${OLD_BUILDER:-} ]]; then S0=$S S=$OLD_BUILDER; tk7 BUILDER_STATE=$W/st7o; S=$S0
  [[ -z $sl && $(cl7 pubmut) == 0 ]] && has 'decline pubmut: .* is not served' && ok "NEG origin/main's builder ($OLD_BUILDER) never submits, whatever BUILDER_PUBLISH says" || no "old builder: $out $sl"
else print "SKIP origin/main negative control: OLD_BUILDER unset (not counted as a pass)"; fi
# a mutant that skips pre-submit-check.sh: cache-submit.py's stamp interlock refuses it (NO-STAMP), no /begin
sed 's|bash "$BUILDER_GATES/scripts/pre-submit-check.sh" $fa "$2"|print -r -- "PASS $2 (mutant: no checks)"|' "$S" > "$W/mut.sh"; S0=$S S=$W/mut.sh; tk7 BUILDER_STATE=$W/st7m; S=$S0
! cmp -s "$S" "$W/mut.sh" && [[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(cl7 pubmut) == 0 ]] && has "pubmut: submission .*ended 'plan NO-STAMP'" &&
  ok "NEG a builder that skips pre-submit-check: the planner says NO-STAMP, nothing begun" || no "mutant: $(print -r -- "$out" | grep pubmut) $sl"
# BUILDER_PUBLISH=dry, no bearer: every gate and the real planner (READY), never /begin, never a claim
rm -f "$W/bearer"; tk7 BUILDER_PUBLISH=dry BUILDER_STATE=$W/st7d
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && print -r -- "$sl" | grep -q '^CALL .*submit=0' && has 'dry run: would submit .*qb-pubmut-' &&
  grep -q "^READY  *$(po7 pubmut)" "$W/st7d/tried/"*qb-pubmut-*.submit && ok "BUILDER_PUBLISH=dry: built, gated, planned READY by cache-submit.py, never begun or claimed" || no "dry: $(print -r -- "$out" | grep pubmut)"
# an out no served row names (pubx), proved by hand: refused before any build
out=$(env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC BUILDER_RECIPES=$HC/registry/recipes.tsv BUILDER_CACHE=$HC BUILDER_FLAKE=$PF BUILDER_PUBLISH=dry BUILDER_PUBLISH_KEY=$W/hostkey \
  BUILDER_GATES=$W/gates BUILDER_PYTHON=$GP BUILDER_SUBMIT=$W/fk/submit FKW=$W FKGP=$GP BUILDER_STATE=$W/st7x ksh93 "$S" ready pubx "$(po7 pubx)" 2>&1)
has 'decline pubx: .* is not an out of the served recipes.tsv' && [[ ! -e $(po7 pubx) ]] && ok "NEG an out with no served row: never built or submitted" || no "pubx: $out"
# --- 7b. bld2. (1) infra's "eval input not published" refusal judges the eval path's walk, not the out: a memo of it on an out
# a served row names ends at once (dixa, 2026-11-16: 6 A18 attrs held a day after their rows were served), as it does when the
# input it names is served (refused() alone, below); any other reason stands. (2) /begin 403 "address not registered" (infra's
# Traefik edge, 11-16 19:57Z: lixu 403'd until a restart registered egress): egress registered in-loop, submitted once more.
print x > "$W/bearer"
ev7() { typeset d; d=$(nix eval --raw "$PF#packages.x86_64-solaris.$1.drvPath" 2> /dev/null); mkdir -p "$2/tried"
  print -r -- "rejected (sid-x): rejected eval input not published (deps first on the drv graph): /nix/store/0wzayjdsylyr8z34855la1ckilqsyhaz-tcl-8.6.16" > "$2/tried/${d##*/}^out.pub"; }
r7 pubevm > "$W/p7.json"
if [[ -n ${BLD2_BUILDER:-} ]]; then ev7 pubevm "$W/st7eo"; S0=$S S=$BLD2_BUILDER; tk7 BUILDER_STATE=$W/st7eo; S=$S0
  [[ $(begun pubevm) == 0 && $(cl7 pubevm) == 0 ]] && has 'held pubevm: newest .*qb-pubevm-.* refused here \(rejected .*eval input not published' &&
    ok "NEG origin/main's builder ($BLD2_BUILDER): the eval refusal holds the rowed out (stamped: a day), nothing submitted" || no "BLD2 7e: $(print -r -- "$out" | grep ' pubevm')"
else print "SKIP origin/main eval-memo negative control: BLD2_BUILDER unset (not counted as a pass)"; fi
ev7 pubevm "$W/st7e"; tk7 BUILDER_STATE=$W/st7e; print -r -- "$out" | grep -E ' pubevm|pubevm-.*: its' | sed 's/^/   7e /'
[[ $(begun pubevm) == 1 && $(cl7 pubevm) == 1 ]] && has 'pubevm: published' && has 'qb-pubevm-.*: its eval refusal \(rejected .*\) no longer stands: a served row names it: retried' &&
  ls "$W/st7e/tried/" | grep -q 'qb-pubevm-.*\.pub\.expired$' &&
  ok "an \"eval input not published\" memo on an out a served row names: dropped at once (.pub.expired), built, published, claimed" || no "7e: $(print -r -- "$out" | grep -E ' pubevm|pubevm-.*: its')"
# refused() alone: rowed/served stubbed (names ending -rowed / -srv). The input served now ends it; unserved, or another reason, stands.
rf7() { ( eval "$(sed -n '/^refused() {/,/^}/p' "$1")"; log() { print -r -- "$*"; }; rowsha() { print r; }
  rowed() { [[ $1 == *-rowed ]]; }; served() { [[ $1 == *-srv ]]; }; rm -f "$W/rf.pub.row" "$W/rf.pub.expired"; print -r -- "$3" > "$W/rf.pub"
  refused "$W/rf" "/nix/store/$2" > /dev/null 2>&1; r=$?; print "rc=$r$([[ -e $W/rf.pub.expired ]] && print ' dropped')" ) }
E7="rejected (s): rejected eval input not published (deps first on the drv graph): /nix/store/"
x=$(rf7 "$S" a-ev "${E7}d-srv"; rf7 "$S" a-ev "${E7}d-unpub"; rf7 "$S" a-rowed "rejected (s): content gate REJECTED: FAIL build-host"; rf7 "$S" a-rowed "${E7}d-unpub")
[[ $(print -r -- $x) == "rc=1 dropped rc=0 rc=0 rc=1 dropped" ]] &&
  ok "refused(): an eval refusal ends when its input is served or a row names the out; unserved and unrowed, or another reason, it stands" || no "rf7: $x"
if [[ -n ${BLD2_BUILDER:-} ]]; then x=$(rf7 "$BLD2_BUILDER" a-ev "${E7}d-srv"); [[ $x == rc=0 ]] && ok "NEG origin/main's refused(): the eval refusal stands, its input served" || no "BLD2 rf7: $x"
else print "SKIP origin/main refused() negative control: BLD2_BUILDER unset (not counted as a pass)"; fi
# (2) pub403: the fake site answers /begin 403 "address not registered" until this state dir registered egress (fake egress: 400
# seen 198.51.100.7, then 200)
r7 pub403 > "$W/p7.json"
t403() { find "$W/rq403" -depth -delete 2> /dev/null; mkdir -p "$W/rq403"; tk7 BUILDER_EGRESS=1 BUILDER_EGRESS_WAIT=1 FKREQ=$W/rq403 "$@"; }
eg403() { cat "$W/rq403"/*/url 2> /dev/null | grep -c '/builder/egress$'; }
if [[ -n ${BLD2_BUILDER:-} ]]; then S0=$S S=$BLD2_BUILDER; t403 BUILDER_STATE=$W/st7ro; S=$S0
  [[ $(begun pub403) == 1 && $(eg403) == 0 && $(cl7 pub403) == 0 ]] && has "pub403: submission of .* ended 'begin-failed'" &&
    ok "NEG origin/main's builder: the 403 ends the submission (begin-failed), no egress until the 6 h timer or a restart" || no "BLD2 403: $(print -r -- "$out" | grep ' pub403')"
else print "SKIP origin/main 403 negative control: BLD2_BUILDER unset (not counted as a pass)"; fi
t403 BUILDER_EGRESS=0 BUILDER_STATE=$W/st7r0
[[ $(begun pub403) == 1 && $(eg403) == 0 && $(cl7 pub403) == 0 ]] && ! has 'registering egress' &&
  ok "NEG BUILDER_EGRESS=0 (not an identified builder): a 403 is not retried, nothing registered" || no "403 egress off: $(print -r -- "$out" | grep ' pub403')"
t403 FKE500=1 BUILDER_EGRESS_TRIES=1 BUILDER_STATE=$W/st7r5
[[ $(begun pub403) == 2 && $(cl7 pub403) == 0 && $(eg403) == 1 ]] && has 'pub403: /begin answered 403 \(address not registered\)' &&
  ok "the registration fails (500): submitted once more only (2 /begin), not published, no loop" || no "403 egress 500: $(begun pub403) $(eg403) $(print -r -- "$out" | grep ' pub403')"
t403 BUILDER_STATE=$W/st7r; print -r -- "$out" | grep -E ' pub403|egress' | sed 's/^/   7r /'
[[ $(begun pub403) == 2 && $(eg403) == 2 && $(cl7 pub403) == 1 ]] && has 'pub403: /begin answered 403 \(address not registered\): registering egress' &&
  has 'egress: qbhost 198.51.100.7 -> 200' && has 'pub403: published' &&
  ok "/begin 403 address not registered: egress registered in-loop (400 seen -> 200), submitted once more, published, claimed" || no "403: $(begun pub403) $(eg403) $(print -r -- "$out" | grep -E ' pub403|egress')"
rm -f "$W/bearer"
# --- 7c. seed1: the seed path is never published from a builder, though a served row names its unserved out.
print x > "$W/bearer"; rec pubseed 1 y "$(po7 pubseed)" >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"; r7 pubseed > "$W/p7.json"
bs7() { print -r -- "$sl" | grep -c '^BEGIN .*-gzip-1\.13 '; }
tk7 BUILDER_STATE=$W/st7s; print -r -- "$out" | grep ' pubseed' | sed 's/^/   7c /'
[[ $(bs7) == 0 && $(cl7 pubseed) == 0 && ! -e $(po7 pubseed) ]] && has 'decline pubseed: .*-gzip-1\.13\.drv is exempt in the drv gate \(the seed path\)' &&
  ls "$W/st7s/tried/" | grep -q 'gzip-1\.13\.drv\^out\.pub$' &&
  ok "the seed path (a drv the gate calls exempt itself), a served row's unserved out: declined before the build, memo'd, never submitted" ||
  no "7c pubseed: $(print -r -- "$out" | grep ' pubseed') $(print -r -- "$sl" | grep BEGIN)"
if [[ -n ${SEED_BUILDER:-} ]]; then S0=$S S=$SEED_BUILDER; tk7 BUILDER_STATE=$W/st7so; S=$S0
  [[ $(bs7) == 1 ]] && ok "NEG origin/main's builder ($SEED_BUILDER) submits the seed path's out" || no "SEED_BUILDER 7c: $(print -r -- "$out" | grep ' pubseed')"
else print "SKIP origin/main seed-path negative control: SEED_BUILDER unset (not counted as a pass)"; fi
# --- 8. fleet4: eval-anchored jobs (BUILDER_EVAL). Repo3: main M1 -> M2 (evok moves); 26.11 = M1 + K (adds ev2611, with no
# pname/version attrs: parseDrvName); wave5 = M1 + W5 (adds evoff: on no allowed branch); wave6 = M1 + W6 (adds evw6: allowed
# only when listed). No out has a row or is served.
rm -f "$W/fk/approve"; R3=$W/repo3; mkdir -p "$R3"; g3() { git -C "$R3" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
cat > "$W/f8.tmpl" <<'F8'
{ outputs = { self }: let
    e = n: p: v: s: x: derivation ({ name = "qb-${n}-@TAG@"; pname = p; version = v; system = "x86_64-solaris";
      builder = "/usr/bin/bash"; args = [ "-c" "echo building ${n}; ${s}" ]; } // x);
    evindep = e "evindep" "evindep" "1" "echo dep > $out" { };
    # a host-PATH input (the legacy env PATH): --closure judges it, served or not
    evclodep = e "evclodep" "evclodep" "1" "echo dep > $out" { PATH = "/usr/gnu/bin:/usr/bin:/usr/sbin"; };
    two = n: derivation { name = "qb-${n}-@TAG@"; pname = n; version = "1"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; outputs = [ "out" "lib" ];
      args = [ "-c" "echo building; /usr/bin/sleep 6; echo o > $out; echo l > $lib" ]; };	# one drv, two outputs; lib-first as its own attr
    lib1 = d: d // { outputs = [ "lib" "out" ]; pname = d.pname + "l"; outPath = d.lib.outPath; };
  in { packages.x86_64-solaris = { inherit evindep; evdr = two "evdr"; evdrl = lib1 (two "evdr"); evdq = two "evdq"; evdql = lib1 (two "evdq");
    evok = e "evok" "evok" "1" "echo @EVOK@ > $out" { };
    evin = e "evin" "evin" "1" "read x < ${evindep}; echo $x > $out" { };	# builtins only: the builder has no PATH
    evclo = e "evclo" "evclo" "1" "read x < ${evclodep}; echo $x > $out" { };
    evver = e "evver" "evver" "1" "echo v > $out" { };
    gate = e "gate" "illumos-gate-proto" "0.65.0" "echo g > $out" { };
    "pkg-config" = e "pkgcfg" "pkgconf" "2.3.0" "echo p > $out" { };
    evvote = e "evvote" "evvote" "1" "echo evvote-@TAG@ > $out" { };
    evbump = e "evbump" "evbump" "@BV@" "echo bump@BV@ > $out" { };
    evnover = e "evnover" "evnover" "" "echo nover > $out" { };	# no version, as kernelNd
    evlog = e "evlog" "evlog" "1" "echo 'checking for working iconv... yes'; echo log > $out" { }; evloq = e "evloq" "evloq" "1" "" { args = [ "-c" "echo quiet > $out" ]; };
    evloc = e "evloc" "evloc" "1" "" { args = [ "-c" "echo quiet > $out; exit 0; ./configure" ]; }; evlom = e "evlom" "evlom" "1" "" { args = [ "-c" "echo quiet > $out" ]; tools = "/x/cmake-4/bin:/x/meson-1/bin"; };
    evpin = e "evpin" "evpin" "1" "echo pin > $out" { };
    evcap = e "evcap" "evcap" "1" "echo cap > $out" { };
    evcap2 = e "evcap2" "evcap2" "1" "echo cap2 > $out" { };
    evpin2 = e "evpin2" "evpin2" "1" "echo pin2 > $out" { };
    evfail = e "evfail" "evfail" "1" "echo building; exit 1" { };
    evlock = e "evlock" "evlock" "1" "echo building; echo \"FATAL: /var/tmp/w/.lock exists (another build?)\"; exit 1" { };
    evtwo = e "evtwo" "evpair" "1" "/usr/bin/sleep 5; echo two > $out" { }; evtwo2 = e "evtwo2" "evpair" "1" "/usr/bin/sleep 5; echo two2 > $out" { };
    @EXTRA@
  }; }; }
F8
pf8() { sed -e "s|@EXTRA@|${2:-}|" -e "s|@EVOK@|$1|" -e "s|@BV@|${3:-1}|g" -e "s|@TAG@|${W##*/}|g" "$W/f8.tmpl" > "$R3/flake.nix"; g3 add -A; }
g3 init -b main; pf8 M1; g3 commit -m M1; M1=$(git -C "$R3" rev-parse HEAD)
g3 checkout -b 26.11; pf8 M1 'ev2611 = derivation { name = "ev2611-1"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; args = [ "-c" "echo building ev2611; echo 2611-@TAG@ > $out" ]; };'
g3 commit -m K; K=$(git -C "$R3" rev-parse HEAD)
g3 checkout -b wave5 "$M1"; pf8 M1 'evoff = e "evoff" "evoff" "1" "echo off > $out" { };'; g3 commit -m W5; W5=$(git -C "$R3" rev-parse HEAD)
g3 checkout -b wave6 "$M1"; pf8 M1 'evw6 = e "evw6" "evw6" "1" "echo w6 > $out" { };' 2; g3 commit -m W6; W6=$(git -C "$R3" rev-parse HEAD); g3 checkout main
pe8() { nix eval --raw "git+file://$R3?ref=$1&rev=$2#packages.x86_64-solaris.$3.outPath" 2> /dev/null; }
EVOK1=$(pe8 main "$M1" evok) E2611=$(pe8 26.11 "$K" ev2611) EVIN=$(pe8 main "$M1" evin) EVDEP=$(pe8 main "$M1" evindep) EVOFF=$(pe8 wave5 "$W5" evoff)
NH1=$(nix flake metadata --json "git+file://$R3?ref=main&rev=$M1" 2> /dev/null | jq -r '.locked.narHash // empty')
NHK=$(nix flake metadata --json "git+file://$R3?ref=26.11&rev=$K" 2> /dev/null | jq -r '.locked.narHash // empty')
EVW6=$(pe8 wave6 "$W6" evw6) NHW6=$(nix flake metadata --json "git+file://$R3?ref=wave6&rev=$W6" 2> /dev/null | jq -r '.locked.narHash // empty')
[[ -n $EVOK1 && -n $E2611 && -n $EVIN && -n $EVDEP && -n $EVOFF && -n $EVW6 && $NH1 == sha256-* && $NHK == sha256-* && $NHW6 == sha256-* && $M1 != "$K" ]] ||
  no "fixture 8: M1=$M1 K=$K W5=$W5 W6=$W6 evok=$EVOK1 ev2611=$E2611 evoff=$EVOFF evw6=$EVW6 NH1=$NH1 NHW6=$NHW6"
r8() { typeset s= a; for a; do s="$s${s:+,}$(row ${a%%:*} ${a#*:} nixpkgs)"; done; print "{\"rows\":[$s]}"; }	# r8 pname:target...
# tk8 [VAR=value...]: one tick, eval on (BUILDER_EVAL=1, publish on), against the fake queue, the fixture cache and Repo3's main
tk8() { : > "$W/fk/log"; : > "$W/fk/sublog"; out=$(env BUILDER_PATH="$W/vp:$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKROWS=$W/p8.json FKW=$W FKGP=$GP \
  BUILDER_API=http://queue.invalid/q BUILDER_RECIPES=$HC/registry/recipes.tsv BUILDER_CACHE=$HC BUILDER_CACHE_KEY="$(<"$W/pk")" BUILDER_FLAKE="git+file://$R3?ref=main" \
  BUILDER_LOAD_MAX=1000 BUILDER_PUBLISH=1 BUILDER_EVAL=1 BUILDER_PUBLISH_KEY=$W/hostkey BUILDER_AGENT=qbhost BUILDER_GATES=$W/gates BUILDER_PYTHON=$GP \
  BUILDER_SUBMIT=$W/fk/submit GATE_PYTHON=$GP GATE_GREP_DIR=$GG GATE_CACHE=$HC GATE_RECIPES= BUILDER_VERIFY_WAIT=1 BUILDER_PUBLISH_POLL=5 BUILDER_STATE=$W/st8 \
  "$@" ksh93 "$S" once 2>&1); c=$(<"$W/fk/log"); sl=$(<"$W/fk/sublog"); }
b8() { print -r -- "$sl" | grep -c "^BEGIN .*-$1-"; }	# /begin count for an out named *-<n>-*
body8() { print -r -- "$sl" | grep '^BODY ' | grep -e "-$1-" | grep -c "\"eval\":{\"attr\":\"$2\",\"system\":\"x86_64-solaris\",\"commit\":\"$3\",\"branch\":\"$4\",\"flake_nar_hash\":\"$5\"}"; }
cm8() { print -r -- "$c" | grep '/complete' | grep "\"store_path\":\"$1\"" | grep -c "\"commit\":\"$2\""; }
# serve evclodep (a host-PATH input, published): --closure must judge it anyway
nix build --no-link "git+file://$R3?ref=main&rev=$M1#packages.x86_64-solaris.evindep" >> "$W/fixture.log" 2>&1
ECD=$(nix eval --raw "git+file://$R3?ref=main&rev=$M1#packages.x86_64-solaris.evclo.drvPath" 2> /dev/null)
ECDEP=$(nix-store -q --references "$ECD" 2> /dev/null | grep 'qb-evclodep-.*\.drv$')	# a .drv's references include its input drvs
nix build --no-link "$ECDEP^out" >> "$W/fixture.log" 2>&1 && ECO=$(nix-store -q --outputs "$ECDEP") && nix copy --to "file://$W/hc" "$ECO" >> "$W/fixture.log" 2>&1 &&
  ( export XDG_CACHE_HOME=$W/fkst/x8; nix store sign --store "file://$W/hc" --key-file "$W/sk" "$ECO" ) >> "$W/fixture.log" 2>&1 || no "fixture 8: serve evclodep ($ECDEP)"
# tick D: BUILDER_EVAL=dry, bearer present: the attr-only jobs take the eval path up to /begin, nothing begun or claimed
print x > "$W/bearer"; r8 evok:1 ev2611:1 evin:1 evclo:1 evver:2 gate:0.65.0 pkg-config:2.3.0 evoff:1 evw6:1 > "$W/p8.json"
tk8 BUILDER_EVAL=dry BUILDER_STATE=$W/st8d; print -r -- "$out" | sed 's/^/   8 /'; P8=$(<"$W/st8d/plan"); print -r -- "$P8" | sed 's/^/   p /'
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && ok "eval dry: nothing begun, nothing claimed (bearer present)" || no "eval dry begun/claimed: $sl"
dsub() { cat "$W/st8d/tried/"*-$1-*.submit 2> /dev/null; }
print -r -- "$P8" | grep -qx "evok EVAL evok 1 main $M1" && has 'dry run: would submit .*qb-evok-' &&
  dsub evok | grep '^  begin body ' | grep -q "\"eval\":{\"attr\":\"evok\",\"system\":\"x86_64-solaris\",\"commit\":\"$M1\",\"branch\":\"main\",\"flake_nar_hash\":\"$NH1\"}" &&
  grep -q "drv-closure${T}eval:evok:x86_64-solaris:$M1:main" "$W/st8d/stamps/"*.ok &&
  ok "an attr-only job (no served row) takes the eval path: EVAL at main's head, pre-submit --eval stamp (drv-closure), /begin body with the eval object + flake narHash" ||
  no "evok dry: $(print -r -- "$out" | grep evok) $(dsub evok | tail -5)"
print -r -- "$P8" | grep -qx "ev2611 EVAL ev2611 1 26.11 $K" && dsub ev2611 | grep '^  begin body ' | grep -q "\"commit\":\"$K\",\"branch\":\"26.11\",\"flake_nar_hash\":\"$NHK\"" &&
  ok "an attr only on 26.11 (no pname/version attrs: parseDrvName): EVAL at 26.11's head, branch 26.11 in the body" || no "ev2611: $(print -r -- "$P8" | grep ev2611) $(dsub ev2611 | grep 'begin body')"
has "evin: eval evin waits for non-FOD inputs to be published first: .*qb-evindep-" && ! ls "$W/st8d/tried/" 2> /dev/null | grep -q 'qb-evin-.*\.pub$' &&
  ok "NEG an unpublished non-FOD input: the eval job waits (deps first on the drv graph), nothing built, not memo'd" || no "evin: $(print -r -- "$out" | grep evin)"
has "decline evclo: drv-gate --closure FAILs .*qb-evclo-.* \([0-9]+ findings, first: FAIL A1-path .*qb-evclodep-" && ! ls "$W/st8d/tried/" 2> /dev/null | grep -q 'qb-evclo-' &&
  ok "NEG --closure (strict): a served host-PATH input fails the eval job before any build" || no "evclo: $(print -r -- "$out" | grep evclo)"
print -r -- "$P8" | grep -qx 'gate NO-RECIPE gate 0.65.0 (packages.gate at main is illumos-gate-proto 0.65.0: not this job)' &&
  print -r -- "$P8" | grep -qx 'pkg-config NO-RECIPE pkg-config 2.3.0 (packages.pkg-config at main is pkgconf 2.3.0: not this job)' &&
  ok "NEG identity: gate -> illumos-gate-proto and pkg-config -> pkgconf (versions equal, pnames differ): NO-RECIPE, never an eval job" || no "identity: $P8"
print -r -- "$P8" | grep -qx 'evver NO-RECIPE evver 2 (packages.evver at main is evver 1: not this job)' &&
  ok "NEG identity: the attr's version is not the job's target: NO-RECIPE" || no "evver: $(print -r -- "$P8" | grep evver)"
print -r -- "$P8" | grep -qx 'evoff NO-RECIPE evoff 1' && ! print -r -- "$sl" | grep -q 'qb-evoff-' &&
  ok "NEG an attr that evaluates on no allowed branch (only wave5): NO-RECIPE, never built" || no "evoff: $(print -r -- "$P8" | grep evoff)"
print -r -- "$P8" | grep -qx 'evw6 NO-RECIPE evw6 1' && ! print -r -- "$sl" | grep -q 'qb-evw6-' &&
  ok "NEG an attr only on wave6, BUILDER_EVAL_BRANCHES the default (main 26.11): NO-RECIPE, never built" || no "evw6 default: $(print -r -- "$P8" | grep evw6)"
# pre-submit-check.sh --eval on its own (the gate layer, not only the builder's pre-checks)
ps8() { ( export GATE_STAMP_DIR=$W/st8ps GATE_PYTHON=$GP GATE_GREP_DIR=$GG GATE_CACHE=$HC GATE_FLAKE="git+file://$R3?ref=main"; bash "$W/gates/scripts/pre-submit-check.sh" "$@" ) 2>&1; }
nix build --no-link "git+file://$R3?ref=main&rev=$M1#packages.x86_64-solaris.evin" >> "$W/fixture.log" 2>&1
o8=$(ps8 --eval evin x86_64-solaris "$M1" main "$EVIN"); r=$?
(( r == 1 )) && print -r -- "$o8" | grep -q "^  inputs: FAIL (not published: .*qb-evindep-" && print -r -- "$o8" | grep -q '^  eval: PASS' && ! ls "$W/st8ps" 2> /dev/null | grep -q . &&
  ok "NEG pre-submit --eval: an unpublished non-FOD input FAILs step inputs, no stamp" || no "pre-submit inputs: rc=$r $o8"
EVOFFM=$(pe8 main "$W5" evoff); o8=$(ps8 --eval evoff x86_64-solaris "$W5" main "$EVOFF"); r=$?
(( r == 1 )) && print -r -- "$o8" | grep -q "is not on main" &&
  ok "NEG pre-submit --eval: an off-branch commit FAILs the anchor (nix itself evaluates ?ref=main&rev=<wave5 commit> to ${EVOFFM:-nothing}$([[ $EVOFFM == "$EVOFF" ]] && print ': the same out'))" || no "pre-submit off-branch: rc=$r EVOFFM=$EVOFFM $o8"
# the anchor's clone, dropped by the forge: $W/gd/git fails the first $(<$W/gd/n) clones as codeberg did; everything else is the real git
mkdir -p "$W/gd"; { print '#!/bin/sh'; print "case \"\$1\" in clone) n=\$(cat $W/gd/n); echo x >> $W/gd/calls; [ \"\$n\" -gt 0 ] && { echo \$((n - 1)) > $W/gd/n; echo 'fatal: expected flush after ref listing' >&2; exit 128; };; esac"
  print "exec $(whence -p git) \"\$@\""; } > "$W/gd/git"; chmod +x "$W/gd/git"
gd8() { print "$1" > "$W/gd/n"; : > "$W/gd/calls"; shift	# gd8 <drops> <pre-submit args>: $o8, $r, and $n8 = the clones it tried
  o8=$( ( export GATE_STAMP_DIR=$W/st8pg GATE_PYTHON=$GP GATE_GREP_DIR=$W/gd:$GG GATE_CACHE=$HC GATE_FLAKE="git+file://$R3?ref=main" GATE_RETRY_WAIT=0; bash "$W/gates/scripts/pre-submit-check.sh" "$@" ) 2>&1 ); r=$?
  n8=$(wc -l < "$W/gd/calls" | tr -d ' '); }
# the build log while another build of the drv runs: `nix log` answers rc 0 and nothing (NOLOG=1), as gcc's out met it
mkdir -p "$W/nl"; { print '#!/bin/sh'; print '[ "$1 $NOLOG" = "log 1" ] && exit 0'; print "exec $(whence -p nix) \"\$@\""; } > "$W/nl/nix"; chmod +x "$W/nl/nix"
nl8() { o8=$( ( export NOLOG=$1 GATE_STAMP_DIR=$W/st8nl GATE_PYTHON=$GP GATE_GREP_DIR=$W/nl:$GG GATE_CACHE=$HC GATE_FLAKE="git+file://$R3?ref=main"; bash "$W/gates/scripts/pre-submit-check.sh" --eval "$2" x86_64-solaris "$M1" main "$(pe8 main "$M1" "$2")" ) 2>&1 ); r=$?; }
for x in evlog evloq evloc evlom; do nix build --no-link "git+file://$R3?ref=main&rev=$M1#packages.x86_64-solaris.$x" >> "$W/fixture.log" 2>&1; done
nl8 0 evlog; (( r == 1 )) && print -r -- "$o8" | grep -q '^  log: FAIL' && ok "NEG pre-submit: a host-state probe in the build log FAILs step log" || no "pre-submit log 0: rc=$r $o8"
nl8 1 evlog; (( r == 1 )) && print -r -- "$o8" | grep -q '^  log: FAIL' && ok "NEG pre-submit: the same build with its log emptied by another build of it still FAILs (what --check printed is judged)" || no "pre-submit log 1: rc=$r $o8"
nl8 1 evloq; print -r -- "$o8" | grep -q '^  log: PASS (log: 0 lines)' && ok "pre-submit: a builder that prints nothing passes step log" || no "pre-submit log quiet: rc=$r $o8"
nl8 1 evlom; print -r -- "$o8" | grep -q '^  log: PASS (log: 0 lines)' && ok "pre-submit: a silent builder that only has cmake and meson among its inputs passes step log" || no "pre-submit log quiet meson: rc=$r $o8"
nl8 1 evloc; (( r == 1 )) && print -r -- "$o8" | grep -q 'FAIL L0-empty-log' && ok "NEG pre-submit: no log line at all from a builder that configures FAILs step log" || no "pre-submit log empty configure: rc=$r $o8"
gd8 2 --eval evin x86_64-solaris "$M1" main "$EVIN"
[[ $n8 == 3 ]] && print -r -- "$o8" | grep -q '^  eval: PASS' && [[ $(print -r -- "$o8" | grep -c 'of 3 at the eval anchor failed: fatal: expected flush') == 2 ]] &&
  ok "pre-submit --eval: two dropped clones, the third works: the anchor PASSes, each drop is printed" || no "pre-submit retry: rc=$r clones=$n8 $o8"
gd8 9 --eval evin x86_64-solaris "$M1" main "$EVIN"
(( r == 1 )) && [[ $n8 == 3 ]] && print -r -- "$o8" | grep -q 'does not evaluate there: fatal: expected flush' && ok "NEG pre-submit --eval: every clone dropped: three tries, then the failure" || no "pre-submit retry 9: rc=$r clones=$n8 $o8"
gd8 0 --eval evoff x86_64-solaris "$W5" main "$EVOFF"
(( r == 1 )) && [[ $n8 == 1 ]] && print -r -- "$o8" | grep -q 'is not on main' && ok "NEG pre-submit --eval: a good clone without the commit: one try, FAIL" || no "pre-submit retry off-branch: rc=$r clones=$n8 $o8"
o8=$(ps8 --eval evoff x86_64-solaris "$W5" wave5 "$EVOFF"); r=$?
(( r == 2 )) && print -r -- "$o8" | grep -q "not main, 26.11 or wave6" && ok "NEG pre-submit --eval: branch wave5 refused (allow-list main, 26.11, wave6)" || no "pre-submit wave5: rc=$r $o8"
o8=$(ps8 --eval evok x86_64-solaris "$M1" main "$(po7 pubok)"); r=$?
(( r == 1 )) && print -r -- "$o8" | grep -q '^  eval: FAIL (packages.x86_64-solaris.evok at ' && ! print -r -- "$o8" | grep -q 'a served row names this out' &&
  ok "NEG pre-submit --eval of a rowed out that is not the attr's: FAIL the eval anchor (M3: a row no longer refuses --eval)" || no "pre-submit rowed: rc=$r $o8"
o8=$("$GP" "$W/gates/scripts/cs-fixture.py" --eval evoff x86_64-solaris "$W5" wave5 --cache-dir "$W/hc" 2>&1); r=$?
(( r != 0 )) && print -r -- "$o8" | grep -q "branch 'wave5' is not one of main, 26.11, wave6" && ok "NEG cache-submit.py --eval: branch wave5 refused" || no "cache-submit wave5: $o8"
# tick E: publish + eval on. evindep is served now, so evin goes too. Each is proposed with its eval object; nothing is claimed.
nix copy --to "file://$W/hc" "$EVDEP" >> "$W/fixture.log" 2>&1 && ( export XDG_CACHE_HOME=$W/fkst/x9; nix store sign --store "file://$W/hc" --key-file "$W/sk" "$EVDEP" ) >> "$W/fixture.log" 2>&1
r8 evok:1 evin:1 ev2611:1 > "$W/p8.json"; tk8; print -r -- "$out" | sed 's/^/   E /'; print -r -- "$sl" | grep -v '^BODY' | sed 's/^/   s /'
NHI=$NH1; [[ $(b8 evok) == 1 && $(b8 evin) == 1 && $(b8 ev2611) == 1 ]] && [[ $(body8 evok evok "$M1" main "$NH1") == 1 && $(body8 evin evin "$M1" main "$NHI") == 1 && $(body8 ev2611 ev2611 "$K" 26.11 "$NHK") == 1 ]] &&
  ok "eval on: evok, evin (input now published) and ev2611 begun once each, /begin carries {attr, system, commit, branch, flake_nar_hash}" || no "tick E: $(print -r -- "$sl" | grep -E 'BEGIN|BODY')"
[[ $(claims) == 0 ]] && has 'evok: .* is proposed .*waiting for review' && [[ $(<"$W/st8/pub/eval.evok") == "evok${T}main${T}$M1${T}$EVOK1" ]] &&
  ok "an eval submission is always a proposal: no claim, pinned to its commit (pub/eval.evok)" || no "tick E proposal: $(print -r -- "$out" | grep evok)"
# tick F: main moves (evok's out changes at M2), the proposal is approved: polled at M1, verified, claimed and completed with M1
pf8 M2; g3 commit -m M2; M2=$(git -C "$R3" rev-parse HEAD); EVOK2=$(pe8 main "$M2" evok); : > "$W/fk/approve"
r8 evok:1 > "$W/p8.json"; tk8; print -r -- "$out" | sed 's/^/   F /'
[[ -n $EVOK2 && $EVOK2 != "$EVOK1" && ! -e $EVOK2 ]] && [[ $(b8 evok) == 0 && $(print -r -- "$sl" | grep -c 'status=sid-evok') == 1 ]] && has "evok: published .*qb-evok-.*an 8UNr-only client verified it" &&
  [[ $(nc evok) == 1 && $(cm8 "$EVOK1" "$M1") == 1 && ! -e $W/st8/pub/eval.evok ]] &&
  ok "main moved past the proposal: polled at its own commit (never the head's new out), promoted, verified, claimed, completed with commit $M1" || no "tick F: $(print -r -- "$out" | grep evok) $sl $c"
rm -f "$W/fk/approve"
# NEG controls on fresh state, none of which may reach /begin. ev2611 has a pending proposal in st8, so fresh dirs here.
r8 evok:1 > "$W/p8.json"
tk8 BUILDER_EVAL=0 BUILDER_STATE=$W/st8z
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && grep -qx 'evok NO-RECIPE evok 1' "$W/st8z/plan" &&
  ok "NEG BUILDER_EVAL=0 (the default): an attr-only job is NO-RECIPE as before, nothing submitted" || no "eval 0: $(<"$W/st8z/plan") $sl"
tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="wave5 main" BUILDER_STATE=$W/st8w; r=$(<"$W/st8w/plan")
has 'eval: branch wave5 is not main, 26.11 or wave6: never evaluated' && print -r -- "$r" | grep -qx "evok EVAL evok 1 main $M2" &&
  ok "NEG BUILDER_EVAL_BRANCHES naming wave5: wave5 is never evaluated (the allow-list is in the script, not only the option)" || no "branches wave5: $r $(print -r -- "$out" | grep 'eval:')"
# an off-branch commit reaching the job (a pin naming main and a wave5 commit): refused before any build or eval of it
r8 evoff:1 > "$W/p8.json"; mkdir -p "$W/st8o/pub"; printf 'evoff\tmain\t%s\n' "$W5" > "$W/st8o/pub/eval.evoff"
tk8 BUILDER_STATE=$W/st8o
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && has "decline evoff: $W5 is not on main here" && [[ ! -e $EVOFF ]] &&
  ok "NEG an off-branch commit (wave5's, named as main): declined, nothing built or submitted" || no "off-branch pin: $(print -r -- "$out" | grep evoff) $sl"
# fleet7: wave6 (infra's allow-list: main, 26.11, wave6) only when the host lists it; wave5 never, listed or not (onbranch)
mkdir -p "$W/st8o5/pub"; printf 'evoff\twave5\t%s\n' "$W5" > "$W/st8o5/pub/eval.evoff"; tk8 BUILDER_EVAL_BRANCHES="main 26.11 wave5" BUILDER_STATE=$W/st8o5
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && has "decline evoff: $W5 is not on wave5 here" && [[ ! -e $EVOFF ]] &&
  ok "NEG a wave5 commit pinned at wave5, BUILDER_EVAL_BRANCHES listing wave5: declined (onbranch), nothing built" || no "wave5 pin: $(print -r -- "$out" | grep evoff) $sl"
r8 evw6:1 > "$W/p8.json"; mkdir -p "$W/st8p6/pub"; printf 'evw6\twave6\t%s\n' "$W6" > "$W/st8p6/pub/eval.evw6"; tk8 BUILDER_STATE=$W/st8p6
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && has "decline evw6: $W6 is not on wave6 here \(allowed: main 26.11\)" && [[ ! -e $EVW6 ]] &&
  ok "NEG a wave6 commit pinned at wave6, wave6 not listed (the default): declined (onbranch), nothing built" || no "wave6 unlisted pin: $(print -r -- "$out" | grep evw6) $sl"
W6B="main 26.11 wave6"; tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8w6
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && grep -qx "evw6 EVAL evw6 1 wave6 $W6" "$W/st8w6/plan" && has 'dry run: would submit .*qb-evw6-' &&
  cat "$W/st8w6/tried/"*-evw6-*.submit 2> /dev/null | grep '^  begin body ' | grep -q "\"eval\":{\"attr\":\"evw6\",\"system\":\"x86_64-solaris\",\"commit\":\"$W6\",\"branch\":\"wave6\",\"flake_nar_hash\":\"$NHW6\"}" &&
  grep -q "drv-closure${T}eval:evw6:x86_64-solaris:$W6:wave6" "$W/st8w6/stamps/"*.ok &&
  ok "wave6 listed: an attr only on wave6 is EVAL at wave6's head, pre-submit --eval stamps it, cache-submit plans the body with branch wave6 (dry: nothing begun)" ||
  no "wave6 listed: $(cat "$W/st8w6/plan" 2>&1) $(print -r -- "$out" | grep evw6)"
if [[ -n ${MAIN_BUILDER:-} ]]; then r8 evok:1 > "$W/p8.json"; S0=$S S=$MAIN_BUILDER; tk8 BUILDER_STATE=$W/st8old; S=$S0
  [[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && grep -q '^evok NO-RECIPE' "$W/st8old/plan" &&
    ok "NEG origin/main's builder ($MAIN_BUILDER) never takes an eval job, whatever BUILDER_EVAL says" || no "main builder eval: $(cat "$W/st8old/plan" 2>&1) $sl"
else print "SKIP origin/main eval negative control: MAIN_BUILDER unset (not counted as a pass)"; fi
# mutants: the identity rule is in two places (plan, and the job at its commit); each must hold on its own
# (python, not sed: illumos sed has no portable way to say these)
mu8() { "$GP" -c 'import sys; s = open(sys.argv[1]).read()
for a, b in zip(sys.argv[3::2], sys.argv[4::2]): assert a in s, a; s = s.replace(a, b)
open(sys.argv[2], "w").write(s)' "$@"; }
mu8 "$S" "$W/mut8a.sh" 'if ($4 == n && $5 == v) {' 'if (1) {'
mu8 "$S" "$W/mut8b.sh" 'if ($4 == n && $5 == v) {' 'if (1) {' '[[ $i == "$en $3" ]] ||' ': ||'
r8 gate:0.65.0 > "$W/p8.json"; S0=$S S=$W/mut8a.sh; tk8 BUILDER_EVAL=dry BUILDER_STATE=$W/st8ma; S=$S0
! cmp -s "$S" "$W/mut8a.sh" && grep -q "^gate EVAL gate 0.65.0 main" "$W/st8ma/plan" && has "decline gate: packages.x86_64-solaris.gate at .* is 'illumos-gate-proto 0.65.0', not gate 0.65.0" &&
  [[ $(print -r -- "$sl" | grep -c 'qb-gate-') == 0 ]] && ok "NEG mutant without the plan's identity rule: the job's own check at its commit still declines gate -> illumos-gate-proto" ||
  no "mutant a: $(cat "$W/st8ma/plan") $(print -r -- "$out" | grep gate)"
S0=$S S=$W/mut8b.sh; tk8 BUILDER_EVAL=dry BUILDER_STATE=$W/st8mb; S=$S0
! cmp -s "$W/mut8a.sh" "$W/mut8b.sh" && has 'dry run: would submit .*qb-gate-' &&
  ok "NEG control of the control: a mutant without BOTH identity checks would submit gate as illumos-gate-proto (so the checks above can fail)" || no "mutant b: $(print -r -- "$out" | grep gate)"
r8 evw6:1 > "$W/p8.json"; mu8 "$S" "$W/mut8w.sh" '[[ $2 == @(main|26.11|wave6) &&' '[[ $2 == @(main|26.11) &&'
S0=$S S=$W/mut8w.sh; tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8w6m; S=$S0
! cmp -s "$S" "$W/mut8w.sh" && grep -qx "evw6 EVAL evw6 1 wave6 $W6" "$W/st8w6m/plan" && has "decline evw6: $W6 is not on wave6 here" && ! has 'would submit .*qb-evw6-' &&
  ok "NEG mutant whose onbranch lacks wave6: the same listed tick declines evw6 (so the wave6 pass above is onbranch's)" || no "mutant w6: $(print -r -- "$out" | grep evw6)"
# fleet7: a version bump. evbump is 1 on main and 26.11 and 2 at wave6's head; the job's target is 2, the served row is at 1
# (aarch64 pcre2 10.47 served, the job 10.48, wave6 2f3d4be at 10.48). (pname, target) has no served row: the eval path.
EVB1=$(pe8 main "$M1" evbump) EVB2=$(pe8 wave6 "$W6" evbump); [[ -n $EVB1 && -n $EVB2 && $EVB1 != "$EVB2" ]] || no "fixture 8: evbump $EVB1 $EVB2"
{ print -r -- "$H"; rec evbump 1 y "$EVB1"; } > "$W/hc/registry/recipes-bump.tsv"; { cat "$W/hc/registry/recipes-bump.tsv"; rec evbump 2 y "$EVB2"; } > "$W/rbump2.tsv"
for b8 in "st8bi:$W6B" "st8bn:main 26.11"; do env BUILDER_EVAL=1 BUILDER_FLAKE="git+file://$R3?ref=main" BUILDER_EVAL_BRANCHES="${b8#*:}" BUILDER_STATE=$W/${b8%%:*} ksh93 "$S" eindex > /dev/null 2>&1; done
pb8() { env BUILDER_EVAL=1 BUILDER_STATE=$W/$1 ksh93 "${3:-$S}" plan "$W/p8.json" "$2" 2>&1; }	# pb8 <state> <recipes> [builder]
r8 evbump:2 > "$W/p8.json"
[[ $(pb8 st8bi "$W/hc/registry/recipes-bump.tsv") == "evbump EVAL evbump 2 wave6 $W6" ]] &&
  ok "version bump: evbump 1 served, the job's target 2 = wave6's head: EVAL at wave6 (an older served version does not stop it)" || no "bump: $(pb8 st8bi "$W/hc/registry/recipes-bump.tsv")"
[[ $(pb8 st8bi "$W/rbump2.tsv") == "evbump EVAL evbump 2 wave6 $W6 $EVB2 -" ]] &&
  ok "M3: a served row at the target (evbump 2, unserved) and wave6's head has it: EVAL, the row's outs after it" || no "bump served at target: $(pb8 st8bi "$W/rbump2.tsv")"
[[ $(pb8 st8bn "$W/hc/registry/recipes-bump.tsv") == "evbump NO-RECIPE evbump 2 (packages.evbump at main is evbump 1: not this job)" ]] &&
  ok "NEG the bump with wave6 not listed: NO-RECIPE (main and 26.11 have evbump 1)" || no "bump unlisted: $(pb8 st8bn "$W/hc/registry/recipes-bump.tsv")"
tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8bd BUILDER_RECIPES=$HC/registry/recipes-bump.tsv
[[ $(print -r -- "$sl" | grep -c BEGIN) == 0 && $(claims) == 0 ]] && grep -qx "evbump EVAL evbump 2 wave6 $W6" "$W/st8bd/plan" && has 'dry run: would submit .*qb-evbump-' &&
  cat "$W/st8bd/tried/"*-evbump-*.submit 2> /dev/null | grep '^  begin body ' | grep -q "\"eval\":{\"attr\":\"evbump\",\"system\":\"x86_64-solaris\",\"commit\":\"$W6\",\"branch\":\"wave6\",\"flake_nar_hash\":\"$NHW6\"}" &&
  grep -q "^$EVB2${T}.*drv-closure${T}eval:evbump:x86_64-solaris:$W6:wave6" "$W/st8bd/stamps/"*.ok &&
  ok "version bump, a dry tick: built, pre-submit --eval stamped, the /begin body anchors wave6's evbump 2 (nothing begun or claimed)" ||
  no "bump tick: $(cat "$W/st8bd/plan" 2>&1) $(print -r -- "$out" | grep evbump)"
if [[ -n ${EV7_BUILDER:-} ]]; then
  [[ $(pb8 st8bi "$W/hc/registry/recipes-bump.tsv" "$EV7_BUILDER") == "evbump NO-RECIPE evbump 2" ]] &&
    ok "NEG c49a27f's builder ($EV7_BUILDER): the same bump is NO-RECIPE (any served row of the pname refused the eval)" ||
    no "EV7_BUILDER bump: $(pb8 st8bi "$W/hc/registry/recipes-bump.tsv" "$EV7_BUILDER")"
else print "SKIP version-bump negative control: EV7_BUILDER unset (not counted as a pass)"; fi
# M3: eval by default. evbump 1 has a served row (unserved out) and is evbump 1 at main's head: EVAL first, the row after it.
EVM=$(pe8 main "$M2" evbump); r8 evbump:1 > "$W/p8.json"; [[ -n $EVM ]] || no "fixture M3: evbump at main $M2"
{ print -r -- "$H"; rec evbump 1 y "$EVM"; } > "$W/rm3.tsv"; { print -r -- "$H"; rec evbump 1 y "$EVB1"; } > "$W/rm3o.tsv"
env BUILDER_EVAL=1 BUILDER_FLAKE="git+file://$R3?ref=main" BUILDER_EVAL_BRANCHES="main 26.11" BUILDER_STATE=$W/st8m3 ksh93 "$S" eindex > /dev/null 2>&1
pm3() { env BUILDER_EVAL=${3:-1} BUILDER_CACHE=$HC BUILDER_SKIP="${4:-}" BUILDER_STATE=$W/st8m3 ksh93 "${5:-$S}" plan "$W/p8.json" "$2" 2>&1; }
[[ $(pm3 x "$W/rm3.tsv") == "evbump EVAL evbump 1 main $M2 $EVM -" ]] &&
  ok "M3: a served row (unserved out) and an eval match at main's head: EVAL, the row's outs after it (the fallback)" || no "M3 eval: $(pm3 x "$W/rm3.tsv")"
r8 evbump:3 > "$W/p8.json"; { print -r -- "$H"; rec evbump 3 y "$EVM"; } > "$W/rm3n.tsv"
[[ $(pm3 x "$W/rm3n.tsv") == "evbump BUILD $EVM 3 -" ]] && ok "M3 NEG no eval match (no head has evbump 3): the served row's path, BUILD" || no "M3 no match: $(pm3 x "$W/rm3n.tsv")"
r8 evbump:1 > "$W/p8.json"
[[ $(pm3 x "$W/rm3.tsv" 0) == "evbump BUILD $EVM 1 -" ]] && ok "M3 NEG BUILDER_EVAL=0 (the rollback): recipes only, BUILD" || no "M3 eval 0: $(pm3 x "$W/rm3.tsv" 0)"
[[ $(pm3 x "$W/rm3.tsv" 1 'evb*') == "evbump SKIP (BUILDER_SKIP)" ]] && ok "M3 NEG a BUILDER_SKIP pname (the seed rows) with a row and an eval match: SKIP" || no "M3 skip: $(pm3 x "$W/rm3.tsv" 1 'evb*')"
# a row with a sibling output (mk-src-pkg's -debug): the row path publishes both, the eval path only the default: BUILD
DBM=/nix/store/$(print -r -- "${EVM#/nix/store/}" | cut -c1-32 | tr a-d e-h)-${EVM#/nix/store/*-}-debug; { cat "$W/rm3.tsv"; rec evbump 1 y "$DBM"; } > "$W/rm3d.tsv"
[[ $(pm3 x "$W/rm3d.tsv") == "evbump BUILD $EVM,$DBM 1 -" ]] && ok "M3 NEG a served row with a -debug sibling and an eval match: the row path (BUILD), which publishes both" ||
  no "M3 sibling: $(pm3 x "$W/rm3d.tsv")"
mu8 "$S" "$W/mut8d.sh" '[[ $why != *manpage-missing* ]] && [[ $(print' '[[ $why != *manpage-missing* ]] && [[ 1 == 1 || $(print'
[[ $(pm3 x "$W/rm3d.tsv" 1 '' "$W/mut8d.sh") == "evbump EVAL evbump 1 main $M2 $EVM,$DBM -" ]] &&
  ok "NEG mutant without the sibling check: the same job plans EVAL (its -debug would be left unpublished)" || no "M3 sibling mutant: $(pm3 x "$W/rm3d.tsv" 1 '' "$W/mut8d.sh")"
if [[ -n ${M3_BUILDER:-} ]]; then
  [[ $(pm3 x "$W/rm3.tsv" 1 '' "$M3_BUILDER") == "evbump BUILD $EVM 1 -" ]] && ok "NEG origin/main's builder ($M3_BUILDER): the same job takes the row path (BUILD)" ||
    no "M3_BUILDER plan: $(pm3 x "$W/rm3.tsv" 1 '' "$M3_BUILDER")"
else print "SKIP M3 plan negative control: M3_BUILDER unset (not counted as a pass)"; fi
# one tick: the rowed out goes with the eval object (pre-submit --eval --leaf: the drv-leaf stamp), a proposal, nothing claimed
# the row in the served recipes.tsv (pre-submit-check.sh reads $GATE_CACHE's) and the planner's (p.tsv)
rec evbump 1 y "$EVM" >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
NHM2=$(nix flake metadata --json "git+file://$R3?ref=main&rev=$M2" 2> /dev/null | jq -r '.locked.narHash // empty')
tk8 BUILDER_STATE=$W/st8m3; print -r -- "$out" | grep ' evbump' | sed 's/^/   M3 /'
[[ $(b8 evbump) == 1 && $(body8 evbump evbump "$M2" main "$NHM2") == 1 && $(claims) == 0 ]] && grep -q "^$EVM${T}.*drv-leaf${T}eval:evbump:x86_64-solaris:$M2:main" "$W/st8m3/stamps/"*.ok &&
  [[ $(<"$W/st8m3/pub/eval.evbump") == "evbump${T}main${T}$M2${T}$EVM" ]] &&
  ok "M3 tick: the rowed out submitted once with {eval: evbump, main $M2}, stamp drv-leaf + the eval, pinned with its out, no claim" ||
  no "M3 tick: $(print -r -- "$out" | grep ' evbump') $(print -r -- "$sl" | grep -E 'BEGIN|BODY')"
# the eval path cannot take it (its head out is served elsewhere): the job's row path runs instead (a vote on the served row)
nix copy --to "file://$W/hc" "$EVM" >> "$W/fixture.log" 2>&1 && ( export XDG_CACHE_HOME=$W/fkst/xm3; nix store sign --store "file://$W/hc" --key-file "$W/sk" "$EVM" ) >> "$W/fixture.log" 2>&1
EVB2O=$(pe8 wave6 "$W6" evbump); { print -r -- "$H"; rec evbump 2 y "$EVB2O"; rec evbump 2 y "$EVM"; } > "$W/hc/registry/recipes-m3f.tsv"
r8 evbump:1 > "$W/p8.json"; mkdir -p "$W/st8m3f"; tk8 BUILDER_STATE=$W/st8m3f BUILDER_RECIPES=$HC/registry/recipes-m3f.tsv BUILDER_EVAL_BRANCHES="main 26.11"
has "decline evbump: .*evbump.* is served already" && ! has 'evbump: eval candidate' && [[ $(b8 evbump) == 0 ]] &&
  ok "M3: the head out served elsewhere: no eval submission (the row path decides: a vote on the served row)" || no "M3 fallback: $(print -r -- "$out" | grep ' evbump')"
# stale pins. (1) the queue dropped the job, and its out is not served: the pin and pub/<out> go (a served one: 8b, settle).
EVU=/nix/store/00000000000000000000000000000000-qb-evbump-gone
r8 evok:1 > "$W/p8.json"; mkdir -p "$W/st8sp/pub"; printf 'evbump\tmain\t%s\t%s\n' "$M2" "$EVU" > "$W/st8sp/pub/eval.evbump"; print x > "$W/st8sp/pub/${EVU##*/}"
tk8 BUILDER_EVAL=dry BUILDER_STATE=$W/st8sp
[[ ! -e $W/st8sp/pub/eval.evbump && ! -e $W/st8sp/pub/${EVU##*/} ]] && has 'evbump: dropped its eval pin .*the queue lists no x86_64-solaris job for it now' &&
  ok "M3 stale pin: the queue no longer lists the job: pub/eval.<pname> and pub/<out> dropped" || no "M3 stale 1: $(ls "$W/st8sp/pub") $(print -r -- "$out" | grep evbump)"
# (2) the pin is for evbump 1 at M2, the queue's target is now 2 (wave6's head): the pin goes and the job plans from the heads
r8 evbump:2 > "$W/p8.json"; mkdir -p "$W/st8sv/pub"; printf 'evbump\tmain\t%s\t%s\n' "$M2" "$EVM" > "$W/st8sv/pub/eval.evbump"
tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8sv; tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8sv
[[ ! -e $W/st8sv/pub/eval.evbump ]] && grep -qx "evbump EVAL evbump 2 wave6 $W6" "$W/st8sv/plan" && has 'dry run: would submit .*qb-evbump-' &&
  ok "M3 stale pin: a pin of evbump 1, the job now 2: dropped, then EVAL at wave6's head (2), built to the /begin (dry)" ||
  no "M3 stale 2: $(cat "$W/st8sv/plan") $(print -r -- "$out" | grep evbump)"
if [[ -n ${M3_BUILDER:-} ]]; then mkdir -p "$W/st8so/pub"; printf 'evbump\tmain\t%s\n' "$M2" > "$W/st8so/pub/eval.evbump"; S0=$S S=$M3_BUILDER
  tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8so; tk8 BUILDER_EVAL=dry BUILDER_EVAL_BRANCHES="$W6B" BUILDER_STATE=$W/st8so; S=$S0
  [[ -e $W/st8so/pub/eval.evbump ]] && grep -qx "evbump EVAL evbump 2 main $M2" "$W/st8so/plan" && ! has 'would submit .*qb-evbump-' &&
    ok "NEG origin/main's builder ($M3_BUILDER): the stale pin holds evbump 2 at the old commit for good (never submitted)" ||
    no "M3_BUILDER stale: $(cat "$W/st8so/plan" 2>&1) $(print -r -- "$out" | grep evbump)"
else print "SKIP M3 stale-pin negative control: M3_BUILDER unset (not counted as a pass)"; fi
# the second vote: `solnix-builder vote <attr> <commit> <branch> <NarHash> [pname]` builds that (attr, commit) here and completes
# the job with its NarHash and commit, only if the NarHash is the proposal's. The proposal's NarHash: evvote's out is one file.
print -r -- "evvote-${W##*/}" > "$W/evvote.txt"; chmod 444 "$W/evvote.txt"; nix-store --dump "$W/evvote.txt" > "$W/evvote.nar"
VH=sha256:$(nix-hash --type sha256 --flat --base32 "$W/evvote.nar"); VO=$(pe8 main "$M1" evvote)
vote8() { : > "$W/fk/log"; out=$(env ${VBR:+"BUILDER_EVAL_BRANCHES=$VBR"} BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log BUILDER_API=http://queue.invalid/q BUILDER_CACHE=$HC \
  BUILDER_FLAKE="git+file://$R3?ref=main" BUILDER_AGENT=qbvoter BUILDER_EVAL=${VEVAL:-1} BUILDER_STATE=${VST:-$W/st8v} ksh93 "$S" vote "$@" 2>&1); c=$(<"$W/fk/log"); }
print x > "$W/bearer"; [[ ! -e $VO ]] || no "fixture 8: $VO exists before the vote"
vote8 evvote "$M1" main "$VH" evvote; print -r -- "$out" | sed 's/^/   V /'
[[ $(nc evvote) == 1 && $(cm8 "$VO" "$M1") == 1 ]] && print -r -- "$c" | grep '/complete' | grep -q "\"nar_hash\":\"$VH\"" && ! print -r -- "$c" | grep -q independence &&
  has 'vote evvote: building ' && has 'a different builder' &&
  ok "second vote by another host: built fresh, NarHash = the proposal's, claimed and completed done with it and commit $M1 (no independence field)" || no "vote: $out $c"
# the out was built by THIS host now: a vote here again is a same-host vote (dixa's case) and says so, after a --rebuild
VEVAL=dry vote8 evvote "$M1" main "$VH" evvote; VEVAL=1	# ksh93: VAR=x before a function call outlives the call
has 'vote evvote: rebuilding .* \(a second build dir' && has 'same-host: this host built or proposed it' && has 'dry run: BUILDER_EVAL=dry: would claim evvote 1 and complete it with commit .*independence' && [[ $(claims) == 0 ]] &&
  ok "vote dry: a second build dir (--rebuild), same-host, would complete with the commit; no claim" || no "vote dry: $out"
vote8 evvote "$M1" main "$VH" evvote
print -r -- "$c" | grep '/complete' | grep -q '"independence":"same-host"' && [[ $(cm8 "$VO" "$M1") == 1 ]] &&
  ok "same-host vote (aarch64: dixa): the completion carries independence same-host and the commit" || no "same-host vote: $out $c"
vote8 evvote "$M1" main sha256:0000000000000000000000000000000000000000000000000000 evvote
has 'the proposal says sha256:0000.*no vote' && [[ $(claims) == 0 ]] && ok "NEG vote: a NarHash other than the proposal's: no vote, no claim" || no "vote mismatch: $out"
vote8 evoff "$W5" main "$VH"
has "vote evoff: $W5 is not on main" && [[ $(claims) == 0 && ! -e $EVOFF ]] && ok "NEG vote: an off-branch commit: no vote, nothing built" || no "vote off-branch: $out"
vote8 evvote "$M1" wave5 "$VH"
has 'is not on wave5' && [[ $(claims) == 0 ]] && ok "NEG vote: branch wave5: no vote" || no "vote wave5: $out"
VH6=$(nix-store -q --hash "$EVW6" 2> /dev/null); vote8 evw6 "$W6" wave6 "$VH6" evw6
has "vote evw6: $W6 is not on wave6 \(allowed: main 26.11\): no vote" && [[ $(claims) == 0 ]] && ok "NEG vote: a wave6 commit, wave6 not listed: no vote" || no "vote wave6 unlisted: $out"
VBR=$W6B VEVAL=dry vote8 evw6 "$W6" wave6 "$VH6" evw6; VBR= VEVAL=1
[[ $VH6 == sha256:* ]] && has "dry run: BUILDER_EVAL=dry: would claim evw6 1 and complete it with commit $W6" && [[ $(claims) == 0 ]] &&
  ok "vote: a wave6 commit, wave6 listed: reproduced, would complete with commit $W6 (dry: no claim)" || no "vote wave6 listed: $out"
vote8 gate "$M1" main "$VH" gate
has 'vote gate: at .* it is illumos-gate-proto, not gate: no vote' && [[ $(claims) == 0 ]] && ok "NEG vote: the job's pname is not the attr's (gate -> illumos-gate-proto): no vote" || no "vote gate: $out"
# --- 8b. attrjobs1: jobs by attr, against Repo3's main (its head: M8). gate is illumos-gate-proto, so no job by pname can reach it.
M8=$(git -C "$R3" rev-parse main) S8B=$S; rm -f "$W/fk/approve"
ra() { print -n "{\"pname\":\"$1\",\"target\":\"$2\",\"current\":\"\",\"system\":\"x86_64-solaris\",\"reasons\":\"${6-head}\",\"attempts\":0,\"attr\":\"$3\",\"out\":\"$4\",\"commit\":\"$5\"}"; }	# ra <pname> <version> <attr> <out> <commit> [reasons]
rows8() { typeset s= a; for a; do s="$s${s:+,}$a"; done; print "{\"rows\":[$s]}" > "$W/p8.json"; }
oc() { print -r -- "$c" | grep '/claim ' | grep -c "\"outs\":\[\"$1\"\]"; }
OG=$(pe8 main "$M8" gate) OV=$(pe8 main "$M8" evnover) OB=$(pe8 main "$M8" evpin) OF=$(pe8 main "$M8" evfail) OL=$(pe8 main "$M8" evlock) O1=$(pe8 main "$M8" evtwo) O2=$(pe8 main "$M8" evtwo2)
[[ -n $OG && -n $OV && -n $OB && -n $OF && -n $OL && -n $O1 && -n $O2 ]] || no "fixture 8b: $M8 $OG $OV $OB $OF $OL $O1 $O2"
JG=$(ra illumos-gate-proto 0.65.0 gate "$OG" "$M8") JV=$(ra evnover "" evnover "$OV" "$M8") JB=$(ra evpin 1 evpin "$OB" "$M8")
rows8 "$JG" "$JV" "$JB" "$(row evpin 2 nixpkgs)"; tk8 BUILDER_STATE=$W/st8a; print -r -- "$out" | sed 's/^/   8b /'; r=$(<"$W/st8a/plan")
print -r -- "$r" | grep -qx "illumos-gate-proto ATTR gate $OG $M8 0.65.0" && print -r -- "$r" | grep -qx "evnover ATTR evnover $OV $M8 -" &&
  ok "jobs by attr are planned ATTR with their attr, output, commit and version (- for none)" || no "8b plan: $r"
NH8=$(nix flake metadata --json "git+file://$R3?ref=main&rev=$M8" 2> /dev/null | jq -r '.locked.narHash // empty')
[[ $(b8 gate) == 1 && $(body8 gate gate "$M8" main "$NH8") == 1 && $(claims) == 0 && $(<"$W/st8a/pub/eval.attr.gate") == "gate${T}main${T}$M8${T}$OG" ]] &&
  ok "a job by attr is built at its commit and submitted once under its attr; nothing is claimed before it is promoted" || no "8b submit: $sl $(ls "$W/st8a/pub")"
# the job by pname evpin 2 must not take the pin of the job by attr evpin 1
cp -r "$W/st8a" "$W/st8b"; rows8 "$JG" "$JV" "$JB" "$(row evpin 2 nixpkgs)"; tk8 BUILDER_STATE=$W/st8a
[[ -s $W/st8a/pub/eval.attr.evpin && $(b8 evpin) == 0 && $(print -r -- "$sl" | grep -c 'status=sid-evpin') == 1 ]] && ! has 'dropped its eval pin' &&
  ok "a job by pname of the same name at another version leaves the pending submission alone" || no "8b pin: $(print -r -- "$out" | grep evpin) $sl"
: > "$W/fk/approve"; rows8 "$JG" "$JV"; tk8 BUILDER_STATE=$W/st8b; print -r -- "$out" | sed 's/^/   8b /'
[[ $(oc "$OG") == 1 && $(cm8 "$OG" "$M8") == 1 && $(oc "$OV") == 1 && $(cm8 "$OV" "$M8") == 1 && $(b8 gate) == 0 && ! -e $W/st8b/pub/eval.attr.gate ]] &&
  ! print -r -- "$c" | grep '/claim ' | grep -q pnames && print -r -- "$c" | grep '/complete' | grep "$OV" | grep -q '"version":""' &&
  ok "promoted: claimed by its output alone, completed with that output and commit (a job without a version too)" || no "8b claim: $c"
# after a publish: a lost claim, a 409 to the completion, and a reply that is another job. A pending pin each, no new build.
for x in "lost:FKEMPTY=1" "refused:FK409=1" "other:FKGIVE=$OG"; do
  rm -f "$W/fk/approve"; rows8 "$JB" "$JG"; x8=$W/st8${x%%:*}; mkdir -p "$x8/pub"; cp "$W/st8a/pub/eval.attr.evpin" "$W/st8a/pub/${OB##*/}" "$x8/pub/"; : > "$W/fk/approve"
  tk8 BUILDER_STATE=$x8 BUILDER_SKIP=illumos-gate-proto "${x#*:}"; eval "o_${x%%:*}=\$out c_${x%%:*}=\$c"
done
print -r -- "$o_lost" | grep -q 'claim attr.evpin -> no job' && ! print -r -- "$c_lost" | grep -q /complete && ok "NEG a claim another builder has: nothing completed" || no "8b lost: $o_lost"
[[ $(print -r -- "$c_refused" | grep -c /complete) == 1 ]] && print -r -- "$o_refused" | grep -q 'complete 43 -> 409' && ok "NEG a completion answered 409: logged, sent once" || no "8b 409: $o_refused"
print -r -- "$c_other" | grep /complete | grep -q "\"status\":\"failed\",\"error\":\"[^\"]*claimed outs=\[$OB\]" && ! print -r -- "$c_other" | grep -q '"status":"done"' &&
  ok "NEG the claim answers with another output's job: completed failed, never done" || no "8b other: $c_other"
# the failures: another output at the commit, malformed fields, a failed build, the host's lock, one pname at a time, eval off
rm -f "$W/fk/approve"; rows8 "$(ra evver 1 evver "$OG" "$M8")" "$(ra evfail 1 evfail "$OF" "$M8")" "$(ra evlock 1 evlock "$OL" "$M8")"; tk8 BUILDER_STATE=$W/st8f; print -r -- "$out" | sed 's/^/   8b /'
has "decline attr.evver: packages.x86_64-solaris.evver at .* the job wants $OG" && [[ $(b8 evver) == 0 && ! -e $(pe8 main "$M8" evver) ]] && ok "NEG the commit gives another output than the job names: declined, not built" || no "8b out: $(print -r -- "$out" | grep evver)"
[[ -n $(ls "$W/st8f/tried/" | grep 'evfail.*\.pub$') && -z $(ls "$W/st8f/tried/" | grep 'evlock.*\.pub$') && $(claims) == 0 ]] && ok "NEG a failed build is memo'd and not claimed; one that met another build's lock is not memo'd" || no "8b failed: $(ls "$W/st8f/tried")"
tk8 BUILDER_STATE=$W/st8f; has 'decline attr.evfail: its first publish was refused here' && has 'attr.evlock: first build of' && ok "NEG the next tick does not build the failed one again, and does build the locked one" || no "8b again: $(print -r -- "$out" | grep -E 'evfail|evlock')"
rows8 "$(ra x 1 'a/../b' "$OG" "$M8")" "$(ra x 1 '"x' "$OG" "$M8")" "$(ra 'x y' 1 gate "$OG" "$M8")" "$(ra x 1 gate '/nix/store/x y' "$M8")" "$(ra x 1 gate "$OG" main)" 2> /dev/null; sed 's/""x"/"\\"x"/' "$W/p8.json" > "$W/p8q.json"
r=$(BUILDER_EVAL=1 BUILDER_STATE=$W/st8a ksh93 "$S" plan "$W/p8q.json" "$HC/registry/recipes.tsv" 2>&1); [[ $(print -r -- "$r" | grep -c 'SKIP (a job by attr with a malformed') == 5 ]] && ok "NEG a malformed attr, pname, output or commit: SKIP (5 rows)" || no "8b malformed: $r"
rows8 "$(ra illumos-gate-proto 0.65.0 gate "$OG" "$M8" "")"; r=$(BUILDER_EVAL=1 BUILDER_STATE=$W/st8a ksh93 "$S" plan "$W/p8.json" /dev/null)
[[ $r == "illumos-gate-proto ATTR gate $OG $M8 0.65.0" ]] && ok "an empty field in the listing does not shift the ones after it" || no "8b empty: $r"
rows8 "$(ra evpair 1 evtwo "$O1" "$M8")" "$(ra evpair 1 evtwo2 "$O2" "$M8")"; tk8 BUILDER_STATE=$W/st8t BUILDER_JOBS=2 BUILDER_CORES=1 BUILDER_BUSY=0 BUILDER_NCPU=8 BUILDER_LOAD_MAX=auto
[[ $(b8 evtwo) == 1 && $(b8 evtwo2) == 0 ]] && has 'attr.evtwo2: another job for evpair is running' && tk8 BUILDER_STATE=$W/st8t && [[ $(b8 evtwo2) == 1 ]] && ok "two attrs of one pname never build at once; the second goes in the next tick" || no "8b pair: $out"
dr8() { rows8 "$(ra $1 1 $1 "$(pe8 main "$M8" $1)" "$M8")" "$(ra $1l 1 $1l "$(pe8 main "$M8" $1l)" "$M8")"; tk8 BUILDER_STATE=$2 BUILDER_JOBS=2 BUILDER_CORES=1 BUILDER_BUSY=0 BUILDER_NCPU=8 BUILDER_LOAD_MAX=auto; }
dr8 evdr $W/st8dr; [[ $(b8 evdr) == 1 ]] && has 'another output of .*-qb-evdr-.* is being gated by another job of this tick' && dr8 evdr $W/st8dr && [[ $(b8 evdr) == 1 ]] &&
  ok "two outputs of one derivation are never gated at once (they share its build log); the second goes in the next tick" || no "8b drv: $out"
rows8 "$JV"; tk8 BUILDER_STATE=$W/st8c BUILDER_TICK_SECS=0; has 'this tick has started jobs for 0 s' && ! has 'attr.evnover: ' && ok "past BUILDER_TICK_SECS a tick starts no job" || no "8b tick: $out"
# a submission whose output is served holds no slot, though its last known state is finalizing; one not served does
for x in "unserved:$OF" "served:$OG"; do x8=$W/st8i${x%%:*}; mkdir -p "$x8/pub"; printf 'sid-x\tt\tsha256:x\tfinalizing\t%s\n' "$(printf '%(%s)T' now)" > "$x8/pub/$(basename "${x#*:}")"
  rows8 "$(ra evcap 1 evcap "$(pe8 main "$M8" evcap)" "$M8")"; tk8 BUILDER_STATE=$x8 BUILDER_PUBLISH_SLOTS=1 BUILDER_PUBLISH_POLL=600; eval "n_${x%%:*}=\$(b8 evcap) o_${x%%:*}=\$out"; done
[[ $n_served == 1 ]] && ok "a served submission no tick has asked about holds no publish slot" || no "8b slot served: $o_served"
[[ $n_unserved == 0 ]] && print -r -- "$o_unserved" | grep -q 'attr.evcap: 1 submissions in flight, the cap' && ok "NEG one that is not served still holds its slot" || no "8b slot unserved: $o_unserved"
# a served submission no job asks about any more (a dependency): verified and cleared, once a whole tick has passed it by
sn8() { print -r -- "$out" | grep -c "$1"; }
rs8() { printf 'sid-x\tt\t%s\tfinalizing\t1\n' "$2" > "$x8/pub/${1##*/}"; touch -t 202601010000 "$x8/pub/${1##*/}" "$x8/tick"; }	# rs8 <out> <NarHash>: one from before the last tick
HG=$(sv7 "$OG"); x8=$W/st8s; mkdir -p "$x8/pub"; rows8 "$(row nosuch 1 nixpkgs)"
rs8 "$OG" "$HG"; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8
[[ -n $HG && $(sn8 "settled ${OG##*/}: served with this host's NarHash $HG") == 1 && ! -e $x8/pub/${OG##*/} && $(claims) == 0 ]] && ok "a served dependency nobody polls: NarHash compared, client-verified, its record cleared, nothing claimed" || no "8b settle: $out"
rs8 "$OG" sha256:other; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8
[[ $(sn8 "WARN: ${OG##*/} is served with $HG, this host submitted sha256:other") == 1 && ! -e $x8/pub/${OG##*/} ]] && ok "NEG served with another NarHash: a WARN, never 'settled'" || no "8b settle other: $out"
rs8 "$OG" "$HG"; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8 BUILDER_CACHE_KEY=bogus-1:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=
[[ $(sn8 'settled') == 0 && -s $x8/pub/${OG##*/} ]] && has 'the client check failed' && ok "NEG the client check fails: not settled, the record stays" || no "8b settle key: $out"
rs8 "$OG" "$HG"; touch "$x8/pub/${OG##*/}"; tk8 BUILDER_STATE=$x8; [[ $(sn8 settled) == 0 && -s $x8/pub/${OG##*/} ]] && ok "NEG a record written since the last tick began is left to its job" || no "8b settle new: $out"
rs8 "$OG" "$HG"; touch -t 202601020000 "$x8/tick"; printf 'gate\tmain\t%s\t%s\n' "$M8" "$OG" > "$x8/pub/eval.attr.gate"; rows8 "$JG"; tk8 BUILDER_STATE=$x8 BUILDER_SKIP=illumos-gate-proto
[[ $(sn8 settled) == 0 && -s $x8/pub/${OG##*/} ]] && ok "NEG a record an eval pin names is left to its job (it claims)" || no "8b settle pin: $out"
rows8 "$(row nosuch 1 nixpkgs)"; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8
has 'attr.gate: dropped its eval pin' && [[ $(sn8 "settled ${OG##*/}") == 1 && ! -e $x8/pub/${OG##*/} ]] && ok "the queue closed the job once its output was served: the pin goes, the output is still verified" || no "8b settle closed: $out"
rs8 "$OF" sha256:x; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8; [[ $(sn8 settled) == 0 && -s $x8/pub/${OF##*/} ]] && ok "NEG an output that is not served is not settled" || no "8b settle unserved: $out"
tk8 BUILDER_STATE=$W/st8e0 BUILDER_EVAL=0; [[ $(print -r -- "$c" | grep -c 'attrs=1') == 0 && $(print -r -- "$sl" | grep -c BEGIN) == 0 ]] && ! grep -q ATTR "$W/st8e0/plan" && ok "NEG BUILDER_EVAL=0: jobs by attr are not asked for" || no "8b eval 0: $c"
if [[ -n ${ATTR_BUILDER:-} ]]; then S=$ATTR_BUILDER
  rows8 "$(ra evpin2 1 evpin2 "$(pe8 main "$M8" evpin2)" "$M8")" "$(row evpin2 2 nixpkgs)"; tk8 BUILDER_STATE=$W/st8n; tk8 BUILDER_STATE=$W/st8n; has 'dropped its eval pin' && ok "NEG infra's unfixed diff: the job by pname drops the pin of the job by attr" || no "8b ATTR_BUILDER pin: $out"
  rows8 "$(ra illumos-gate-proto 0.65.0 gate "$OG" "$M8" "")"; r=$(BUILDER_EVAL=1 BUILDER_STATE=$W/st8a ksh93 "$S" plan "$W/p8.json" /dev/null)
  [[ $r != "illumos-gate-proto ATTR gate $OG $M8 0.65.0" ]] && ok "NEG infra's unfixed diff: an empty reasons field shifts the attr" || no "8b ATTR_BUILDER empty: $r"
  mkdir -p "$W/st8io/pub"; printf 'sid-x\tt\tsha256:x\tfinalizing\t%s\n' "$(printf '%(%s)T' now)" > "$W/st8io/pub/${OG##*/}"
  rows8 "$(ra evcap2 1 evcap2 "$(pe8 main "$M8" evcap2)" "$M8")"; tk8 BUILDER_STATE=$W/st8io BUILDER_PUBLISH_SLOTS=1 BUILDER_PUBLISH_POLL=600; S=$S8B
  [[ $(b8 evcap2) == 0 ]] && has 'evcap2: 1 submissions in flight, the cap' && ok "NEG infra's unfixed diff (and main's script): a served submission holds the slot" || no "8b ATTR_BUILDER slot: $out"
  x8=$W/st8so; mkdir -p "$x8/pub"; rows8 "$(row nosuch 1 nixpkgs)"; S=$ATTR_BUILDER; for i in 1 2; do rs8 "$OG" "$HG"; touch -t 202601020000 "$x8/tick"; tk8 BUILDER_STATE=$x8; done; S=$S8B
  [[ -s $x8/pub/${OG##*/} && $(sn8 settled) == 0 ]] && ok "NEG infra's unfixed diff (and main's script): a served dependency is never verified, its record stays" || no "8b ATTR_BUILDER settle: $out"
  S=$ATTR_BUILDER; dr8 evdq $W/st8dq; S=$S8B; [[ $(b8 evdq) == 2 ]] && ok "NEG infra's unfixed diff (and main's script): both outputs of one derivation are gated at once" || no "8b ATTR_BUILDER drv: $out"
else print "SKIP jobs by attr negative control: ATTR_BUILDER unset (not counted as a pass)"; fi
rm -f "$W/fk/approve"

# --- 10. fleet6: sshsig queue auth (R7), retries signed anew (R8), the egress registration (s3). Each request is checked
# by rebuilding the spec message HERE from what was sent ("<METHOD>\n<path>\n<sha256 hex of the body>\n<ts>\n", path = the
# URL's) and verifying its X-Solnix-Sig (base64 of the armored SSHSIG) with ssh-keygen -Y verify against the test key.
SK=$(whence -p ssh-keygen); rm -f "$W/qkey" "$W/qkey.pub"; ssh-keygen -q -t ed25519 -N '' -C qb-queue -f "$W/qkey" < /dev/null
print -r -- "qb $(cut -d' ' -f1,2 "$W/qkey.pub")" > "$W/qsigners"; print "{\"rows\":[$(row good 1 outdated)]}" > "$W/g9.json"
QA=http://queue.invalid/api/v1/build-queue	# the production path shape: /api/v1/build-queue/<id>/heartbeat
t9() { typeset s=$1; shift; find "$W/rq" -depth -delete 2> /dev/null; mkdir -p "$W/rq"; : > "$W/fk/log"
  out=$(env BUILDER_PATH="$W/fk:$PATH" FKREAL=$RC FKLOG=$W/fk/log FKREQ=$W/rq FKROWS=$W/g9.json BUILDER_API=$QA BUILDER_RECIPES=file://$W/g.tsv \
    BUILDER_CACHE=file://$W/cache BUILDER_FLAKE=$F BUILDER_LOAD_MAX=1000 BUILDER_STATE=$W/st9 BUILDER_PUBLISH_KEY=$W/qkey BUILDER_SSH_KEYGEN=$SK \
    BUILDER_RETRY_WAIT=1 BUILDER_AGENT=qbhost BUILDER_PUBLISH_ID=qbhost "$@" ksh93 "$s" "$t9c" 2>&1); c=$(<"$W/fk/log"); }
t9c=once
hv() { tr -d '\r' < "$1/hdr" 2> /dev/null | sed -n "s/^$2: //p"; }	# hv <request> <header>
rqs() { typeset i=0; while (( (i += 1) <= $(cat "$W/rq/n" 2> /dev/null || print 0) )); do print -r -- "$W/rq/$i"; done; }
sigok() {	# sigok <request>: its X-Solnix-Sig verifies over the spec message rebuilt from its URL path, body and X-Solnix-Timestamp
  typeset u=$(<"$1/url") ts=$(hv "$1" X-Solnix-Timestamp); [[ $ts == +([0-9]) ]] || return 1
  printf 'POST\n%s\n%s\n%s\n' "/${u#http://*/}" "$(digest -a sha256 "$1/body")" "$ts" > "$1/msg"
  hv "$1" X-Solnix-Sig | openssl base64 -d -A > "$1/sig" 2> /dev/null
  ssh-keygen -Y verify -f "$W/qsigners" -I qb -n solnix-build-queue -s "$1/sig" < "$1/msg" > /dev/null 2>&1; }
paths9() { for r in $(rqs); do u=$(<"$r/url"); u=${u#$QA}; print -n "${u#http://queue.invalid/api/v1} "; done; }
allsig() { typeset r n=0; for r in $(rqs); do sigok "$r" && [[ -z $(hv "$r" X-Solnix-Build) ]] || return 1; n=$((n + 1)); done; (( n >= 3 )); }
print BEARER-qb9 > "$W/bearer"
t9 "$S" BUILDER_QUEUE_AUTH=sshsig; print -r -- "$out" | sed 's/^/   9 /'
[[ $(paths9) == '/claim /42/heartbeat /42/complete ' ]] && allsig && has 'complete 42 -> 200' &&
  ok "sshsig: claim, heartbeat and complete each carry X-Solnix-Sig + X-Solnix-Timestamp over the spec bytes (path /api/v1/build-queue/...), no bearer" ||
  no "sshsig: $(paths9) $(for r in $(rqs); do print -n "[$(cat "$r/hdr" 2> /dev/null | cut -c1-40 | tr '\n' '|')] "; done)"
[[ $(<"$W/rq/1/body") == *'"pnames":["good"]'* ]] && ! grep -q BEARER-qb9 "$W"/rq/*/hdr && ok "sshsig: the bearer file is never read (its value is in no request)" || no "sshsig sent the bearer"
mu8 "$S" "$W/mut9m.sh" "qs=\$(printf '%s\\n%s\\n%s\\n%s\\n'" "qs=\$(printf '%s\\n%s\\n%s\\n%s'"
t9 "$W/mut9m.sh" BUILDER_QUEUE_AUTH=sshsig
! allsig && [[ -n $(hv "$W/rq/1" X-Solnix-Sig) ]] && ok "NEG mutant signing the message without its final newline: refused by the check (the check sees the bytes)" || no "mutant message passed"
rm -f "$W/bearer"; t9 "$S" BUILDER_QUEUE_AUTH=sshsig
[[ $(paths9) == '/claim /42/heartbeat /42/complete ' ]] && allsig && ok "sshsig with no bearer file at all: the key is the credential, claimed and completed" || no "sshsig no bearer: $(paths9)"
t9 "$S" BUILDER_QUEUE_AUTH=sshsig BUILDER_PUBLISH_KEY=$W/nokey
[[ ! -e $W/rq/n ]] && has 'dry run: no .*nokey' && ok "NEG sshsig, key unreadable: a dry run, nothing sent" || no "sshsig no key: $(paths9) $(print -r -- "$out" | grep -i 'dry run' | head -2)"
print BEARER-qb9 > "$W/bearer"; t9 "$S" BUILDER_QUEUE_AUTH=bearer
[[ $(paths9) == '/claim /42/heartbeat /42/complete ' && $(hv "$W/rq/2" X-Solnix-Build) == BEARER-qb9 ]] && ! egrep -qi 'X-Solnix-(Sig|Timestamp)' "$W"/rq/*/hdr &&
  ok "bearer: X-Solnix-Build on each request, no X-Solnix-Sig or X-Solnix-Timestamp" || no "bearer: $(cat "$W"/rq/*/hdr 2> /dev/null | cut -c1-30 | tr '\n' '|')"
t9 "$S"; [[ $(hv "$W/rq/1" X-Solnix-Build) == BEARER-qb9 && -z $(hv "$W/rq/1" X-Solnix-Sig) ]] && ok "the default (no BUILDER_QUEUE_AUTH): bearer, as before" || no "default auth"
t9 "$S" BUILDER_QUEUE_AUTH=both; n=0; for r in $(rqs); do sigok "$r" && [[ $(hv "$r" X-Solnix-Build) == BEARER-qb9 ]] && n=$((n + 1)); done
(( n == 3 )) && ok "both (the control for the two checks above): each request has the bearer AND a valid signature" || no "both: $n of 3"
# R8: a heartbeat answered 503 is retried with a new X-Solnix-Timestamp, so a new signature (ed25519 is deterministic: the
# same message gives the same bytes, which infra refuses as a replay); a mutant that keeps the ts resends the same bytes
rt9() { : > "$W/fail9"; t9 "$1" BUILDER_QUEUE_AUTH=sshsig FKFAIL=$W/fail9; h1=$W/rq/2 h2=$W/rq/3; }
rt9 "$S"; print -r -- "$out" | grep -E 'heartbeat|retry' | sed 's/^/   R /'
[[ $(paths9) == '/claim /42/heartbeat /42/heartbeat /42/complete ' ]] && sigok "$h1" && sigok "$h2" && (( $(hv "$h2" X-Solnix-Timestamp) > $(hv "$h1" X-Solnix-Timestamp) )) &&
  [[ $(hv "$h1" X-Solnix-Sig) != "$(hv "$h2" X-Solnix-Sig)" ]] && has 'queue POST /42/heartbeat -> 503: retry 1 in 1 s, signed anew' && has 'heartbeat 42 -> 200' &&
  ok "R8: a 503 heartbeat is retried signed anew: a later ts and another signature, both valid" || no "retry: $(paths9) $(print -r -- "$out" | grep -E 'retry|heartbeat')"
mu8 "$S" "$W/mut9t.sh" 'while aqs=$(printf '"'%(%s)T'"' now); (( aqs <= aqt )); do sleep 1; done; aqt=$aqs' '(( aqt )) || aqt=$(printf '"'%(%s)T'"' now)'
rt9 "$W/mut9t.sh"
[[ $(paths9) == '/claim /42/heartbeat /42/heartbeat /42/complete ' && $(hv "$h1" X-Solnix-Sig) == "$(hv "$h2" X-Solnix-Sig)" ]] && cmp -s "$h1/hdr" "$h2/hdr" &&
  ok "NEG mutant keeping the ts: the retry is byte-identical to the first try (the replay R8 refuses), so the check above can fail" || no "mutant ts: $(paths9)"
if [[ -n ${PRESIG_BUILDER:-} ]]; then t9 "$PRESIG_BUILDER" BUILDER_QUEUE_AUTH=sshsig
  ! allsig && grep -q BEARER-qb9 "$W/rq/1/hdr" && ok "NEG a builder before this change ($PRESIG_BUILDER), asked for sshsig: bearer only, no signature (fails the check)" || no "presig builder passed"
else print "SKIP sshsig negative control: PRESIG_BUILDER unset (not counted as a pass)"; fi
# s3 egress: exactly six keys; sig = armored SSHSIG (namespace solnix-builder) over the four lines; the first try's ip is
# TEST-NET-1, a 400 gives `seen`, re-signed once; the address is kept for the next run; a failure never fails the builder
egok() {	# egok <request> <ip>: six keys, the values, and the signature over the four-line message
  typeset b=$1/body ts; [[ $(jq -c 'keys' "$b") == '["ip","keyid","kind","sig","ts","version"]' ]] || return 1
  [[ $(jq -r '[.version, .kind, .keyid, .ip, (.ts|type)] | join(" ")' "$b") == "1 builder_egress qbhost $2 number" ]] || return 1
  ts=$(jq -r .ts "$b"); jq -j .sig "$b" > "$1/sig"; [[ $(head -1 "$1/sig") == '-----BEGIN SSH SIGNATURE-----' ]] || return 1
  printf 'solnix-builder-egress-v1\n%s\n%s\n%s\n' qbhost "$2" "$ts" | ssh-keygen -Y verify -f "$W/qsigners" -I qb -n solnix-builder -s "$1/sig" > /dev/null 2>&1; }
e9() { typeset r; t9c=egress; t9 "$1" BUILDER_EGRESS=1 BUILDER_STATE=$W/st9e BUILDER_EGRESS_WAIT=1 "${@:2}"; r=$?; t9c=once; return $r; }
mkdir -p "$W/st9e"; e9 "$S"; r=$?; print -r -- "$out" | sed 's/^/   E /'
(( r == 0 )) && [[ $(paths9) == '/builder/egress /builder/egress ' ]] && egok "$W/rq/1" 192.0.2.1 && egok "$W/rq/2" 198.51.100.7 &&
  [[ $(cut -d' ' -f2 "$W/st9e/egress") == 198.51.100.7 ]] && has 'egress: qbhost 198.51.100.7 -> 200 .*"registered"' &&
  ok "egress: six keys, signed over the four lines; 192.0.2.1 -> 400 seen 198.51.100.7 -> signed anew -> 200 registered, logged and kept" || no "egress: $(paths9) $out"
e9 "$S"; [[ $(paths9) == '/builder/egress ' ]] && egok "$W/rq/1" 198.51.100.7 && ok "egress again: the kept address first, one request" || no "egress 2: $(paths9)"
# egress1: at boot the first try runs before the DHCP lease and DNS (fleet12: curl 000 "Could not resolve host", then 6 h with
# none); not registered, it is tried again BUILDER_EGRESS_WAIT s later. curl writes no -o file on a 000: no earlier reply logged.
e9 "$S" FKE000=2; r=$?; print -r -- "$out" | sed 's/^/   D /'
(( r == 0 )) && [[ $(paths9) == '/builder/egress /builder/egress /builder/egress ' ]] && egok "$W/rq/3" 198.51.100.7 &&
  [[ $(print -r -- "$out" | grep -c -- '-> 000 curl: (6) Could not resolve host') == 2 ]] && ! has '-> 000 .*registered' &&
  has 'not registered \(try 2 of 10\): again in 1 s' && has 'egress: qbhost 198.51.100.7 -> 200 .*"registered"' &&
  [[ $(cut -d' ' -f1 "$W/st9e/egress") == $(jq -r .ts "$W/rq/3/body") ]] &&
  ok "egress with no DNS yet (fleet12's boot): 000 twice, tried again 1 s later, 200 registered and kept; a 000 logs no earlier reply" || no "egress 000: rc $r $(paths9) $out"
mu8 "$S" "$W/mut9s.sh" ': > "$egf.resp"' ':'	# the last reply (above) is a 200 "registered"
e9 "$W/mut9s.sh" FKE000=1; has '-> 000 .*registered' && ok "NEG mutant keeping the last reply: its 000 line logs the earlier \"registered\" (fleet12's log), so the check above can fail" || no "mutant resp: $out"
mu8 "$S" "$W/mut9r.sh" '(( (egk += 1) < BUILDER_EGRESS_TRIES )) || return 0' 'return 0'
e9 "$W/mut9r.sh" FKE000=2; [[ $(paths9) == '/builder/egress ' ]] && ! has '-> 200' && ok "NEG mutant without the retry: one 000, not registered (fleet12's boot), so the check above can fail" || no "mutant retry: $(paths9) $out"
e9 "$S" FKE500=1 BUILDER_EGRESS_TRIES=3; r=$?; (( r == 0 )) && has 'egress: qbhost 198.51.100.7 -> 500' && [[ $(paths9) == '/builder/egress /builder/egress /builder/egress ' ]] &&
  has 'not registered \(try 2 of 3\): again in 1 s' && ! has 'try 3 of' && ok "egress answered 500: tried BUILDER_EGRESS_TRIES (3) times in all, logged, rc 0 (never fails the builder)" || no "egress 500: rc $r $out"
e9 "$S" BUILDER_EGRESS=0; [[ ! -e $W/rq/n ]] && ok "NEG BUILDER_EGRESS=0 (not an identified builder): nothing sent" || no "egress off sent $(paths9)"
mu8 "$S" "$W/mut9e.sh" 'ts: $ts, sig: $sig}' 'ts: $ts, sig: $sig, agent: "x"}'
e9 "$W/mut9e.sh"; ! egok "$W/rq/1" 198.51.100.7 && [[ $(jq 'keys | length' "$W/rq/1/body") == 7 ]] && ok "NEG mutant with a seventh key: the six-key check fails" || no "mutant egress passed"
grep -q 'egress; egl=' "$S" && ok "the SMF loop registers egress at start and every BUILDER_EGRESS_SECS" || no "no egress in the loop"
rm -f "$W/bearer"
# --- 9. fleet5: a job listing several outputs of one drv (gcc 15.3.0: out and -lib; wave6: out and -debug). Each unserved one
# is first-published as its own submission, deps first; the job is claimed once every listed out is served, and completed once
# with the primary (the default output). Shapes: mlib out -> lib (gcc); mdev out -> lib, dev -> out (a later pass); mdbg out +
# a -debug with no refs; mserv -lib served already; mpri out served already; mrej -lib fails the gate (S4 names a host);
# msib -debug served from ANOTHER build (another NarHash); mprop -lib proposed (tier 1), approved on the next tick.
mkdir -p "$W/mflake"; cat > "$W/mflake/flake.nix" <<MF
{ outputs = { self }: let
    m = n: o: s: derivation { name = "qb-\${n}-${W##*/}"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; outputs = o;
      args = [ "-c" "echo building \${n}; \${s}" ]; };
    T = "${W##*/}";
  in { packages.x86_64-solaris = {
    mlib = m "mlib" [ "out" "lib" ] "echo mlib-lib-\${T} > \$lib; echo \$lib > \$out";
    mdev = m "mdev" [ "out" "lib" "dev" ] "echo mdev-lib-\${T} > \$lib; echo \$lib > \$out; echo \$out > \$dev";
    mdbg = m "mdbg" [ "out" "debug" ] "echo mdbg-\${T} > \$out; echo mdbg-debug-\${T} > \$debug";
    mserv = m "mserv" [ "out" "lib" ] "echo mserv-lib-\${T} > \$lib; echo \$lib > \$out";
    mpri = m "mpri" [ "out" "lib" ] "echo mpri-\${T} > \$out; echo mpri-lib-\${T} > \$lib";
    mrej = m "mrej" [ "out" "lib" ] "echo mrej-lib-\${T} built on floki > \$lib; echo \$lib > \$out";
    msib = m "msib" [ "out" "debug" ] "echo msib-\${T} > \$out; echo msib-debug-\${T} > \$debug";
    mprop = m "mprop" [ "out" "lib" ] "echo mprop-lib-\${T} > \$lib; echo \$lib > \$out";
  }; }; }
MF
MFL=path:$W/mflake; M9="mlib mdev mdbg mserv mpri mrej msib mprop"
nix eval --json "$MFL#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: builtins.listToAttrs (map (o: { name = o; value = d.${o}.outPath; }) d.outputs))' > "$W/mouts.json" 2> "$W/meval.err" ||
  no "fixture 9: $(tail -3 "$W/meval.err")"
mo9() { jq -r --arg a "$1" --arg o "${2:-out}" '.[$a][$o]' "$W/mouts.json"; }
for a in $M9; do for x in $(jq -r --arg a "$a" '.[$a] | keys[]' "$W/mouts.json"); do rec $a 1 y "$(mo9 $a $x)"; done; done >> "$W/p.tsv"
cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
ML=$(mo9 mlib lib) MO9=$(mo9 mlib) DL=$(mo9 mdev lib) DO=$(mo9 mdev) DD=$(mo9 mdev dev) GO=$(mo9 mdbg) GD=$(mo9 mdbg debug) SL=$(mo9 mserv lib) SO=$(mo9 mserv)
PL=$(mo9 mpri lib) PO=$(mo9 mpri) RL=$(mo9 mrej lib) RO=$(mo9 mrej) IO=$(mo9 msib) ID=$(mo9 msib debug) QL=$(mo9 mprop lib) QO=$(mo9 mprop)
# served by someone else before any tick: mserv's -lib and mpri's out (signed as published); msib's -debug with another NarHash
nix build --no-link "$MFL#packages.x86_64-solaris.mserv^*" "$MFL#packages.x86_64-solaris.mpri^*" >> "$W/fixture.log" 2>&1 &&
  nix copy --to "file://$W/hc" "$SL" "$PO" >> "$W/fixture.log" 2>&1 &&
  ( export XDG_CACHE_HOME=$W/fkst/x9; nix store sign --store "file://$W/hc" --key-file "$W/sk" "$SL" "$PO" ) >> "$W/fixture.log" 2>&1 &&
  [[ $DD == *-qb-mdev-*-dev && $ML == *-qb-mlib-*-lib && -n $(sv7 "$SL") && -n $(sv7 "$PO") ]] || no "fixture 9: ML=$ML DD=$DD $(tail -2 "$W/fixture.log")"
printf 'StorePath: %s\nNarHash: sha256:%s\n' "$ID" 0000000000000000000000000000000000000000000000000000 > "$W/hc/$(print -r -- "${ID#/nix/store/}" | cut -c1-32).narinfo"
bg9() { print -r -- "$sl" | grep -c "^BEGIN $1 "; }	# /begin count for exactly that path
ln9() { print -r -- "$sl" | grep -n "^BEGIN $1 " | head -1 | cut -d: -f1; }	# its /begin's line in the submitter log
dn9() { print -r -- "$c" | grep '/complete' | grep -c "\"status\":\"done\",\"version\":\"1\",\"nar_hash\":\"$(sv7 "$1")\",\"store_path\":\"$1\""; }
tk9() { tk7 FKROWS=$W/p9.json BUILDER_FLAKE=$MFL BUILDER_STATE=$W/st9 "$@"; }
print x > "$W/bearer"
# NEG control: origin/main's builder on the gcc shape picks out, builds, waits for -lib every tick, never offers -lib
if [[ -n ${F5_BUILDER:-} ]]; then S0=$S S=$F5_BUILDER; w9="mlib: $MO9 waits for its references to be served first: ${ML#/nix/store/}"
  r7 mlib > "$W/p9.json"; tk9 BUILDER_STATE=$W/st9o; o1=$out s1=$sl c1=$(claims); tk9 BUILDER_STATE=$W/st9o; o2=$out s2=$sl c2=$(claims)
  r7 mpri > "$W/p9.json"; tk9 BUILDER_STATE=$W/st9p BUILDER_PUBLISH=0; c3=$(cl7 mpri); S=$S0
  print -r -- "$o2" | grep ' mlib' | sed 's/^/   9o /'
  [[ $(print -r -- "$o1" | grep -cF "$w9") == 1 && $(print -r -- "$o2" | grep -cF "$w9") == 1 && -z $s1$s2 && $c1 == 0 && $c2 == 0 ]] &&
    ok "NEG origin/main's builder ($F5_BUILDER) loops on the gcc shape: each tick builds out and waits for -lib, never submits -lib, never claims" ||
    no "F5_BUILDER mlib: $(print -r -- "$o1" "$o2" | grep ' mlib') $s1 $s2"
  (( c3 == 1 )) && ok "NEG origin/main's builder without a publish key claims mpri though its -lib is unserved (the gap: infra claims once every listed out is served)" || no "F5_BUILDER mpri: $c3 claims"
else print "SKIP origin/main multi-output negative control: F5_BUILDER unset (not counted as a pass)"; fi
r7 mpri mlib > "$W/p9.json"; tk9 BUILDER_STATE=$W/st9z BUILDER_PUBLISH=0
[[ -z $sl && $(claims) == 0 ]] && has "decline mpri: $PO is served, its sibling output\(s\) ${PL#/nix/store/} not" && has "decline mlib: $MO9 is not served \(a first build" &&
  ok "NEG a host that may not publish declines a job whose drv has a listed out unserved (mpri: out served, -lib not): no claim" || no "publish 0: $(print -r -- "$out" | grep -E ' (mpri|mlib)') $sl"
r7 $M9 > "$W/p9.json"; tk9; print -r -- "$out" | sed 's/^/   9 /'; print -r -- "$sl" | grep -v '^BODY' | sed 's/^/   s /'
[[ $(bg9 "$ML") == 1 && $(bg9 "$MO9") == 1 ]] && (( $(ln9 "$ML") < $(ln9 "$MO9") )) && [[ $(cl7 mlib) == 1 && $(dn9 "$MO9") == 1 ]] &&
  ok "the gcc shape (out references -lib): -lib submitted first, then out, then one claim" || no "mlib: $(print -r -- "$out" | grep ' mlib')"
[[ $(bg9 "$DL") == 1 && $(bg9 "$DO") == 1 && $(bg9 "$DD") == 1 ]] && (( $(ln9 "$DL") < $(ln9 "$DO") && $(ln9 "$DO") < $(ln9 "$DD") )) &&
  has "mdev: $DD waits for its references to be served first: ${DO#/nix/store/}" && [[ $(cl7 mdev) == 1 && $(dn9 "$DO") == 1 ]] &&
  ok "three outputs (dev -> out -> lib): dev waits in the first pass, lib then out go, then dev in a later pass of the same tick; one claim" || no "mdev: $(print -r -- "$out" | grep ' mdev')"
[[ $(bg9 "$GD") == 1 && $(bg9 "$GO") == 1 && $(cl7 mdbg) == 1 && $(dn9 "$GO") == 1 ]] && ok "out + a -debug that references nothing: both published, one claim" || no "mdbg: $(print -r -- "$out" | grep ' mdbg')"
[[ $(bg9 "$SL") == 0 && $(bg9 "$SO") == 1 && $(cl7 mserv) == 1 && $(dn9 "$SO") == 1 ]] && ! print -r -- "$sl" | grep -q "paths=$SL" &&
  ok "-lib already served by someone else: only out is submitted, one claim" || no "mserv: $(print -r -- "$out" | grep ' mserv')"
[[ $(bg9 "$PL") == 1 && $(bg9 "$PO") == 0 && $(cl7 mpri) == 1 && $(dn9 "$PO") == 1 ]] && ! print -r -- "$sl" | grep -q "paths=$PO" &&
  ok "out already served by someone else: only -lib is submitted, then one claim" || no "mpri: $(print -r -- "$out" | grep ' mpri')"
! print -r -- "$c" | grep '/complete' | egrep -q '"store_path":"[^"]*-(lib|debug|dev)"' && [[ $(dn9 "$MO9") == 1 && $(dn9 "$DO") == 1 && $(dn9 "$PO") == 1 ]] && (( $(ln9 "$ML") < $(ln9 "$MO9") )) &&
  ok "each completion names the primary (out) and its served NarHash, though -lib was published first (mlib), dev last (mdev), out not at all (mpri)" || no "primary: $(print -r -- "$c" | grep '/complete')"
[[ $(bg9 "$RL") == 0 && $(bg9 "$RO") == 0 && $(cl7 mrej) == 0 ]] && ! print -r -- "$sl" | grep -q "paths=$RO" && has 'decline mrej: pre-submit-check.sh --leaf .*-lib rc=1 \([a-z,]*gate' &&
  ls "$W/st9/tried/" | grep -q 'qb-mrej-.*\.drv\^lib\.pub$' && ok "NEG a sibling refused at the gate (-lib names a host): the job declines, out is never offered, no claim" || no "mrej: $(print -r -- "$out" | grep ' mrej')"
[[ -z $(print -r -- "$sl" | grep 'qb-msib-') && $(cl7 msib) == 0 ]] && has "decline msib: cache.solnix.io serves its sibling $ID with sha256:0{52}, this host built sha256:" &&
  ls "$W/st9/tried/" | grep -q 'qb-msib-.*\.drv\^out\.pub$' && ok "NEG a served sibling of another build (-debug, another NarHash): out is never submitted, memo'd, no claim" || no "msib: $(print -r -- "$out" | grep ' msib')"
[[ $(bg9 "$QL") == 1 && $(bg9 "$QO") == 0 && $(cl7 mprop) == 0 && -s $W/st9/pub/${QL##*/} ]] && has "mprop: $QL is proposed \(sid-mprop-lib\)" &&
  has "mprop: $QO waits for its references to be served first: ${QL#/nix/store/}" && ok "tier 1: -lib proposed, out waits for it (not submitted), no claim, the proposal kept" || no "mprop: $(print -r -- "$out" | grep ' mprop')"
# tick 9B: the -lib proposal is approved; mrej's refusal stands
: > "$W/fk/approve"; r7 mrej mprop > "$W/p9.json"; tk9; print -r -- "$out" | sed 's/^/   9B /'; rm -f "$W/fk/approve"
[[ $(print -r -- "$sl" | grep -c 'status=sid-mprop-lib') == 1 && $(bg9 "$QL") == 0 && $(bg9 "$QO") == 1 && $(cl7 mprop) == 1 && $(dn9 "$QO") == 1 && ! -e $W/st9/pub/${QL##*/} ]] &&
  ok "the approved -lib proposal: polled by id on the next tick, then out submitted, one claim" || no "mprop B: $(print -r -- "$out" | grep ' mprop') $sl"
! has 'mrej: first build of' && has "held mrej: newest $RL refused here \(pre-submit-check" && [[ $(cl7 mrej) == 0 ]] && ! print -r -- "$sl" | grep -q 'qb-mrej-' &&
  ok "a refused sibling: the next tick declines the job before any build" || no "mrej B: $(print -r -- "$out" | grep ' mrej')"
rm -f "$W/bearer"
# --- 11. fleet8: a fixed build dir left by another build uid is the host's failure, never a memo'd refusal of the out. A first
# build leaves W=/var/tmp/srcpkg-<buildKey> 0700 as its nixbld uid; pre-submit's --check, as another uid, cannot remove it
# (dixa a64t openssl/sqlite, 2026-11-04: memo'd, 13 h blocked). The fixture's drvs use that W the way mk-src-pkg does (rm; mkdir
# -m 700; trap rm), and the `nice` wrapper plants a stale W (another uid's, 0700, holding a file) right after that drv's first
# build: inside the tick, past the tick-start sweep. BUILDER_WSWEEP is a wrapper that runs only the per-drv (keyed) sweep, so
# nothing else under this host's /var/tmp is touched. pubstale, pubsweep: GNU rm wording (store coreutils, copied into the fixture
# flake: an inputSrc, as drv-gate wants); pubheld: illumos rm wording (/usr/bin, the store's illumos-userland on solnix), and its
# owner runs a process (kept); pubstfl: a genuine DIFFERS whose log also names ANOTHER key's W (still memo'd).
if [[ $(/usr/bin/id -u) == 0 ]]; then
K11=$(printf '%04x' $RANDOM $RANDOM $RANDOM); KS=${K11}0001 KH=${K11}0002 KF=${K11}0003 KW=${K11}0004 KX=${K11}0005 KD=${K11}00ff
SWS=${WSWEEP:-$G/modules/config/community/solnix-wsweep.ksh} CU=${COREUTILS:-/nix/store/vfd9kp6r0f56iz8y73ab6vb0bf2d0890-coreutils-9.7}
[[ -e $CU ]] || nix-store -r "$CU" > /dev/null 2>&1
mkdir -p "$W/sflake/cu" "$W/swn" "$W/sws"; cp "$CU/bin/coreutils" "$W/sflake/cu/" && ln -s coreutils "$W/sflake/cu/rm" && ln -s coreutils "$W/sflake/cu/mkdir" || no "fixture 11: no coreutils at $CU"
cat > "$W/sflake/flake.nix" <<SF
{ outputs = { self }: let
    sw = n: k: rm: mk: body: derivation { name = "qb-\${n}-${W##*/}"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; buildKey = k;
      args = [ "-c" "W=/var/tmp/srcpkg-\${k}; \${rm} -r -f \"\$W\"; \${mk} -m 700 \"\$W\" || exit 1; trap 'cd /; \${rm} -r -f \"\$W\"' EXIT; cd \"\$W\"; echo building \${n}; \${body}" ]; };
    g = n: k: sw n k "\${./cu}/rm" "\${./cu}/mkdir";
  in { packages.x86_64-solaris = {
    pubstale = g "pubstale" "$KS" "echo stale-${W##*/} > \$out";
    pubsweep = g "pubsweep" "$KW" "echo sweep-${W##*/} > \$out";
    pubheld = sw "pubheld" "$KH" "/usr/bin/rm" "/usr/bin/mkdir" "echo held-${W##*/} > \$out";
    pubstfl = g "pubstfl" "$KF" "echo \"rm: cannot remove '/var/tmp/srcpkg-$KD': Permission denied (a test prints it)\"; echo \$RANDOM\$\$ > \$out";
    pubfail = g "pubfail" "$KX" "echo 'gmake: write error: No space left on device'; exit 1";
  }; }; }
SF
SFL=path:$W/sflake
nix eval --json "$SFL#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath)' > "$W/souts.json" 2> "$W/seval.err" || no "fixture 11: $(tail -3 "$W/seval.err")"
po11() { jq -r --arg a "$1" '.[$a]' "$W/souts.json"; }
for a in pubstale pubsweep pubheld pubstfl pubfail; do rec $a 1 y "$(po11 $a)"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
# nice, as fbuild calls it for the first build: build, then (SWPLANT=1) leave the W of each SWKEYS <name>:<key> being built, as
# another build uid (SWUID) would have left it
{ print '#!/bin/sh'; print '/usr/bin/nice "$@"; r=$?'
  print '[ -n "$SWPLANT" ] && for p in $SWKEYS; do case " $* " in *-qb-${p%%:*}-*) d=/var/tmp/srcpkg-${p#*:}; [ -e "$d" ] || { /usr/bin/mkdir -m 700 "$d" && echo left > "$d/src.tar" && /usr/bin/chown -R "${SWUID:-30999}:30000" "$d"; };; esac; done'
  print 'exit $r'; } > "$W/swn/nice"; chmod +x "$W/swn/nice"
# BUILDER_WSWEEP: only the keyed call (the per-drv sweep), logged; the tick-start call (one argument) does nothing here
{ print '#!/usr/bin/ksh93'; print "[[ \$# == 2 ]] || exit 0; print -r -- \"\$*\" >> $W/sws/calls; exec /usr/bin/ksh93 $SWS \"\$@\""; } > "$W/sws/wsweep"; chmod +x "$W/sws/wsweep"
tk11() { : > "$W/sws/calls"; tk7 BUILDER_PATH="$W/swn:$W/vp:$W/fk:$PATH" FKROWS=$W/p11.json BUILDER_FLAKE=$SFL "$@"; }
m11() { ls "$1/tried/" 2> /dev/null | grep -c "qb-$2-.*\.drv\^out\.pub$"; }
sweeps() { grep -c "^0 $1\$" "$W/sws/calls" 2> /dev/null; }
wq() { [[ -e /var/tmp/srcpkg-$1 ]] && print kept || print gone; }
cw() { typeset k; for k in "$@"; do [[ -e /var/tmp/srcpkg-$k ]] && find "/var/tmp/srcpkg-$k" -depth -delete; done; }
print x > "$W/bearer"; r7 pubstale > "$W/p11.json"
# NEG control: origin/main's builder memos the stale-W failure, and its next tick declines the out before any build
if [[ -n ${F8_BUILDER:-} ]]; then S0=$S S=$F8_BUILDER
  tk11 BUILDER_STATE=$W/st11o SWPLANT=1 SWKEYS=pubstale:$KS BUILDER_WSWEEP=$W/sws/wsweep; o1=$out c1=$(cl7 pubstale); m1=$(m11 "$W/st11o" pubstale); cw $KS
  tk11 BUILDER_STATE=$W/st11o BUILDER_WSWEEP=$W/sws/wsweep; o2=$out c2=$(cl7 pubstale); S=$S0
  print -r -- "$o1"$'\n'"$o2" | grep ' pubstale' | sed 's/^/   11o /'
  (( m1 == 1 && c1 == 0 && c2 == 0 )) && print -r -- "$o1" | grep -q 'decline pubstale: pre-submit-check.sh --leaf .* rc=1 (check' &&
    print -r -- "$o2" | grep -q 'decline pubstale: .*first publish was refused here' && ! print -r -- "$o2" | grep -q 'pubstale: first build of' &&
    ok "NEG origin/main's builder ($F8_BUILDER): a stale W of another uid fails --check, memo'd as the out's refusal; the next tick declines it unbuilt" ||
    no "F8_BUILDER: memo $m1, claims $c1 $c2: $(print -r -- "$o1"$'\n'"$o2" | grep ' pubstale')"
else print "SKIP origin/main stale-W negative control: F8_BUILDER unset (not counted as a pass)"; fi
# 11A, no sweep (BUILDER_WSWEEP unset): the stale W fails --check; not memo'd, nothing submitted or claimed. pubstfl: a DIFFERS.
r7 pubstale pubheld pubstfl > "$W/p11.json"
tk11 BUILDER_STATE=$W/st11 SWPLANT=1 "SWKEYS=pubstale:$KS pubheld:$KH" BUILDER_WSWEEP=; print -r -- "$out" | grep -E ' pub(stale|held|stfl)' | sed 's/^/   11A /'
grep -q '^  check: FAIL (error: builder for ' "$W/st11/tried/"*qb-pubstale-*.presubmit && ! grep -q "srcpkg-$KS" "$W/st11/tried/"*qb-pubstale-*.presubmit &&
  ok "the stale W fails pre-submit's --check, whose .presubmit keeps only 'error: builder ... failed', not the W (so the builder reads nix log)" ||
  no "11A presubmit: $(grep check: "$W/st11/tried/"*qb-pubstale-*.presubmit 2>&1)"
for a in "pubstale:cannot remove '/var/tmp/srcpkg-$KS': Permission denied" "pubheld:/var/tmp/srcpkg-$KH: Permission denied"; do x=${a%%:*}
  (( $(m11 "$W/st11" $x) == 0 && $(cl7 $x) == 0 && $(begun $x) == 0 )) && has "decline $x: the host, not the out, failed pre-submit-check.sh --leaf .*${a#*:}" &&
    ! has "held $x" && ok "$x: a stale W of another uid fails --check: the host's failure (${a#*:}), not memo'd (not held), nothing submitted or claimed" ||
    no "11A $x: memo $(m11 "$W/st11" $x): $(print -r -- "$out" | grep " $x")"
done
(( $(m11 "$W/st11" pubstfl) == 1 && $(begun pubstfl) == 0 )) && has 'decline pubstfl: pre-submit-check.sh --leaf .* rc=1 \(check' &&
  ok "NEG a genuine DIFFERS whose log names ANOTHER key's W ($KD): still memo'd, never submitted" || no "11A pubstfl: $(print -r -- "$out" | grep ' pubstfl')"
# mutants: one that reads only .presubmit (no nix log), one whose W pattern is not anchored on the drv's own buildKey
mu8 "$S" "$W/mut11a.sh" '[[ -z $fy && -n $x && ,$w, == *,check,* ]] && fy=' ': || fy='
mu8 "$S" "$W/mut11b.sh" '+-${x}['"'"'\"]?[:;] (Permission denied|File exists)' '+-[0-9a-f]+'"'"'?: Permission denied'
cw $KS; r7 pubstale > "$W/p11.json"; S0=$S S=$W/mut11a.sh; tk11 BUILDER_STATE=$W/st11ma SWPLANT=1 SWKEYS=pubstale:$KS BUILDER_WSWEEP=; S=$S0
! cmp -s "$S" "$W/mut11a.sh" && (( $(m11 "$W/st11ma" pubstale) == 1 )) && ok "NEG a mutant that reads only .presubmit memos the stale-W failure (the nix log read is what saves it)" ||
  no "mut11a: memo $(m11 "$W/st11ma" pubstale): $(print -r -- "$out" | grep ' pubstale')"
r7 pubstfl > "$W/p11.json"; S0=$S S=$W/mut11b.sh; tk11 BUILDER_STATE=$W/st11mb BUILDER_WSWEEP=; S=$S0
! cmp -s "$S" "$W/mut11b.sh" && (( $(m11 "$W/st11mb" pubstfl) == 0 )) && has 'decline pubstfl: the host, not the out' &&
  ok "NEG a mutant matching any key's W calls the DIFFERS a host failure (never memo'd: rebuilt every tick); anchored on the drv's own key, it memos" ||
  no "mut11b: memo $(m11 "$W/st11mb" pubstfl): $(print -r -- "$out" | grep ' pubstfl')"
# 11B: the next tick of 11A's state dir, the stale W (mut11a's) still there: the per-drv sweep before --check removes it; published
r7 pubstale > "$W/p11.json"; [[ $(wq $KS) == kept ]] || no "11B: no stale W before the tick"
tk11 BUILDER_STATE=$W/st11 BUILDER_WSWEEP=$W/sws/wsweep; print -r -- "$out" | grep ' pubstale' | sed 's/^/   11B /'
(( $(sweeps $KS) == 1 && $(begun pubstale) == 1 && $(cl7 pubstale) == 1 )) && has "pubstale: solnix-wsweep: removing stale /var/tmp/srcpkg-$KS \(uid 30999, no process of uid 30999 runs\)" &&
  has 'pubstale: published .*an 8UNr-only client verified it' && [[ $(wq $KS) == gone ]] &&
  ok "the next tick passes: the per-drv sweep removes the W (whatever its age), --check SAME, published, claimed" || no "11B: sweeps $(sweeps $KS): $(print -r -- "$out" | grep ' pubstale')"
# 11C: the W is left INSIDE the tick, after the first build (the dixa shape), and its owner runs no process: swept, published
r7 pubsweep > "$W/p11.json"; tk11 BUILDER_STATE=$W/st11c SWPLANT=1 SWKEYS=pubsweep:$KW BUILDER_WSWEEP=$W/sws/wsweep
print -r -- "$out" | grep ' pubsweep' | sed 's/^/   11C /'
(( $(sweeps $KW) == 1 && $(begun pubsweep) == 1 && $(cl7 pubsweep) == 1 && $(m11 "$W/st11c" pubsweep) == 0 )) && has "pubsweep: solnix-wsweep: removing stale /var/tmp/srcpkg-$KW" &&
  ok "a W left inside the tick (after the first build, past the tick-start sweep): swept before --check, published in the same tick" || no "11C: $(print -r -- "$out" | grep ' pubsweep')"
# 11D: the W's owner runs a process (a live build, as far as root can tell): the sweep keeps it; --check fails, not memo'd
cw $KH; r7 pubheld > "$W/p11.json"
"$GP" -c 'import os, time; os.setgid(30000); os.setuid(30998); time.sleep(900)' & HOLD=$!; sleep 2
tk11 BUILDER_STATE=$W/st11d SWPLANT=1 SWKEYS=pubheld:$KH SWUID=30998 BUILDER_WSWEEP=$W/sws/wsweep; print -r -- "$out" | grep ' pubheld' | sed 's/^/   11D /'
(( $(sweeps $KH) == 1 && $(m11 "$W/st11d" pubheld) == 0 && $(cl7 pubheld) == 0 && $(begun pubheld) == 0 )) && [[ $(wq $KH) == kept ]] &&
  has "pubheld: solnix-wsweep: keeping /var/tmp/srcpkg-$KH \(uid 30998 runs a process" && has 'decline pubheld: the host, not the out' &&
  ok "the W's owner runs a process: the sweep keeps it (never a dir a live build may use); declined, not memo'd" || no "11D: $(print -r -- "$out" | grep ' pubheld')"
# 11E: that process ended: the next tick sweeps the W and publishes
kill $HOLD; wait $HOLD 2> /dev/null; tk11 BUILDER_STATE=$W/st11d BUILDER_WSWEEP=$W/sws/wsweep; print -r -- "$out" | grep ' pubheld' | sed 's/^/   11E /'
(( $(begun pubheld) == 1 && $(cl7 pubheld) == 1 )) && has "pubheld: solnix-wsweep: removing stale /var/tmp/srcpkg-$KH" && [[ $(wq $KH) == gone ]] &&
  ok "its owner's process gone: the next tick sweeps the W and publishes" || no "11E: $(print -r -- "$out" | grep ' pubheld')"
# 11F: a DIFFERS with the sweep on is memo'd too (the sweep ran; the check still differs)
r7 pubstfl > "$W/p11.json"; tk11 BUILDER_STATE=$W/st11f BUILDER_WSWEEP=$W/sws/wsweep
(( $(sweeps $KF) == 1 && $(m11 "$W/st11f" pubstfl) == 1 && $(begun pubstfl) == 0 )) && ok "NEG a genuine DIFFERS with the sweep on: memo'd, never submitted" || no "11F: $(print -r -- "$out" | grep ' pubstfl')"
# 11G (bld2): a failed first build (ENOSPC here; or killed: no EXIT trap) leaves its W, its owner idle now: swept by key at once
# (desk11 llvm-clang "rm: cannot remove ... Permission denied", melody nodejs 18 GB), not left for a later tick's age sweep
r7 pubfail > "$W/p11.json"
if [[ -n ${BLD2_BUILDER:-} ]]; then cw $KX; S0=$S S=$BLD2_BUILDER; tk11 BUILDER_STATE=$W/st11go SWPLANT=1 SWKEYS=pubfail:$KX BUILDER_WSWEEP=$W/sws/wsweep; S=$S0
  (( $(sweeps $KX) == 0 )) && [[ $(wq $KX) == kept ]] && has 'decline pubfail: the first build of ' &&
    ok "NEG origin/main's builder: the failed first build's W stays (the next build of the drv, as another uid, cannot remove it)" || no "BLD2 11G: $(print -r -- "$out" | grep ' pubfail')"
else print "SKIP origin/main failed-build sweep negative control: BLD2_BUILDER unset (not counted as a pass)"; fi
cw $KX; tk11 BUILDER_STATE=$W/st11g SWPLANT=1 SWKEYS=pubfail:$KX BUILDER_WSWEEP=$W/sws/wsweep; print -r -- "$out" | grep ' pubfail' | sed 's/^/   11G /'
(( $(sweeps $KX) == 1 && $(m11 "$W/st11g" pubfail) == 0 && $(begun pubfail) == 0 )) && [[ $(wq $KX) == gone ]] &&
  has "pubfail: solnix-wsweep: removing stale /var/tmp/srcpkg-$KX" && has 'decline pubfail: the first build of .*: the host or an input' &&
  ok "a failed first build's W (another uid's, owner idle): swept by its key right after, not memo'd (ENOSPC: the host's)" || no "11G: sweeps $(sweeps $KX) $(wq $KX): $(print -r -- "$out" | grep ' pubfail')"
cw $KS $KH $KF $KW $KX $KD; rm -f "$W/bearer"
else print "SKIP section 11 (stale fixed build dirs): needs root, to own a dir as another uid (not counted as a pass)"; fi
# --- 12. fleet9: newest row first (infra 2026-11-05 s3, and the A2 deadlock on aarch64). Repo12: main F1 (every attr at batch b1)
# + C1 (b1's rows) + H (head: a README; it evaluates b1, as dixi's main does W12's older rows); branch w: F2 (b2, and the dp* attrs
# that reference a dz* at b2) + C2 (b2's rows). The listing's rows carry commit C2, as infra fills rows[].commit with the newest
# batch's. Served before any tick: every b1 out, nfb's b2 (real) and ncr's b2 (a narinfo: served, but its dry run needs an input
# nobody has). The dz* b2 outs are built here and not served (A2: dixa built the batch). nho's b2 names a host (a genuine gate
# FAIL); nsu's b2 row names an out no commit evaluates to.
print x > "$W/bearer"; R12=$W/repo12; mkdir -p "$R12/docs/registry"; g12() { git -C "$R12" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
cat > "$W/f12.tmpl" <<'F12'
{ outputs = { self }: let
    mk = name: script: derivation { inherit name; system = "x86_64-solaris"; builder = "/usr/bin/bash"; args = [ "-c" script ]; };
    t = n: mk "qb-${n}-@B@-@TAG@" "echo building ${n}; echo ${n}-@B@-@TAG@ > $out";
    p = n: z: mk "qb-${n}-@B@-@TAG@" "echo building ${n}; echo ${z} > $out";
    zs = { dza = t "dza"; dzb = t "dzb"; dzc = t "dzc"; dzd = t "dzd"; dze = t "dze"; };
  in { packages.x86_64-solaris = zs // { nfa = t "nfa"; nfb = t "nfb"; nsu = t "nsu";
    ncr = if "@B@" == "b1" then t "ncr" else mk "qb-ncr-@B@-@TAG@" "read x < ${t "ncrdep"}; echo $x > $out";
    nho = if "@B@" == "b1" then t "nho" else mk "qb-nho-@B@-@TAG@" "echo building nho; echo nho-@TAG@ built on floki > $out";
    @DP@
  }; }; }
F12
pf12() { sed -e "s|@B@|$1|g" -e "s|@TAG@|${W##*/}|g" -e "s|@DP@|${2:-}|" "$W/f12.tmpl" > "$R12/flake.nix"; g12 add -A; }
e12() { nix eval --raw "git+file://$R12?rev=$1#packages.x86_64-solaris.$2.$3" 2> /dev/null; }
A12="nfa nfb ncr nho nsu dza dzb dzc dzd dze" P12="dpa dpb dpc dpd1 dpd2 dpe1 dpe2"; typeset -A O1 O2 D2
g12 init -b main; pf12 b1; g12 commit -m F1; x=$(git -C "$R12" rev-parse HEAD); for a in $A12; do O1[$a]=$(e12 "$x" $a outPath); done
{ print -r -- "$H"; for a in $A12; do rec $a 1 y "${O1[$a]}"; done; } > "$R12/docs/registry/recipes.tsv"; g12 add -A; g12 commit -m C1; C1=$(git -C "$R12" rev-parse HEAD)
g12 checkout -b w; pf12 b2 'dpa = p "dpa" zs.dza; dpb = p "dpb" zs.dzb; dpc = p "dpc" zs.dzc; dpd1 = p "dpd1" zs.dzd; dpd2 = p "dpd2" zs.dzd; dpe1 = p "dpe1" zs.dze; dpe2 = p "dpe2" zs.dze;'
g12 commit -m F2; x=$(git -C "$R12" rev-parse HEAD); for a in $A12 $P12; do O2[$a]=$(e12 "$x" $a outPath) D2[$a]=$(e12 "$x" $a drvPath); done
O2[nsu]=/nix/store/00000000000000000000000000000000-qb-nsu-b2	# a row no commit evaluates to
for a in $A12 $P12; do rec $a 1 y "${O2[$a]}"; done >> "$R12/docs/registry/recipes.tsv"; g12 add -A; g12 commit -m C2; C2=$(git -C "$R12" rev-parse HEAD)
g12 checkout main; print h > "$R12/README"; g12 add -A; g12 commit -m H; H12=$(git -C "$R12" rev-parse HEAD)
{ for a in $A12; do rec $a 1 y "${O1[$a]}"; done; for a in $A12 $P12; do rec $a 1 y "${O2[$a]}"; done; } >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
nix build --no-link "git+file://$R12?rev=$C1#packages.x86_64-solaris."{nfa,nfb,ncr,nho,nsu,dza,dzb,dzc,dzd,dze} \
  "git+file://$R12?rev=$C2#packages.x86_64-solaris."{nfb,dza,dzb,dzc,dzd,dze} >> "$W/fixture.log" 2>&1 &&
  nix copy --to "file://$W/hc" $(for a in $A12; do print -r -- "${O1[$a]}"; done) "${O2[nfb]}" >> "$W/fixture.log" 2>&1 &&
  ( export XDG_CACHE_HOME=$W/fkst/x12; nix store sign --store "file://$W/hc" --key-file "$W/sk" $(for a in $A12; do print -r -- "${O1[$a]}"; done) "${O2[nfb]}" ) >> "$W/fixture.log" 2>&1 &&
  [[ -n $C1 && -n $C2 && -n $H12 && ${O1[nfa]} != "${O2[nfa]}" && ${O2[dpa]} == *-qb-dpa-b2-* && -n $(sv7 "${O1[dza]}") && -z $(sv7 "${O2[dza]}") && -e ${O2[dza]} ]] ||
  no "fixture 12: C1=$C1 C2=$C2 nfa=${O1[nfa]} ${O2[nfa]} $(tail -2 "$W/fixture.log")"
printf 'StorePath: %s\nNarHash: %s\n' "${O2[ncr]}" "$GH" > "$W/hc/$(print -r -- "${O2[ncr]#/nix/store/}" | cut -c1-32).narinfo"
r12() { typeset s= a; for a; do s="$s${s:+,}$(rc $a "$C2")"; done; print "{\"rows\":[$s]}"; }	# rows[].commit = C2, the newest batch's
tk12() { tk7 FKROWS=$W/p12.json BUILDER_FLAKE="git+file://$R12?ref=main" "$@"; }
cd12() { print -r -- "$c" | grep '/complete' | grep -c "\"store_path\":\"$1\""; }	# completions naming that out
# NEG control: origin/main's builder votes the older rows (b1) and sends the listing's commit; A2: dpa waits on dza's b2 forever
if [[ -n ${F9_BUILDER:-} ]]; then r12 nfa nfb ncr dza dpa > "$W/p12.json"; S0=$S S=$F9_BUILDER; tk12 BUILDER_STATE=$W/st12o; S=$S0
  print -r -- "$out" | grep -E ' (nfa|nfb|ncr|dza|dpa)[: ]' | sed 's/^/   12o /'
  [[ $(cd12 "${O1[nfa]}") == 1 && $(cd12 "${O1[nfb]}") == 1 && $(cd12 "${O2[nfa]}") == 0 && $(cd12 "${O2[nfb]}") == 0 ]] &&
    ok "NEG origin/main's builder ($F9_BUILDER): votes the older row's out (nfa b1 though b2 is unserved, nfb b1 though b2 is served)" || no "F9 older: $(print -r -- "$c" | grep complete)"
  [[ $(cm8 "${O1[ncr]}" "$C2") == 1 ]] && ok "NEG origin/main's builder: the vote on ncr's b1 out carries the listing's commit C2 (the newest batch's), not C1" || no "F9 crev: $(print -r -- "$c" | grep complete)"
  [[ $(cd12 "${O1[dza]}") == 1 && $(cl7 dpa) == 0 && -z $(print -r -- "$sl" | grep '^BEGIN') ]] && has "dpa: ${O2[dpa]} waits for its references to be served first: ${O2[dza]#/nix/store/}" &&
    ok "NEG origin/main's builder, the A2 shape: zlib (dza) voted on its older out, pcre2 (dpa) waits for dza's newest row, nothing published" || no "F9 A2: $(print -r -- "$out" | grep -E ' (dza|dpa)')"
else print "SKIP origin/main newest-first negative control: F9_BUILDER unset (not counted as a pass)"; fi
# 12z: a host that may not publish (BUILDER_PUBLISH=0)
r12 nfa nfb ncr nho > "$W/p12.json"; tk12 BUILDER_STATE=$W/st12z BUILDER_PUBLISH=0; print -r -- "$out" | grep -E ' (nfa|nfb|ncr|nho)[: ]' | sed 's/^/   12z /'
has "decline nfa: ${O2[nfa]} is not served \(a first build .*\[${C2:0:12}\]: the job waits for it \(no vote on an older row\)" && [[ $(cl7 nfa) == 0 && $(cd12 "${O1[nfa]}") == 0 ]] &&
  ok "NEG strict: the newest row's out unserved and this host may not publish: declined (it waits), the older served row never voted" || no "12z nfa: $(print -r -- "$out" | grep ' nfa')"
[[ $(cm8 "${O2[nfb]}" "$C2") == 1 && $(cd12 "${O1[nfb]}") == 0 ]] && has "nfb: rebuilt ${O2[nfb]} here, identical" &&
  ok "the newest row's out served: the vote is on the newest (nfb b2), with its commit C2" || no "12z nfb: $(print -r -- "$out" | grep ' nfb')"
[[ $(cm8 "${O1[ncr]}" "$C1") == 1 && $(cm8 "${O1[ncr]}" "$C2") == 0 ]] && has "ncr: candidate head .*skipped: the dry run would build 1 .*\[${C2:0:12}\]" &&
  ok "crev: the newest (served) cannot be rebuilt here, so the older row's out is voted (at head), sent with the commit of that out's row (C1: the same drv as head's), not the listing's C2" || no "12z ncr: $(print -r -- "$c" | grep complete) $(print -r -- "$out" | grep ' ncr')"
# 12p: a host that may publish. nho's newest is refused at the gate: held; nsu's newest is not evaluated: it waits; A2: dza then dpa
r12 nfa nho nsu dza dpa > "$W/p12.json"; tk12 BUILDER_STATE=$W/st12p; print -r -- "$out" | grep -E ' (nfa|nho|nsu|dza|dpa)[: ]' | sed 's/^/   12p /'
[[ $(bg9 "${O2[nfa]}") == 1 && $(cm8 "${O2[nfa]}" "$C2") == 1 && $(cd12 "${O1[nfa]}") == 0 ]] && has "nfa: published ${O2[nfa]}" &&
  ok "newest first: nfa's newest row's out (b2, unserved) is first-published, claimed and completed with it and C2; the older b1 never voted" || no "12p nfa: $(print -r -- "$out" | grep ' nfa')"
has "held nho: newest ${O2[nho]} refused here \(pre-submit-check.sh --leaf failed: [a-z,]*gate" && [[ $(cl7 nho) == 0 && $(cd12 "${O1[nho]}") == 0 ]] &&
  ok "a genuine refusal of the newest (publish-gate FAIL): logged 'held nho: newest <out> refused here (...)', no vote on the older, no claim" || no "12p nho: $(print -r -- "$out" | grep ' nho')"
has "decline nsu: the newest row's ${O2[nsu]} is not served, and no commit here evaluates to it" && [[ $(cl7 nsu) == 0 ]] &&
  ok "NEG the newest row's out evaluates at no commit here: declined (it waits), the older served row never voted" || no "12p nsu: $(print -r -- "$out" | grep ' nsu')"
[[ $(bg9 "${O2[dza]}") == 1 && $(bg9 "${O2[dpa]}") == 1 && $(cd12 "${O1[dza]}") == 0 && $(cl7 dza) == 1 && $(cl7 dpa) == 1 ]] && (( $(ln9 "${O2[dza]}") < $(ln9 "${O2[dpa]}") )) &&
  [[ $(cm8 "${O2[dza]}" "$C2") == 1 ]] && ok "A2: zlib's newest row (dza b2) is first-published and completed with it, never the older out; pcre2 (dpa, references it) is published after it" ||
  no "12p A2: $(print -r -- "$out" | grep -E ' (dza|dpa)')"
r12 nho > "$W/p12.json"; tk12 BUILDER_STATE=$W/st12p
has "held nho: newest ${O2[nho]} refused here \(pre-submit-check" && ! has 'nho: first build of' && ! has 'nho: rebuilding' && [[ $(cl7 nho) == 0 ]] &&
  ok "the next tick: held again before any build (a human fixes or retires the row; infra lists 'held ')" || no "12p2 nho: $(print -r -- "$out" | grep ' nho')"
# 12b: deps first. dpb's only job (dzb's job was closed by an older builder's vote: no dzb row in the listing) needs dzb's b2
r12 dpb > "$W/p12.json"; w12="dpb: ${O2[dpb]} waits for its references to be served first: ${O2[dzb]#/nix/store/}"
if [[ -n ${F9_BUILDER:-} ]]; then S0=$S S=$F9_BUILDER; tk12 BUILDER_STATE=$W/st12bo; S=$S0
  print -r -- "$out" | grep -qF "$w12" && [[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(cl7 dpb) == 0 ]] &&
    ok "NEG origin/main's builder: dpb waits for dzb's newest row forever (no job lists it), nothing published" || no "F9 dpb: $(print -r -- "$out" | grep ' dpb')"
else print "SKIP origin/main deps-first negative control: F9_BUILDER unset (not counted as a pass)"; fi
mu8 "$S" "$W/mut12b.sh" 'fdep "$1" "$gr" &&' 'false &&'; S0=$S S=$W/mut12b.sh; tk12 BUILDER_STATE=$W/st12bm; S=$S0
! cmp -s "$S" "$W/mut12b.sh" && print -r -- "$out" | grep -qF "$w12" && [[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(cl7 dpb) == 0 ]] &&
  ok "NEG a mutant without deps first: dpb waits, nothing published (so the pass below is fdep's)" || no "mut12b: $(print -r -- "$out" | grep ' dpb')"
tk12 BUILDER_STATE=$W/st12b; print -r -- "$out" | grep ' dpb' | sed 's/^/   12b /'
has "dpb: deps first: first-publishing its reference ${O2[dzb]}" && [[ $(bg9 "${O2[dzb]}") == 1 && $(bg9 "${O2[dpb]}") == 1 && $(cl7 dpb) == 1 && $(cl7 dzb) == 0 ]] &&
  (( $(ln9 "${O2[dzb]}") < $(ln9 "${O2[dpb]}") )) && ok "deps first: dpb's unserved reference (dzb's newest row, no job) is first-published in the same tick, then dpb; one claim (dpb)" ||
  no "12b: $(print -r -- "$out" | grep ' dpb') $(print -r -- "$sl" | grep BEGIN)"
# 12c: the reference was refused here (memo'd): held, never published
mkdir -p "$W/st12c/tried"; print -r -- "pre-submit-check.sh --leaf failed: gate (a test memo)" > "$W/st12c/tried/${D2[dzc]##*/}^out.pub"
r12 dpc > "$W/p12.json"; tk12 BUILDER_STATE=$W/st12c
has "held dpc: its reference ${O2[dzc]} refused here \(pre-submit-check.sh --leaf failed: gate \(a test memo\)\)" && [[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(cl7 dpc) == 0 ]] &&
  ok "deps first never publishes a reference refused here: 'held dpc: its reference <out> refused here (...)', nothing submitted" || no "12c: $(print -r -- "$out" | grep ' dpc')"
# 12d: two jobs of one tick need the same reference (dzd's b2); its submission is slow (FKSLOWSUB), so the second job meets it
j12="BUILDER_JOBS=2 BUILDER_BUSY=0 BUILDER_NCPU=4 BUILDER_CORES=1 BUILDER_LOAD_MAX=auto"
r12 dpd1 dpd2 > "$W/p12.json"; tk12 BUILDER_STATE=$W/st12d $j12 FKSLOWSUB=20; s12=$sl k12=$(( $(cl7 dpd1) + $(cl7 dpd2) )); print -r -- "$out" | grep -E ' dpd[12]' | sed 's/^/   12d /'
[[ $(bg9 "${O2[dzd]}") == 1 && $k12 == 1 ]] && has "dpd[12]: ${O2[dzd]#/nix/store/} is being published by another job of this tick" &&
  ok "two jobs need one reference: one /begin for it (the per-out lock), the other job meets the lock; one of the two published" || no "12d: $(print -r -- "$s12" | grep BEGIN) $(print -r -- "$out" | grep -E 'dpd|lock|another job')"
tk12 BUILDER_STATE=$W/st12d $j12; n12=$(print -r -- "$s12"$'\n'"$sl" | grep -c "^BEGIN .*-qb-dpd[12]-")
[[ $(bg9 "${O2[dzd]}") == 0 && $n12 == 2 && $(cl7 dpd1) == 1 && $(cl7 dpd2) == 1 ]] && ok "the next tick: the other one publishes (its reference is served now): each dpd out begun once in all" || no "12d2: $n12 $(print -r -- "$out" | grep -E ' dpd')"
mu8 "$S" "$W/mut12d.sh" 'mkdir "$flk" 2> /dev/null ||' ': ||' 'mkdir "$fdk" 2> /dev/null ||' ': ||' 'first1 "$@"; flr=$?; rmdir "$flk" "$fdk"; return $flr' 'first1 "$@"'
r12 dpe1 dpe2 > "$W/p12.json"; S0=$S S=$W/mut12d.sh; tk12 BUILDER_STATE=$W/st12dm $j12 FKSLOWSUB=30; S=$S0
! cmp -s "$S" "$W/mut12d.sh" && [[ $(bg9 "${O2[dze]}") == 2 ]] && ok "NEG a mutant without the lock: both jobs submit the reference (two /begin of one out)" || no "mut12d: $(print -r -- "$sl" | grep BEGIN)"
# 12e: BUILDER_SKIP (solnix.cache.build.skipPnames): the seed rows are never planned
{ print -r -- "$H"; rec binutils-seed 2.47 y /nix/store/00000000000000000000000000000001-binutils-seed-2.47; rec illumos-early 1 y /nix/store/00000000000000000000000000000002-illumos-early
  rec illumos-userland ac45d71fc2 y /nix/store/00000000000000000000000000000003-illumos-userland; rec x-seedy 1 y /nix/store/00000000000000000000000000000004-x-seedy-1; } > "$W/s12.tsv"
print "{\"rows\":[$(row binutils-seed 2.47 user-request),$(row illumos-early 1 user-request),$(row illumos-userland ac45d71fc2 user-request),$(row x-seedy 1 outdated)]}" > "$W/s12.json"
SK12="*-seed illumos-early illumos-userland"; p12=$(env BUILDER_SKIP="$SK12" ksh93 "$S" plan "$W/s12.json" "$W/s12.tsv" 2>&1)
[[ $p12 == "binutils-seed SKIP (BUILDER_SKIP)"$'\n'"illumos-early SKIP (BUILDER_SKIP)"$'\n'"illumos-userland SKIP (BUILDER_SKIP)"$'\n'"x-seedy BUILD "* ]] &&
  ok "BUILDER_SKIP='$SK12': binutils-seed, illumos-early, illumos-userland SKIP; x-seedy still BUILD" || no "skip: $p12"
[[ $(ksh93 "$S" plan "$W/s12.json" "$W/s12.tsv" 2>&1 | grep -c ' BUILD ') == 4 ]] && ok "NEG BUILDER_SKIP unset: all four BUILD (the skip is the setting's)" || no "skip unset"
if [[ -n ${F9_BUILDER:-} ]]; then env BUILDER_SKIP="$SK12" ksh93 "$F9_BUILDER" plan "$W/s12.json" "$W/s12.tsv" 2>&1 | grep -q '^binutils-seed BUILD ' &&
  ok "NEG origin/main's builder plans binutils-seed BUILD whatever BUILDER_SKIP says" || no "F9 skip"
else print "SKIP origin/main skip negative control: F9_BUILDER unset (not counted as a pass)"; fi
L12=$(env BUILDER_SKIP="$SK12" ksh93 "$S" plan "$W/live.json" "$W/live.tsv" 2>&1)
# the live queue lists seed rows only some days (none on 2026-11-11): then this check has nothing to see, and says so
if ! print -r -- "$L12" | egrep -q '^([^ ]*-seed|illumos-early|illumos-userland) '; then print "SKIP live skip: the live queue lists no seed rows today (not counted as a pass)"; else
(( $(print -r -- "$L12" | grep -c ' SKIP ') > 0 )) && ! print -r -- "$L12" | egrep -q '^([^ ]*-seed|illumos-early|illumos-userland) BUILD' &&
  ok "the live listing with the module's default: $(print -r -- "$L12" | grep -c ' SKIP ') rows SKIP, none of them BUILD" || no "live skip: $(print -r -- "$L12" | grep -E 'seed|illumos-(early|userland) ')"; fi
grep -q 'BUILDER_SKIP = lib.concatStringsSep " " cfg.skipPnames' "$G/modules/config/community/builder.nix" && grep -q 'default = \[ "\*-seed" "illumos-early" "illumos-userland" \] ++ kernelBatch;' "$G/modules/config/community/builder.nix" &&
  ok "builder.nix: skipPnames defaults to the seed rows and the kernel batch, passed as BUILDER_SKIP" || no "builder.nix skipPnames"
# the kernel batch (lxb1): the jobs every builder declined each tick (drv-gate --closure FAILs on kernel-nd's host PATH) SKIP
KB12=$(nawk '/^  kernelBatch = \[/ {k = 1} k {print} k && /\];/ {exit}' "$G/modules/config/community/builder.nix" | tr -d '[]";' | sed 's/kernelBatch =//')
print "{\"rows\":[$(row nvidia-oss-modules 615.71.09 policy-refresh),$(row nvidia-drm-driver 615.71.09 policy-refresh),$(row illumos-kernel-nd 0 policy-refresh)]}" > "$W/k12.json"
p12=$(env BUILDER_SKIP="$SK12 $KB12" ksh93 "$S" plan "$W/k12.json" "$W/s12.tsv" 2>&1)
[[ $p12 == "nvidia-oss-modules SKIP (BUILDER_SKIP)"$'\n'"nvidia-drm-driver SKIP (BUILDER_SKIP)"$'\n'"illumos-kernel-nd SKIP (BUILDER_SKIP)" ]] &&
  ok "builder.nix kernelBatch: nvidia-oss-modules, nvidia-drm-driver, illumos-kernel-nd SKIP" || no "kernel batch skip: $p12 (kernelBatch '$KB12')"
[[ $(env BUILDER_SKIP="$SK12" ksh93 "$S" plan "$W/k12.json" "$W/s12.tsv" 2>&1 | grep -c ' SKIP ') == 0 ]] &&
  ok "NEG the seed rows' list alone: none of the three SKIP" || no "kernel batch skip NEG"
# 12f: log stamps in UTC whatever TZ says (lixi: 12:40:46Z for 17:40Z)
ut12() { typeset u0 u1 l; u0=$(date -u +%Y-%m-%dT%H:%M); l=$(env TZ=US/Eastern BUILDER_LOAD_MAX=0 BUILDER_BUSY=0 BUILDER_STATE=$W/st12u ksh93 "$1" once 2>&1 | grep ' builder: ' | head -1)
  u1=$(date -u +%Y-%m-%dT%H:%M); l=${l%% *}; [[ $l == *Z && ( ${l:0:16} == "$u0" || ${l:0:16} == "$u1" ) ]]; }
[[ $(TZ=US/Eastern date +%H) != "$(date -u +%H)" ]] && ut12 "$S" && ok "TZ=US/Eastern: the log stamp is date -u's (UTC)" || no "utc stamp"
if [[ -n ${F9_BUILDER:-} ]]; then ! ut12 "$F9_BUILDER" && ok "NEG origin/main's builder under TZ=US/Eastern: a local-time stamp with a Z" || no "F9 utc: the control cannot fail"
else print "SKIP origin/main utc negative control: F9_BUILDER unset (not counted as a pass)"; fi
# 12g: nap's deadline. sleep stubbed: each step really sleeps, and the first one moves SECONDS by JUMP (a suspend, or a clock
# stepped back); BUILDER_NAP_STEP=1 stands in for 60. Prints "<steps> <wall seconds>". Its own ksh93 process: an assignment to
# SECONDS in a $(...) subshell leaves the parent's SECONDS at epoch seconds (measured on dixi's ksh93 93u+).
{ sed -n '/^nap() {/,/^}/p' "$S"; print -r -- 'integer n=0 t0=$(date +%s) JUMP=$1; shift
function sleep { n=n+1; command sleep "$1"; (( n == 1 )) && SECONDS=$(( SECONDS + JUMP )); }
BUILDER_NAP_STEP=1; if [[ $1 == old ]]; then sleep "$2"; else nap "$1"; fi; print "$n $(( $(date +%s) - t0 ))"'; } > "$W/nap12.ksh"
np12() { ksh93 "$W/nap12.ksh" "$@"; }	# np12 <jump> <secs> | np12 <jump> old <secs>
r=$(np12 7200 3600); [[ ${r% *} == 1 ]] && (( ${r#* } <= 3 )) && ok "nap 3600 with a 2 h clock jump in its first step (a suspend): ends after that step ($r)" || no "nap jump: $r"
r=$(np12 0 3); (( ${r% *} >= 3 && ${r#* } >= 3 )) && ok "nap 3 without a jump: waits it out in 1 s steps ($r), so the check above can fail" || no "nap plain: $r"
r=$(np12 -7200 3600); [[ ${r% *} == 1 ]] && ok "nap 3600, the clock stepped back 2 h: ends after one step, not 2 h late ($r)" || no "nap back: $r"
r=$(np12 7200 old 4); (( ${r#* } >= 4 )) && grep -q 'nap "$(pause)"' "$S" && ! grep -q 'sleep "$(pause' "$S" &&
  ok "NEG a single sleep (origin/main's loop: sleep \"\$(pause)\") sleeps its whole length through the same jump ($r); the loop uses nap" || no "old sleep: $r"
if [[ -n ${F9_BUILDER:-} ]]; then grep -q 'sleep "$(pause)"' "$F9_BUILDER" && ! grep -q '^nap()' "$F9_BUILDER" && ok "NEG origin/main's loop sleeps one pause (no deadline)" || no "F9 nap"
else print "SKIP origin/main nap negative control: F9_BUILDER unset (not counted as a pass)"; fi
# --- 13. fleet9b: pre-submit's --check builds with the job's cores, as the first build did. With nix.conf cores = 0 (the NixOS
# default; dixi's) NIX_BUILD_CORES is 0 in a build that sets no cores, and a recipe's `gmake -j${NIX_BUILD_CORES:-8}` is `gmake
# -j0`, which fails (dixi pcre2 (B), 2026-11-06: memo'd, held). The fixture fails the same way (exit 3), and every tick's nix is
# forced to cores = 0 by NIX_CONFIG, whatever this host's nix.conf says. pubcores: this builder; pubcoresn: F9B_BUILDER;
# pubcoresm: a mutant without the NIX_CONFIG export. Three drvs, so no case sees another's build.
print x > "$W/bearer"; mkdir -p "$W/cflake"
sed "s|@TAG@|${W##*/}|g" > "$W/cflake/flake.nix" <<'CF'
{ outputs = { self }: let
    mk = n: derivation { name = "qb-${n}-@TAG@"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
      args = [ "-c" "echo building ${n} with NIX_BUILD_CORES=$NIX_BUILD_CORES; [ \"\${NIX_BUILD_CORES:-0}\" -gt 0 ] || exit 3; echo ${n}-@TAG@ > $out" ]; };
  in { packages.x86_64-solaris = { pubcores = mk "pubcores"; pubcoresn = mk "pubcoresn"; pubcoresm = mk "pubcoresm"; }; }; }
CF
nix eval --json "path:$W/cflake#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath)' > "$W/couts.json" 2> "$W/ceval.err" || no "fixture 13: $(tail -3 "$W/ceval.err")"
po13() { jq -r --arg a "$1" '.[$a]' "$W/couts.json"; }
for a in pubcores pubcoresn pubcoresm; do rec $a 1 y "$(po13 $a)"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
tk13() { tk7 FKROWS=$W/p13.json BUILDER_FLAKE=path:$W/cflake NIX_CONFIG="cores = 0" "$@"; }
m13() { ls "$1/tried/" 2> /dev/null | grep -c "qb-$2-.*\.drv\^out\.pub$"; }
[[ $(env NIX_CONFIG="cores = 0" nix config show cores) == 0 ]] && ok "the test's nix: NIX_CONFIG='cores = 0' gives cores 0 (this host's nix.conf: $(nix config show cores))" || no "cores 0: $(env NIX_CONFIG="cores = 0" nix config show cores)"
r7 pubcores > "$W/p13.json"; tk13 BUILDER_STATE=$W/st13; print -r -- "$out" | grep ' pubcores' | sed 's/^/   13 /'
n13=$(print -r -- "$out" | sed -n 's/.* pubcores: first build of .* (\([0-9]*\) cores).*/\1/p')
(( n13 > 0 && $(begun pubcores) == 1 && $(cl7 pubcores) == 1 && $(m13 "$W/st13" pubcores) == 0 )) && grep -q '^  check: PASS (SAME' "$W/st13/tried/"*qb-pubcores-*.presubmit &&
  has 'pubcores: published .*an 8UNr-only client verified it' &&
  ok "nix.conf cores = 0: the first build ($n13 cores) and pre-submit's --check (NIX_CONFIG cores = $n13) pass, SAME; no .pub memo; submitted, claimed" ||
  no "13 pubcores: memo $(m13 "$W/st13" pubcores): $(print -r -- "$out" | grep ' pubcores'; grep check: "$W/st13/tried/"*qb-pubcores-*.presubmit 2>&1)"
# n13: the --check's log names the cores it ran with (nix log: the check's, the last build of the drv)
x=$(nix log "$(nix-store -q --deriver "$(po13 pubcores)")" 2> /dev/null | grep -c "NIX_BUILD_CORES=$n13\$")
(( x >= 1 )) && ok "the build log says NIX_BUILD_CORES=$n13" || no "13 log: $(nix log "$(nix-store -q --deriver "$(po13 pubcores)")" 2>&1 | head -3)"
# the refusal shape: the first build passes, the --check (cores 0) fails with exit 3, memo'd as the out's refusal, never begun
c13() {	# c13 <pname> <state>: origin/main's verdict
  (( $(m13 "$2" $1) == 1 && $(begun $1) == 0 && $(cl7 $1) == 0 )) && has "$1: first build of .* \([1-9][0-9]* cores\)" &&
    has "decline $1: pre-submit-check.sh --leaf .* rc=1 \(check" && grep -q "^  check: FAIL (error: builder for .*qb-$1-.* failed with exit code 3" "$2/tried/"*qb-$1-*.presubmit; }
if [[ -n ${F9B_BUILDER:-} ]]; then r7 pubcoresn > "$W/p13.json"; S0=$S S=$F9B_BUILDER; tk13 BUILDER_STATE=$W/st13o; S=$S0
  print -r -- "$out" | grep ' pubcoresn' | sed 's/^/   13o /'
  c13 pubcoresn "$W/st13o" && ok "NEG origin/main's builder ($F9B_BUILDER): the --check runs with cores 0, fails (exit 3), memo'd as a check refusal" ||
    no "F9B_BUILDER: memo $(m13 "$W/st13o" pubcoresn): $(print -r -- "$out" | grep ' pubcoresn'; grep check: "$W/st13o/tried/"*qb-pubcoresn-*.presubmit 2>&1)"
else print "SKIP origin/main cores negative control: F9B_BUILDER unset (not counted as a pass)"; fi
mu8 "$S" "$W/mut13.sh" ' NIX_CONFIG="${NIX_CONFIG:+$NIX_CONFIG'$'\n''}cores = $C";' ';'
r7 pubcoresm > "$W/p13.json"; S0=$S S=$W/mut13.sh; tk13 BUILDER_STATE=$W/st13m; S=$S0
! cmp -s "$S" "$W/mut13.sh" && c13 pubcoresm "$W/st13m" && ok "NEG a mutant without the NIX_CONFIG export: the same check refusal (the export is what passes it)" ||
  no "mut13: memo $(m13 "$W/st13m" pubcoresm): $(print -r -- "$out" | grep ' pubcoresm')"
# --- 14. llvmset: an attr is ONE key, quoted, as infra's evaluator has it (solnix-evaluator.py `packages.<system>."<attr>"`). A dotted
# queue pname (a set member, llvmPackages_21.clang) names a literal key of packages.<system>; it is never walked as a path into a
# nested set, which infra's evaluator cannot reach (it would reject the proposal). The fixture has both shapes: a literal key
# "set.lit" and a nested set nest = { mem = ...; } (never a flake package in real life, but nix eval walks it unquoted).
# Q14_BUILDER=<a builder before this change (unquoted evattr)>: it must walk into nest.mem (else that control is SKIPped).
R14=$W/repo14; mkdir -p "$R14"; g14() { git -C "$R14" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
print -r -- "{ outputs = { self }: let e = n: derivation { name = \"qb-\${n}-1\"; pname = n; version = \"1\"; system = \"x86_64-solaris\";
    builder = \"/bin/sh\"; args = [ \"-c\" \"echo \${n} > \$out\" ]; }; in { packages.x86_64-solaris = {
    plain = e \"plain\"; \"set.lit\" = e \"set.lit\"; nest = { mem = e \"nest.mem\"; }; }; }; }" > "$R14/flake.nix"
g14 init -b main; g14 add -A; g14 commit -m q14; R14H=$(git -C "$R14" rev-parse HEAD)
pq14() { nix eval --raw "git+file://$R14?rev=$R14H#packages.x86_64-solaris.$1.outPath" 2> /dev/null; }
Q14P=$(pq14 plain) Q14L=$(pq14 '"set.lit"') Q14N=$(pq14 nest.mem)
[[ $Q14P == *-qb-plain-1 && $Q14L == *-qb-set.lit-1 && $Q14N == *-qb-nest.mem-1 ]] || no "fixture 14: plain=$Q14P lit=$Q14L nest=$Q14N"
ev14() { ( eval "$(sed -n '/^bounded() {/,/^}/p; /^evattr() {/,/^}/p' "${2:-$S}")"
  BUILDER_SYSTEM=x86_64-solaris BUILDER_STATE=$W/st14${3:-} J=x; evattr "git+file://$R14?rev=$R14H" "$1" ); }
r=$(ev14 plain) && [[ ${r%% *} == "$Q14P" ]] && ok "evattr: a plain attr FOUND ($Q14P)" || no "evattr plain: '$r'"
r=$(ev14 set.lit) && [[ ${r%% *} == "$Q14L" ]] && ok "evattr: a dotted name is the literal key packages.<system>.\"set.lit\": FOUND" || no "evattr set.lit: '$r'"
! ev14 nest.mem > /dev/null && ok "NEG evattr: nest.mem (a nested set's member) is never walked into: MISS, as infra's quoted eval misses it" ||
  no "evattr walked into nest.mem: infra's evaluator cannot, so a proposal would be rejected"
# eids indexes the literal keys only (mapAttrs over packages.<system>): "set.lit" with its pname, the nested set with none
x=$( (eval "$(sed -n '/^bounded() {/,/^}/p; /^eids() {/,/^}/p' "$S")"; BUILDER_SYSTEM=x86_64-solaris BUILDER_STATE=$W/st14e
  BUILDER_FLAKE="git+file://$R14?ref=main" J=x; eids main "$R14H") ) && grep -qx "set.lit${T}set.lit${T}1" "$x" && grep -qx "nest${T}${T}" "$x" &&
  ! grep -q '^nest\.mem' "$x" && ok "eids: the literal key set.lit is indexed with its pname; the nested set nest has no pname and no member row" ||
  no "eids 14: $(cat "$x" 2>&1)"
# pre-submit-check --eval evaluates the same one key: its anchor line names the literal key's out (the gate stops later: no cache)
r=$(GATE_PYTHON=$GP GATE_FLAKE="git+file://$R14" GATE_RECIPES=$W/r.tsv GATE_STAMP_DIR=$W/st14s bash "$W/gates/scripts/pre-submit-check.sh" --eval set.lit x86_64-solaris "$R14H" main "$Q14L" 2>&1)
print -r -- "$r" | grep -qF "pre-submit: eval anchor set.lit at main $R14H = $Q14L" && ok "pre-submit --eval set.lit: anchored to the literal key's out" ||
  no "pre-submit 14 lit: $(print -r -- "$r" | head -3)"
r=$(GATE_PYTHON=$GP GATE_FLAKE="git+file://$R14" GATE_RECIPES=$W/r.tsv GATE_STAMP_DIR=$W/st14s bash "$W/gates/scripts/pre-submit-check.sh" --eval nest.mem x86_64-solaris "$R14H" main "$Q14N" 2>&1); rc=$?
(( rc == 1 )) && print -r -- "$r" | grep -q "packages.x86_64-solaris.nest.mem does not evaluate there" && ok "NEG pre-submit --eval nest.mem: does not evaluate (rc 1), never walked into the set" ||
  no "pre-submit 14 nest: rc=$rc $(print -r -- "$r" | head -3)"
if [[ -n ${Q14_BUILDER:-} ]]; then r=$(ev14 nest.mem "$Q14_BUILDER" o) && [[ ${r%% *} == "$Q14N" ]] &&
  ok "NEG the builder before this change ($Q14_BUILDER) walks into nest.mem: the disagreement with infra this fixes" || no "Q14_BUILDER did not walk nest.mem: the control cannot fail ('$r')"
else print "SKIP quoted-evattr negative control: Q14_BUILDER unset (not counted as a pass)"; fi
rm -f "$W/bearer"
# --- 14. subpoll: a submission polls BUILDER_PUBLISH_POLL_FIRST s, then the tick goes on; a later tick asks its status once
# (--poll 0) and claims on promoted. The fake site (sp* outs) answers `finalizing` until FKVAL s after /begin (FKVAL is read at
# each call: 600 = still validating, 0 = promoted now). Serial ticks (BUILDER_JOBS 1, melody's). SPBEGIN/SPSTATUS/SPEND: sublog.
print x > "$W/bearer"; mkdir -p "$W/spflake"
sed "s|@TAG@|${W##*/}|g" > "$W/spflake/flake.nix" <<'SP'
{ outputs = { self }: let
    mk = n: derivation { name = "qb-${n}-@TAG@"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; args = [ "-c" "echo building ${n}; echo ${n}-@TAG@ > $out" ]; };
  in { packages.x86_64-solaris = builtins.listToAttrs (map (n: { name = n; value = mk n; })
    [ "spa" "spb" "spn1" "spn2" "spo1" "spo2" "spc1" "spc2" "spc3" "sph" "spm" ]); }; }
SP
nix eval --json "path:$W/spflake#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath)' > "$W/spouts.json" 2> "$W/speval.err" || no "fixture 14: $(tail -3 "$W/speval.err")"
po14() { jq -r --arg a "$1" '.[$a]' "$W/spouts.json"; }
for a in spa spb spn1 spn2 spo1 spo2 spc1 spc2 spc3 sph spm; do rec $a 1 y "$(po14 $a)"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
r14() { r7 "$@" > "$W/p14.json"; }
tk14() { typeset -F t0=$SECONDS; tk7 FKROWS=$W/p14.json BUILDER_FLAKE=path:$W/spflake BUILDER_PUBLISH_POLL=1800 "$@"; t14=$(printf %.0f $(( SECONDS - t0 ))); }
spd() { print -r -- "$sl" | nawk -v s="sid-$1" '$1 == "SPEND" && $2 == s {print int($4 + 0.5); exit}'; }	# that call's seconds
spl() { print -r -- "$sl" | grep -n "^$1 sid-$2 " | head -1 | cut -d: -f1; }	# the line of SPBEGIN|SPEND|SPSTATUS sid-<n>
pf14() { cut -f"$3" "$W/$1/pub/$(basename "$(po14 $2)")" 2> /dev/null; }	# pf14 <state> <attr> <field>: its pub/<out> field
# (a) a new submission polls 3 s, is still finalizing, and the job ends: the next job (spb) is built and submitted in the same tick
r14 spa spb; tk14 BUILDER_STATE=$W/st14 BUILDER_PUBLISH_POLL_FIRST=3 FKVAL=600; print -r -- "$out" | grep -E ' sp[ab]:' | sed 's/^/   14a /'
[[ $(begun spa) == 1 && $(begun spb) == 1 && $(cl7 spa) == 0 && $(cl7 spb) == 0 ]] && (( $(spd spa) <= 6 && $(spl SPEND spa) < $(spl SPBEGIN spb) )) &&
  [[ $(pf14 st14 spa 4) == finalizing && $(pf14 st14 spa 5) == +([0-9]) && $(pf14 st14 spb 4) == finalizing ]] &&
  has "spa: .*qb-spa-.* is finalizing \(sid-spa\): the site validates it" &&
  ok "a new submission polls BUILDER_PUBLISH_POLL_FIRST (3 s: its call took $(spd spa) s), is recorded finalizing in pub/<out>, and the next job (spb) is submitted in the same tick (${t14} s)" ||
  no "14a: spd=$(spd spa) $(print -r -- "$out" | grep -E ' sp[ab]:') $sl"
# (b) a later tick, the site still validating: ONE status request each (--poll 0), no claim, no second /begin. spa's entry is cut
# back to main's 3 fields first: the status poll writes its state and an epoch (a host upgraded with submissions pending).
x=$W/st14/pub/$(basename "$(po14 spa)"); cut -f1-3 "$x" > "$x.3" && mv "$x.3" "$x"
tk14 BUILDER_STATE=$W/st14 BUILDER_PUBLISH_POLL_FIRST=3 FKVAL=600; print -r -- "$out" | grep -E ' sp[ab]:' | sed 's/^/   14b /'
[[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(claims) == 0 ]] && print -r -- "$sl" | grep -qx 'SPSTATUS sid-spa poll=0' && print -r -- "$sl" | grep -qx 'SPSTATUS sid-spb poll=0' &&
  (( $(spd spa) <= 2 && $(spd spb) <= 2 )) && [[ $(pf14 st14 spa 4) == finalizing && $(pf14 st14 spa 5) == +([0-9]) ]] &&
  ok "a later tick while the site validates: one status request each (--poll 0, $(spd spa) s), no claim, no second /begin; main's 3-field entry gets its state and epoch" ||
  no "14b: $(print -r -- "$out" | grep -E ' sp[ab]:') $sl $(cat "$x")"
# (b) the site promoted both: the next tick sees it in its one request, verifies (8UNr client check), claims and completes done
tk14 BUILDER_STATE=$W/st14 BUILDER_PUBLISH_POLL_FIRST=3 FKVAL=0; print -r -- "$out" | grep -E ' sp[ab]:' | sed 's/^/   14c /'
for a in spa spb; do
  [[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(cl7 $a) == 1 && ! -e $W/st14/pub/$(basename "$(po14 $a)") ]] && print -r -- "$sl" | grep -qx "SPSTATUS sid-$a poll=0" &&
    has "$a: published .*qb-$a-.* \(promoted sid-$a\).*an 8UNr-only client verified it" &&
    print -r -- "$c" | grep '/complete' | grep -q "\"status\":\"done\",\"version\":\"1\",\"nar_hash\":\"$(sv7 "$(po14 $a)")\",\"store_path\":\"$(po14 $a)\"" &&
    ok "$a: promoted while no tick polled; the next tick's one request sees it, verifies, claims and completes done (pub/<out> gone)" || no "14c $a: $(print -r -- "$out" | grep " $a")"
done
# (c) NEG control: POLL_FIRST=1800 (today's BUILDER_PUBLISH_POLL) with validation taking FKVAL=12 s: each job blocks until it answers
r14 spn1 spn2; tk14 BUILDER_STATE=$W/st14n BUILDER_PUBLISH_POLL_FIRST=1800 FKVAL=12; print -r -- "$out" | grep -E ' spn[12]:' | sed 's/^/   14n /'
(( $(spd spn1) >= 11 && $(spd spn2) >= 11 && $(spl SPEND spn1) < $(spl SPBEGIN spn2) && t14 >= 22 )) && [[ $(cl7 spn1) == 1 && $(cl7 spn2) == 1 ]] &&
  ok "NEG POLL_FIRST=1800: each submitter call blocks until validation answers ($(spd spn1) s, $(spd spn2) s), the next job waits for it; the tick took ${t14} s (today's idle CPU)" ||
  no "14n: spd=$(spd spn1),$(spd spn2) t=$t14 $(print -r -- "$out" | grep -E ' spn[12]:')"
if [[ -n ${SP_MAIN_BUILDER:-} ]]; then r14 spo1 spo2; S0=$S S=$SP_MAIN_BUILDER; tk14 BUILDER_STATE=$W/st14o FKVAL=12; S=$S0
  print -r -- "$out" | grep -E ' spo[12]:' | sed 's/^/   14o /'
  (( $(spd spo1) >= 11 && $(spl SPEND spo1) < $(spl SPBEGIN spo2) )) && [[ $(cl7 spo1) == 1 ]] &&
    ok "NEG origin/main's builder ($SP_MAIN_BUILDER, --poll \$BUILDER_PUBLISH_POLL = 1800): its call blocks $(spd spo1) s, until validation answers" ||
    no "14o: spd=$(spd spo1) $(print -r -- "$out" | grep -E ' spo[12]:')"
else print "SKIP origin/main blocking negative control: SP_MAIN_BUILDER unset (not counted as a pass)"; fi
# (3) the cap: BUILDER_PUBLISH_SLOTS=2, three submissions the site keeps validating: the third waits (logged), a later tick sends it
r14 spc1 spc2 spc3; tk14 BUILDER_STATE=$W/st14c BUILDER_PUBLISH_SLOTS=2 BUILDER_PUBLISH_POLL_FIRST=2 FKVAL=600; print -r -- "$out" | grep -E ' spc[123]:' | sed 's/^/   14s /'
[[ $(begun spc1) == 1 && $(begun spc2) == 1 && $(begun spc3) == 0 && $(claims) == 0 ]] &&
  has "spc3: 2 submissions in flight, the cap \(BUILDER_PUBLISH_SLOTS=2\): .*qb-spc3-.* is submitted on a later tick" &&
  ok "BUILDER_PUBLISH_SLOTS=2: two finalizing submissions in flight, the third is not submitted (logged: the cap)" || no "14s: $(print -r -- "$out" | grep -E ' spc[123]:') $sl"
tk14 BUILDER_STATE=$W/st14c BUILDER_PUBLISH_SLOTS=2 BUILDER_PUBLISH_POLL_FIRST=2 FKVAL=0
[[ $(begun spc1) == 0 && $(begun spc2) == 0 && $(begun spc3) == 1 && $(cl7 spc1) == 1 && $(cl7 spc2) == 1 && $(cl7 spc3) == 1 ]] &&
  ok "the next tick: spc1, spc2 promoted (one request each), which frees the slots: spc3 is submitted, promoted, all three claimed" || no "14s2: $(print -r -- "$out" | grep -E ' spc[123]:') $sl"
# what counts in flight: two finalizing entries younger than BUILDER_PUBLISH_POLL (1800 s) do, a tier-1 proposed one does not;
# older than the ceiling they do not (a submission the site lost frees its slot). Hand-written entries, nothing polls them.
pe14() { typeset i; mkdir -p "$W/$1/pub"; for i in 1 2 3; do printf 'sid-x%s\t2026-11-12T00:00:00Z\tsha256:x\t%s\t%s\n' $i "$([[ $i == 3 ]] && print proposed || print finalizing)" "$2" \
  > "$W/$1/pub/0000000000000000000000000000000$i-qb-x$i"; done; }
pe14 st14h "$(printf '%(%s)T' now)"; r14 sph; tk14 BUILDER_STATE=$W/st14h BUILDER_PUBLISH_SLOTS=2 FKVAL=0
[[ $(begun sph) == 0 && $(claims) == 0 ]] && has "sph: 2 submissions in flight, the cap \(BUILDER_PUBLISH_SLOTS=2\)" &&
  ok "in flight: two finalizing entries count, a proposed one does not (2, the cap): sph waits" || no "14h: $(print -r -- "$out" | grep ' sph')"
pe14 st14h $(( $(printf '%(%s)T' now) - 1801 )); tk14 BUILDER_STATE=$W/st14h BUILDER_PUBLISH_SLOTS=2 FKVAL=0
[[ $(begun sph) == 1 && $(cl7 sph) == 1 ]] && ok "the same entries older than BUILDER_PUBLISH_POLL (1800 s): no longer in flight, sph is submitted and claimed" ||
  no "14h2: $(print -r -- "$out" | grep ' sph')"
mu8 "$S" "$W/mut14.sh" '$0 == "slot" || (NF >= 5' '$0 == "slot" || (0'
pe14 st14m "$(printf '%(%s)T' now)"; r14 spm; S0=$S S=$W/mut14.sh; tk14 BUILDER_STATE=$W/st14m BUILDER_PUBLISH_SLOTS=2 FKVAL=0; S=$S0
! cmp -s "$S" "$W/mut14.sh" && [[ $(begun spm) == 1 ]] && ok "NEG a mutant whose in-flight count ignores pending submissions: spm is submitted past the cap (so the cap check above can fail)" ||
  no "mut14: $(print -r -- "$out" | grep ' spm')"
rm -f "$W/bearer"
# --- 16. idle1 (2026-11-12): a refusal memo only for the out's own failure. dixi harfbuzz and melody glib were memo'd "failed or
# differs" for `--rebuild` of a drv whose out was here (copied in) and whose -debug was not: nix refuses ("some outputs of ... are
# not valid, so checking is not possible") before building anything, and fbuild's egrep said "is not valid". ghc (a hackage FOD
# download), zip (github's 429 body as a FOD hash mismatch) and bash (a stalled substitution killed at BUILDER_BUILD_SECS) were
# memo'd though the drv itself never started. And an eval job waited forever for an input no queue job lists (glib for cairo,
# hdf5-cpp for matio): eready now first-publishes an unserved input a served row names, the row way, as fdep does for a row job.
# ipart: out copied in (valid, not ultimate, a Deriver), -debug never built; only out has a row (glib's wave7 shape).
# ifod: its FOD input's pinned hash is wrong (the leaf never starts). ifail: the leaf itself fails (still memo'd).
# ID1_BUILDER=<origin/main's solnix-builder.sh, before this change>: it memos ipart and ifod (else SKIPped, not passed).
print x > "$W/bearer"; mkdir -p "$W/iflake" "$W/icache"; print 'StoreDir: /nix/store' > "$W/icache/nix-cache-info"
sed "s|@TAG@|${W##*/}|g" > "$W/iflake/flake.nix" <<'IF'
{ outputs = { self }: let
    mk = n: o: s: x: derivation ({ name = "qb-${n}-@TAG@"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; outputs = o;
      args = [ "-c" "echo building ${n}; ${s}" ]; } // x);
    fod = mk "ifodsrc" [ "out" ] "echo not-the-pinned-bytes > $out" { outputHashMode = "flat"; outputHashAlgo = "sha256";
      outputHash = "0000000000000000000000000000000000000000000000000000000000000000"; };
  in { packages.x86_64-solaris = {
    ipart = mk "ipart" [ "out" "debug" ] "echo ipart-@TAG@ > $out; echo ipart-debug-@TAG@ > $debug" { };
    ifod = mk "ifod" [ "out" ] "read x < ${fod}; echo $x > $out" { };
    ifail = mk "ifail" [ "out" ] "exit 1" { };
  }; }; }
IF
IFL=path:$W/iflake
nix eval --json "$IFL#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: builtins.listToAttrs (map (o: { name = o; value = d.${o}.outPath; }) d.outputs))' > "$W/iouts.json" 2> "$W/ieval.err" ||
  no "fixture 16: $(tail -3 "$W/ieval.err")"
io16() { jq -r --arg a "$1" --arg o "${2:-out}" '.[$a][$o]' "$W/iouts.json"; }
IPO=$(io16 ipart) IPD=$(io16 ipart debug) IPV=$(nix eval --raw "$IFL#packages.x86_64-solaris.ipart.drvPath" 2> /dev/null)
# ipart's out as a substitute would bring it: a hand-made NAR of exactly what the build writes, with its Deriver; -debug never built
print "ipart-${W##*/}" > "$W/ipart.txt"; chmod 444 "$W/ipart.txt"; nix-store --dump "$W/ipart.txt" > "$W/icache/ipart.nar"
fh=$(nix-hash --type sha256 --flat --base32 "$W/icache/ipart.nar"); fs=$(wc -c < "$W/icache/ipart.nar" | tr -d ' ')
printf 'StorePath: %s\nURL: ipart.nar\nCompression: none\nFileHash: sha256:%s\nFileSize: %s\nNarHash: sha256:%s\nNarSize: %s\nReferences: \nDeriver: %s\n' \
  "$IPO" "$fh" "$fs" "$fh" "$fs" "${IPV##*/}" > "$W/icache/$(print -r -- "${IPO#/nix/store/}" | cut -c1-32).narinfo"
nix copy --no-check-sigs --from "file://$W/icache" "$IPO" >> "$W/fixture.log" 2>&1
[[ -e $IPO && ! -e $IPD && -e $IPV && $(nix path-info --json "$IPO" 2> /dev/null | jq -r '.[].ultimate') != true && $(nix-store -q --deriver "$IPO") == "$IPV" ]] ||
  no "fixture 16: ipart out=$IPO debug=$IPD drv=$IPV $(tail -2 "$W/fixture.log")"
for a in ipart ifod ifail; do rec $a 1 y "$(io16 $a)"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"	# ipart: out only
tk16() { tk7 FKROWS=$W/p16.json BUILDER_FLAKE=$IFL "$@"; }
m16() { ls "$1/tried/" 2> /dev/null | grep -c "qb-$2-.*\.drv\^out\.pub$"; }
pl16() { cat "$1/tried/"*qb-$2-*.drv^out.publog 2> /dev/null; }
# controls first: they leave the store as they found it (a refused --rebuild builds nothing; the FOD never becomes valid)
if [[ -n ${ID1_BUILDER:-} ]]; then r7 ipart ifod > "$W/p16.json"; S0=$S S=$ID1_BUILDER; tk16 BUILDER_STATE=$W/st16o; S=$S0
  print -r -- "$out" | grep -E ' (ipart|ifod)[: ]' | sed 's/^/   16o /'
  (( $(m16 "$W/st16o" ipart) == 1 && $(m16 "$W/st16o" ifod) == 1 )) && pl16 "$W/st16o" ipart | grep -q 'are not valid, so checking is not possible' && [[ ! -e $IPD ]] &&
    ok "NEG origin/main's builder ($ID1_BUILDER): ipart memo'd 'failed or differs' on nix's 'are not valid, so checking is not possible' (dixi harfbuzz), ifod memo'd for its FOD" ||
    no "ID1_BUILDER: memos ipart $(m16 "$W/st16o" ipart) ifod $(m16 "$W/st16o" ifod): $(print -r -- "$out" | grep -E ' (ipart|ifod)')"
else print "SKIP origin/main refusal-memo negative control: ID1_BUILDER unset (not counted as a pass)"; fi
mu8 "$S" "$W/mut16a.sh" '[[ -n $fr ]] && for f in $(nix-store -q --outputs "${3%^*}"); do nix-store --check-validity "$f" 2> /dev/null || { fr=; break; }; done' ':'
r7 ipart > "$W/p16.json"; S0=$S S=$W/mut16a.sh; tk16 BUILDER_STATE=$W/st16a; tk16 BUILDER_STATE=$W/st16a; S=$S0
! cmp -s "$S" "$W/mut16a.sh" && [[ $(begun ipart) == 0 && $(cl7 ipart) == 0 && ! -e $IPD ]] && pl16 "$W/st16a" ipart | grep -q 'are not valid, so checking is not possible' &&
  ok "NEG a mutant that --rebuilds a partly valid drv: nix refuses every tick (2 ticks), nothing built or published (building the missing output is what heals it)" ||
  no "mut16a: $(print -r -- "$out" | grep ' ipart')"
mu8 "$S" "$W/mut16b.sh" 'started() { grep -qF' 'started() { return 0; grep -qF'
r7 ifod > "$W/p16.json"; S0=$S S=$W/mut16b.sh; tk16 BUILDER_STATE=$W/st16b; S=$S0
! cmp -s "$S" "$W/mut16b.sh" && (( $(m16 "$W/st16b" ifod) == 1 )) && ok "NEG a mutant whose started() always says yes memos ifod (the never-started rule is what spares it)" ||
  no "mut16b: memo $(m16 "$W/st16b" ifod): $(print -r -- "$out" | grep ' ifod')"
# this builder, tick 1: ipart builds the missing -debug (no --rebuild), declines (the out here is not its build), no memo; ifod's
# FOD fails before the leaf starts: no memo; ifail's own build fails: memo'd
r7 ipart ifod ifail > "$W/p16.json"; tk16 BUILDER_STATE=$W/st16; print -r -- "$out" | grep -E ' (ipart|ifod|ifail)[: ]' | sed 's/^/   16 /'
(( $(m16 "$W/st16" ipart) == 0 )) && [[ -e $IPD && $(begun ipart) == 0 ]] && has "ipart: first build of .*qb-ipart-.*\.drv\^out \([0-9]+ cores\)$" &&
  has "decline ipart: .*qb-ipart-.* was not built here \(not ultimate\)" &&
  ok "a copied-in out whose -debug is missing: built without --rebuild (-debug now here), declined (not this host's build), not memo'd" ||
  no "16 ipart: memo $(m16 "$W/st16" ipart) debug $([[ -e $IPD ]] && print y || print n): $(print -r -- "$out" | grep ' ipart')"
(( $(m16 "$W/st16" ifod) == 0 && $(begun ifod) == 0 )) && has "decline ifod: the first build of .*qb-ifod-.* failed .*never started" &&
  ok "an input FOD fails (the leaf never starts): declined, not memo'd" || no "16 ifod: memo $(m16 "$W/st16" ifod): $(print -r -- "$out" | grep ' ifod')"
(( $(m16 "$W/st16" ifail) == 1 && $(begun ifail) == 0 )) && has "decline ifail: the first build of .*qb-ifail-.* failed" && ! has "decline ifail: .*never started" &&
  ok "NEG the leaf's own build fails: memo'd as before" || no "16 ifail: memo $(m16 "$W/st16" ifail): $(print -r -- "$out" | grep ' ifail')"
# tick 2: every output of ipart is here now: --rebuild against the copy, SAME, published, claimed; ifod is tried again; ifail held
tk16 BUILDER_STATE=$W/st16; print -r -- "$out" | grep -E ' (ipart|ifod|ifail)[: ]' | sed 's/^/   16B /'
[[ $(begun ipart) == 1 && $(cl7 ipart) == 1 ]] && has "ipart: first build of .*qb-ipart-.* \(--rebuild: the copy here was not built here\)" && has "ipart: published .*qb-ipart-" &&
  ok "the next tick: --rebuild of every output against the copy here, SAME, published, claimed" || no "16B ipart: $(print -r -- "$out" | grep ' ipart')"
has "ifod: first build of .*qb-ifod-" && ! has "ifail: first build of" && ok "ifod (not memo'd) is built again; ifail (memo'd) is not" ||
  no "16B ifod/ifail: $(print -r -- "$out" | grep -E ' (ifod|ifail)')"
# eval deps first. Repo16: evdf's input evdfdep has a served row (no queue job lists it) and is unserved; evnr's input evnrdep has no
# row. Both inputs were built here (as a host builds an eval job's inputs). evdfdep must be first-published, the row way, before
# evdf is proposed; evnrdep never (no row), and the log says so.
R16=$W/repo16; mkdir -p "$R16"; g16() { git -C "$R16" -c user.name=t -c user.email=t@t "$@" > /dev/null 2>&1; }
sed "s|@TAG@|${W##*/}|g" > "$R16/flake.nix" <<'EF'
{ outputs = { self }: let
    e = n: s: derivation { name = "qb-${n}-@TAG@"; pname = n; version = "1"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
      args = [ "-c" "echo building ${n}; ${s}" ]; };
    evdfdep = e "evdfdep" "echo dfdep-@TAG@ > $out"; evnrdep = e "evnrdep" "echo nrdep-@TAG@ > $out";
  in { packages.x86_64-solaris = { inherit evdfdep evnrdep;
    evdf = e "evdf" "read x < ${evdfdep}; echo $x > $out"; evnr = e "evnr" "read x < ${evnrdep}; echo $x > $out"; }; }; }
EF
g16 init -b main; g16 add -A; g16 commit -m e16; R16H=$(git -C "$R16" rev-parse HEAD)
pe16() { nix eval --raw "git+file://$R16?ref=main&rev=$R16H#packages.x86_64-solaris.$1.outPath" 2> /dev/null; }
EDF=$(pe16 evdfdep) ENR=$(pe16 evnrdep)
nix build --no-link "git+file://$R16?ref=main&rev=$R16H#packages.x86_64-solaris."{evdfdep,evnrdep} >> "$W/fixture.log" 2>&1 && [[ -e $EDF && -e $ENR ]] ||
  no "fixture 16e: evdfdep=$EDF evnrdep=$ENR $(tail -2 "$W/fixture.log")"
rec evdfdep 1 y "$EDF" >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"
tk16e() { tk8 FKROWS=$W/p16e.json BUILDER_FLAKE="git+file://$R16?ref=main" "$@"; }
r8 evdf:1 evnr:1 > "$W/p16e.json"
mu8 "$S" "$W/mut16e.sh" 'for r in $x; do ( EA= EB= EC= EN=; fdep "$1" "/nix/store/$r" && [[ -n $fdv ]] && first "$1" "${fdv%%@*}" "${fdv#*@}" ); done' ':'
S0=$S S=$W/mut16e.sh; tk16e BUILDER_STATE=$W/st16em; S=$S0
! cmp -s "$S" "$W/mut16e.sh" && [[ -z $(print -r -- "$sl" | grep '^BEGIN') ]] && has "evdf: eval evdf waits for non-FOD inputs to be published first: .*qb-evdfdep-" &&
  ok "NEG a mutant without eval deps-first: evdf waits for evdfdep forever (no job lists it), nothing begun" || no "mut16e: $(print -r -- "$out" | grep -E ' ev(df|nr)')"
tk16e BUILDER_STATE=$W/st16e; print -r -- "$out" | grep -E ' ev(df|nr)[: ]' | sed 's/^/   16e /'; print -r -- "$sl" | grep -v '^BODY' | sed 's/^/   s /'
[[ $(begun evdfdep) == 1 && $(begun evdf) == 1 && $(body8 evdf evdf "$R16H" main "$(nix flake metadata --json "git+file://$R16?rev=$R16H" 2> /dev/null | jq -r '.locked.narHash')") == 1 ]] &&
  (( $(print -r -- "$sl" | grep -n '^BEGIN .*qb-evdfdep-' | cut -d: -f1) < $(print -r -- "$sl" | grep -n '^BEGIN .*qb-evdf-' | cut -d: -f1) )) &&
  has "evdf: deps first: first-publishing its reference .*qb-evdfdep-" && has "evdf: published .*qb-evdfdep-" && [[ $(claims) == 0 ]] &&
  ok "eval deps first: evdfdep (a served row, no job) first-published the row way, then evdf proposed with its eval object; nothing claimed" ||
  no "16e evdf: $(print -r -- "$out" | grep ' evdf') $(print -r -- "$sl" | grep BEGIN)"
[[ $(begun evnrdep) == 0 && $(begun evnr) == 0 ]] && has "evnr: eval evnr waits for non-FOD inputs to be published first: .*qb-evnrdep-.* \(no served row names: .*qb-evnrdep-" &&
  ok "NEG an input no served row names: never published from here; the eval job waits and says the input has no row" || no "16e evnr: $(print -r -- "$out" | grep ' evnr')"
# --- 17. gatefix1 (pub8, 2026-11-13): deps first on the drv graph. dixi/melody declined every BUILD job of wave8 "the dry run would
# build N non-fixed-output derivations here first": a served row's inputs, unserved and not in this store, were never built, as
# fdep only first-publishes a reference already here. Repo17: gfa <- gfb <- gfc and gka <- gkb <- gkc (each with a row, none served,
# none here); gnx (no row) <- gnm (row) <- gnn; gnp (no row) <- gno; gra (row, refused here: a memo) <- grc; gsa (a BUILDER_SKIP
# row: a seed) <- gsc.
print x > "$W/bearer"; mkdir -p "$W/gflake"
sed "s|@TAG@|${W##*/}|g" > "$W/gflake/flake.nix" <<'GF'
{ outputs = { self }: let
    mk = n: s: derivation { name = "qb-${n}-@TAG@"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; args = [ "-c" "echo building ${n}; ${s}" ]; };
    t = n: mk n "echo ${n}-@TAG@ > $out"; p = n: z: mk n "echo ${z} > $out";
    gfa = t "gfa"; gfb = p "gfb" gfa; gka = t "gka"; gkb = p "gkb" gka; gra = t "gra"; gnx = t "gnx"; gnm = p "gnm" gnx; gnp = t "gnp";
    gsa = t "gsa";
  in { packages.x86_64-solaris = { inherit gfa gfb gka gkb gra gnx gnm gnp gsa;
    gfc = p "gfc" gfb; gkc = p "gkc" gkb; grc = p "grc" gra; gnn = p "gnn" gnm; gno = p "gno" gnp; gsc = p "gsc" gsa; }; }; }
GF
GFL=path:$W/gflake; typeset -A GO GD
nix eval --json "$GFL#packages.x86_64-solaris" --apply 'builtins.mapAttrs (n: d: d.outPath + " " + d.drvPath)' > "$W/gouts.json" 2> "$W/geval.err" ||
  no "fixture 17: $(tail -3 "$W/geval.err")"
for a in gfa gfb gfc gka gkb gkc gra grc gnx gnm gnn gnp gno gsa gsc; do x=$(jq -r --arg a $a '.[$a]' "$W/gouts.json"); GO[$a]=${x% *} GD[$a]=${x#* }; done
for a in gfa gfb gfc gka gkb gkc gra grc gnm gnn gno gsa gsc; do rec $a 1 y "${GO[$a]}"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"	# gnx, gnp: no row
gv() { typeset a n=0; for a; do [[ -e ${GO[$a]} ]] && n=$((n + 1)); done; print $n; }	# how many of those outs are in this store
(( $(gv gfa gfb gfc gka gkb gkc gra grc gnx gnm gnn gnp gno gsa gsc) == 0 )) || no "fixture 17: an out is in the store before any tick"
tk17() { tk7 FKROWS=$W/p17.json BUILDER_FLAKE=$GFL "$@"; }
# NEG control: origin/main's builder declines gfc before any build (the wave8 deadlock: nothing served, so nothing is built)
if [[ -n ${GF1_BUILDER:-} ]]; then r7 gfc > "$W/p17.json"; S0=$S S=$GF1_BUILDER; tk17 BUILDER_STATE=$W/st17o; S=$S0
  print -r -- "$out" | grep ' gfc' | sed 's/^/   17o /'
  has "decline gfc: the dry run would build 2 non-fixed-output derivations here first" && [[ -z $(print -r -- "$sl" | grep '^BEGIN') && $(cl7 gfc) == 0 && $(gv gfa gfb gfc) == 0 ]] &&
    ok "NEG origin/main's builder ($GF1_BUILDER): gfc declined 'would build 2 non-fixed-output derivations here first', gfa/gfb never built or published" ||
    no "GF1_BUILDER: $(print -r -- "$out" | grep ' gfc') $(print -r -- "$sl" | grep BEGIN)"
else print "SKIP origin/main BUILD-path deps-first negative control: GF1_BUILDER unset (not counted as a pass)"; fi
mkdir -p "$W/st17/tried"; print -r -- "pre-submit-check.sh --leaf failed: gate (a test memo)" > "$W/st17/tried/${GD[gra]##*/}^out.pub"
r7 gfc gnn gno grc gsc > "$W/p17.json"; tk17 BUILDER_STATE=$W/st17 BUILDER_SKIP="gs[a-b]"; print -r -- "$out" | grep -E ' g(fc|nn|no|rc|sc)[: ]' | sed 's/^/   17 /'
[[ $(bg9 "${GO[gfa]}") == 1 && $(bg9 "${GO[gfb]}") == 1 && $(bg9 "${GO[gfc]}") == 1 && $(cl7 gfc) == 1 ]] &&
  (( $(ln9 "${GO[gfa]}") < $(ln9 "${GO[gfb]}") && $(ln9 "${GO[gfb]}") < $(ln9 "${GO[gfc]}") )) &&
  has "gfc: deps first: first-publishing its input ${GO[gfa]} " && has "gfc: published ${GO[gfb]} " && has "gfc: published ${GO[gfc]} " &&
  ok "deps first on the drv graph: gfc's unserved inputs (served rows, not here) first-published bottom-up in one tick (gfa, gfb), then gfc; one claim" ||
  no "17 gfc: $(print -r -- "$out" | grep ' gfc') $(print -r -- "$sl" | grep BEGIN)"
[[ $(begun gnx) == 0 && $(begun gnm) == 0 && $(begun gnn) == 0 && $(cl7 gnn) == 0 && $(gv gnx gnm gnn) == 0 ]] &&
  has "gnn: deps first: its input ${GO[gnm]} waits: .*\(no served row names: ${GD[gnx]#/nix/store/}\)" && has "decline gnn: .*it waits for them" &&
  ok "NEG a rowed input whose own input has no row (gnm <- gnx): nothing built or begun, the job waits and names gnx" || no "17 gnn: $(print -r -- "$out" | grep ' gnn')"
[[ $(begun gnp) == 0 && $(begun gno) == 0 && $(cl7 gno) == 0 && $(gv gnp gno) == 0 ]] &&
  has "decline gno: the dry run would build 1 non-fixed-output derivations here first .*\(no served row names: ${GD[gnp]#/nix/store/}\)" &&
  ok "NEG an input no served row names (gnp): never built here, the job declines naming it" || no "17 gno: $(print -r -- "$out" | grep ' gno')"
[[ $(begun gra) == 0 && $(begun grc) == 0 && $(cl7 grc) == 0 && $(gv gra grc) == 0 ]] && has "held grc: its input ${GO[gra]} refused here \(pre-submit-check.sh --leaf failed: gate \(a test memo\)\)" &&
  ok "an input refused here (memo'd): 'held grc: its input <out> refused here (...)', nothing built" || no "17 grc: $(print -r -- "$out" | grep ' grc')"
[[ $(begun gsa) == 0 && $(begun gsc) == 0 && $(cl7 gsc) == 0 && $(gv gsa gsc) == 0 ]] &&
  has "gsc: deps first: its input ${GO[gsa]} is gsa's, a BUILDER_SKIP row: never built here \(it waits\)" && has "decline gsc: .*it waits for them" &&
  ok "NEG an input of a BUILDER_SKIP row (a seed): never built here, the job waits" || no "17 gsc: $(print -r -- "$out" | grep ' gsc')"
# the cap: BUILDER_DEPS_MAX=1 new input build a tick. Tick 1 publishes gka (gkb waits for a later tick), tick 2 gkb then gkc.
r7 gkc > "$W/p17.json"; tk17 BUILDER_STATE=$W/st17k BUILDER_DEPS_MAX=1; print -r -- "$out" | grep ' gkc' | sed 's/^/   17k /'
[[ $(bg9 "${GO[gka]}") == 1 && $(bg9 "${GO[gkb]}") == 0 && $(bg9 "${GO[gkc]}") == 0 && $(cl7 gkc) == 0 ]] &&
  has "gkc: deps first: this tick's BUILDER_DEPS_MAX=1 input builds are taken: ${GO[gkb]} waits for a later tick" && has "decline gkc: .*it waits for them" &&
  ok "BUILDER_DEPS_MAX=1: one input built and published (gka) this tick; gkb waits for the next, gkc is not claimed" || no "17k: $(print -r -- "$out" | grep ' gkc') $(print -r -- "$sl" | grep BEGIN)"
tk17 BUILDER_STATE=$W/st17k BUILDER_DEPS_MAX=1; print -r -- "$out" | grep ' gkc' | sed 's/^/   17k2 /'
[[ $(bg9 "${GO[gka]}") == 0 && $(bg9 "${GO[gkb]}") == 1 && $(bg9 "${GO[gkc]}") == 1 && $(cl7 gkc) == 1 ]] && (( $(ln9 "${GO[gkb]}") < $(ln9 "${GO[gkc]}") )) &&
  ok "the next tick: gkb (its slot back), then gkc published and claimed; gka not submitted again" || no "17k2: $(print -r -- "$out" | grep ' gkc') $(print -r -- "$sl" | grep BEGIN)"
rm -f "$W/bearer"
# --- 19. bld3 (2026-11-18): builder fixes that kept the queue builders idle. Each case is a git fixture (drv_for needs a rev) made by
# mk19 <name> <attr-set body> [let bindings]; BLD3_BUILDER=<origin/main's solnix-builder.sh, before bld3> runs each negative control (else SKIPped).
mk19() { typeset r=$W/r19$1; mkdir -p "$r"; print -r -- "{ outputs = { self }: let
    mk = name: s: x: derivation ({ inherit name; system = \"x86_64-solaris\"; builder = \"/usr/bin/bash\"; args = [ \"-c\" \"echo building \${name}; \${s}\" ]; } // x);
    ${3:-}
  in { packages.x86_64-solaris = { $2 }; }; }" > "$r/flake.nix"
  git -C "$r" -c user.name=t -c user.email=t@t init -q -b main && git -C "$r" add -A && git -C "$r" -c user.name=t -c user.email=t@t commit -q -m F19 || no "fixture 19 $1"; }
e19() { nix eval --raw "git+file://$W/r19$1?ref=main#packages.x86_64-solaris.$2.outPath" 2> /dev/null; }
r19() { typeset s= a; for a; do s="$s${s:+,}$(row $a 1 outdated)"; done; print "{\"rows\":[$s]}"; }
tk19() { typeset f=$1; shift; tk7 FKROWS=$W/p19.json BUILDER_FLAKE="git+file://$W/r19$f?ref=main" "$@"; }
cl19() { print -r -- "$c" | grep '/complete' | grep -c "\"store_path\":\"$1\""; }
pub19() { typeset a; for a; do rec "${a%%@*}" 1 y "${a#*@}"; done >> "$W/p.tsv"; cp "$W/p.tsv" "$W/hc/registry/recipes.tsv"; }	# rows: <pname>@<out>
neg19() { [[ -n ${BLD3_BUILDER:-} ]] || { print "SKIP origin/main $1 negative control: BLD3_BUILDER unset (not counted as a pass)"; return 1; }; }
print x > "$W/bearer"
# 19a. lixi declined tomlc99 "cannot root" 43 times: `import <drv>` is a Nix path literal, which a '=' ends (0.pre+date=2022-04-04).
mk19 eq "eqd = mk \"qb-eqd-0.pre+date=2022-04-04-${W##*/}\" \"echo eqd-${W##*/} > \$out\" { };"
EQ19=$(e19 eq eqd); pub19 "eqd@$EQ19"; [[ $EQ19 == *=2022-04-04* ]] || no "fixture 19a: $EQ19"
r19 eqd > "$W/p19.json"
if neg19 "'='"; then S0=$S S=$BLD3_BUILDER; tk19 eq BUILDER_STATE=$W/st19ao; S=$S0
  has "decline eqd: cannot root .*qb-eqd-0.pre\+date=2022-04-04-" && [[ $(begun eqd) == 0 ]] &&
    ok "NEG origin/main's builder ($BLD3_BUILDER): a drv path with '=' cannot be rooted (import <path> is a parse error): declined" || no "BLD3 eqd: $(print -r -- "$out" | grep ' eqd')"; fi
tk19 eq BUILDER_STATE=$W/st19a; print -r -- "$out" | grep ' eqd' | sed 's/^/   19a /'
[[ $(begun eqd) == 1 && $(cl19 "$EQ19") == 1 ]] && has "eqd: published ${EQ19%%+*}" &&
  ok "a drv path with '=' (0.pre+date=...): rooted, built, published and claimed" || no "19a eqd: $(print -r -- "$out" | grep ' eqd')"
# 19b. go and clang declined "no attr ... evaluates to": their rowed outs come from go_1_27 and clang-unwrapped, while `go` and `clang`
# are other drvs. Here the attr gox evaluates to the job's (pname, version 1); the attr named for the pname is version 0.9.
GX19=gx${W##*.}	# an attr name: no '.' (bld.XXXXXX's would make it a path)
mk19 attr "$GX19 = mk \"$GX19-0.9\" \"echo 0.9 > \$out\" { pname = \"$GX19\"; version = \"0.9\"; };
    gox = mk \"$GX19-1\" \"echo 1 > \$out\" { pname = \"$GX19\"; version = \"1\"; };"
GO19=$(e19 attr gox) GN19=$(e19 attr "$GX19"); pub19 "$GX19@$GO19"; [[ $GO19 == *-$GX19-1 && $GN19 == *-$GX19-0.9 ]] || no "fixture 19b: $GO19 $GN19"
r19 "$GX19" > "$W/p19.json"
if neg19 "attr lookup"; then S0=$S S=$BLD3_BUILDER; tk19 attr BUILDER_STATE=$W/st19bo; S=$S0
  has "decline $GX19: no packages.x86_64-solaris attr at its commit\(s\) or .* evaluates to $GO19" && [[ $(bg9 "$GO19") == 0 ]] &&
    ok "NEG origin/main's builder: the rowed out comes from attr gox, and only the attrs named for the pname are tried: declined" || no "BLD3 gx: $(print -r -- "$out" | grep " $GX19")"; fi
tk19 attr BUILDER_STATE=$W/st19b; print -r -- "$out" | grep " $GX19" | sed 's/^/   19b /'
[[ $(bg9 "$GO19") == 1 && $(cl19 "$GO19") == 1 && $(cl19 "$GN19") == 0 && ! -e $GN19 ]] && has "$GX19: published $GO19 " &&
  grep -qx "gox${T}$GX19${T}1" "$W"/st19b/eval/*.x86_64-solaris.ids 2> /dev/null &&
  ok "the row's out from an attr not named for the pname (gox), found through the rev's eval index: published, claimed; 0.9 never built" ||
  no "19b: $(print -r -- "$out" | grep " $GX19")"
# 19c. nix 2.24's builtin:fetchurl child hung 56 min to 4 h 51 min on a solnix build host (a curl worker deadlock; stalled-download-
# timeout never fires): fwatch kills a fetch child with no progress and the step runs once more. hfa's FOD comes from a local server
# that hangs its first request for good, hfh's every request. The server is threaded (a hung request does not stop the next); the
# port is per run, and the FODs' names carry the run's tag (never substituted). BUILDER_FETCH_STALL=20 s here (1200 live).
HP19=$(( 20000 + RANDOM % 20000 )) FH19=86165608d8a58c9d0e6750524e9b970a0adfdab18645b20873dcbc88f186d9c7; mkdir -p "$W/hf19/bin" "$W/hf19/srv"
print qb-fetch > "$W/hf19/srv/a"; print qb-fetch > "$W/hf19/srv/h"
{ print "#!$GP"; cat <<'PY'
import http.server, os, socketserver, sys, time
d, port = sys.argv[1], int(sys.argv[2])
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        n = self.path.strip("/"); m = os.path.join(d, n + ".hung")
        open(os.path.join(d, "log"), "a").write(n + "\n")
        if n == "h" or not os.path.exists(m):
            open(m, "w").close(); time.sleep(100000)
        b = open(os.path.join(d, n), "rb").read(); self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
class S(socketserver.ThreadingMixIn, http.server.HTTPServer): daemon_threads = True
S(("127.0.0.1", port), H).serve_forever()
PY
} > "$W/hf19/srv.py"
"$GP" "$W/hf19/srv.py" "$W/hf19/srv" "$HP19" > /dev/null 2>&1 & HS19=$!
trap 'kill $HP $HS19 2> /dev/null; find "$W" -depth -delete' EXIT
# pstack, as fwatch calls it: the real one, plus the hang signature for this test's fetch children (a deadlocked child shows
# builtinFetchurl in its frames; this server's hang leaves the child in a read, where the real stack has no such frame)
{ print '#!/bin/sh'; print '/usr/bin/pstack "$@"; ls -l /proc/$1/path/cwd 2> /dev/null | grep -q "nix-build-qb-hf.-src-" && echo "  nix::builtinFetchurl (test signature)"'; print 'exit 0'; } > "$W/hf19/bin/pstack"
chmod +x "$W/hf19/bin/pstack"
mk19 fetch "hfa = mk \"qb-hfa-${W##*/}\" \"read x < \${src \"a\"}; echo \$x > \$out\" { };
    hfh = mk \"qb-hfh-${W##*/}\" \"read x < \${src \"h\"}; echo \$x > \$out\" { };" \
  "src = n: import <nix/fetchurl.nix> { url = \"http://127.0.0.1:$HP19/\${n}\"; name = \"qb-hf\${n}-src-${W##*/}\"; sha256 = \"$FH19\"; };"
HA19=$(e19 fetch hfa) HH19=$(e19 fetch hfh); pub19 "hfa@$HA19" "hfh@$HH19"; [[ -n $HA19 && -n $HH19 ]] || no "fixture 19c: $HA19 $HH19"
tk19f() { tk19 fetch BUILDER_PATH="$W/hf19/bin:$W/vp:$W/fk:$PATH" BUILDER_FETCH_STALL=20 BUILDER_FETCH_POLL=5 "$@"; }
r19 hfa > "$W/p19.json"
if neg19 "hung-fetch"; then : > "$W/hf19/srv/log"; rm -f "$W/hf19/srv/a.hung"; S0=$S S=$BLD3_BUILDER
  tk19f BUILDER_STATE=$W/st19co BUILDER_BUILD_SECS=90; S=$S0; print -r -- "$out" | grep ' hfa' | sed 's/^/   19co /'
  [[ $(begun hfa) == 0 && $(cl7 hfa) == 0 && ! -e $HA19 ]] && has "decline hfa: the first build of .* failed" &&
    ok "NEG origin/main's builder: a hung fetch holds the first build until BUILDER_BUILD_SECS (90 s here; 4 h live), no retry" || no "BLD3 hfa: $(print -r -- "$out" | grep ' hfa')"; fi
: > "$W/hf19/srv/log"; rm -f "$W/hf19/srv/a.hung"; typeset -F t19=$SECONDS
tk19f BUILDER_STATE=$W/st19c; t19=$(( SECONDS - t19 )); print -r -- "$out" | grep ' hfa' | sed 's/^/   19c /'
[[ $(begun hfa) == 1 && $(cl19 "$HA19") == 1 && $(grep -c '^a$' "$W/hf19/srv/log") == 2 ]] && has "hfa: published $HA19 " &&
  grep -q "qb-hfa-src-.* no progress for" "$W/st19c/fetch-kills" && grep -q 'killed a hung download (.*qb-hfa-src-' "$W/st19c/tried/"*qb-hfa-*.publog &&
  (( t19 < 600 )) && ok "a hung fetch (no progress, the hang on its stack): killed after BUILDER_FETCH_STALL, the build run once more, published (${t19%.*} s)" ||
  no "19c hfa: $(print -r -- "$out" | grep ' hfa') $(cat "$W/st19c/fetch-kills" 2> /dev/null)"
r19 hfh > "$W/p19.json"; : > "$W/hf19/srv/log"; tk19f BUILDER_STATE=$W/st19x; print -r -- "$out" | grep ' hfh' | sed 's/^/   19x /'
[[ $(begun hfh) == 0 && $(cl7 hfh) == 0 && $(grep -c '^h$' "$W/hf19/srv/log") == 2 ]] && ! ls "$W/st19x/tried/" | grep -q 'qb-hfh-.*\.pub$' &&
  has "decline hfh: the first build of .* failed .*: the host or an input, not the out .*not memo'd" &&
  ok "NEG a fetch that hangs every time: killed twice (one retry only), declined as the host's fault, never memo'd" || no "19x hfh: $(print -r -- "$out" | grep ' hfh')"
# fwatch alone: a busy child that is not nix (its CPU time moves, and no nix argv) is never killed
x=$( ( eval "$(sed -n '/^fwatch() {/,/^}/p' "$S")"; J=$W/fw19; BUILDER_STATE=$W/fw19; mkdir -p "$J"; BUILDER_FETCH_POLL=1 BUILDER_FETCH_STALL=2
  /usr/bin/bash -c 'while :; do :; done' & bp=$!; fwatch $$ & fp=$!; sleep 8; kill $fp; kill -0 $bp && print alive; kill $bp
  [[ -e $J/fetchkill.$$ || -e $W/fw19/fetch-kills ]] && print killed ) 2> /dev/null )
[[ $x == alive ]] && ok "fwatch never kills a process that is not a nix fetch child (a busy child of the step survives)" || no "fwatch: $x"
# fwatch in a non-global zone (lixu): the zone's processes chain up to zsched, its own parent, never to 1. A fake ps lists a nix
# outside the watched tree under it; fwatch must finish its poll. (Its walk spun for hours there and leaked one nawk per build.)
mkdir -p "$W/zs19"; { print '#!/bin/sh'; print 'case "$*" in "-e -o pid= -o ppid= -o args=") printf "%s\n" "9 9 zsched" "20 9 /usr/sbin/nscd" \
  "30 20 /nix/bin/nix" "40 9 ksh93 solnix-builder.sh";; *) exec /usr/bin/ps "$@";; esac'; } > "$W/zs19/ps"; chmod +x "$W/zs19/ps"
zs19() { ( eval "$(sed -n '/^fwatch() {/,/^}/p' "$1")"; J=$W/zs19; BUILDER_STATE=$W/zs19; BUILDER_FETCH_POLL=1 BUILDER_FETCH_STALL=600; PATH=$W/zs19:$PATH
  sleep 6 & sp=$!; fwatch $sp & fp=$!; sleep 4; pgrep -P $fp nawk > /dev/null && print spinning || print done; pkill -P $fp nawk; kill $fp $sp ) 2> /dev/null; }
x=$(zs19 "$S"); [[ $x == done ]] && ok "fwatch in a zone (a pid that is its own parent, a nix outside the tree): the walk ends each poll" || no "zone walk: $x"
if [[ -n ${ZS_BUILDER:-} ]]; then x=$(zs19 "$ZS_BUILDER")
  [[ $x == spinning ]] && ok "NEG origin/main's builder ($ZS_BUILDER): its walk spins in the zone's process tree" || no "ZS_BUILDER zone walk: $x"
else print "SKIP fwatch zone negative control: ZS_BUILDER unset (not counted as a pass)"; fi
kill $HS19 2> /dev/null
# 19d. nodejs-24 needs ~100 GB to link: BUILDER_MEMORY_HEAVY="nodejs-24=100" SKIPs nodejs 24.18.0 on a 32 GB host (plan rows only),
# plans nodejs 22, and a 128 GB host or an empty table plans it.
{ print -r -- "$H"; rec nodejs 24.18.0 y /nix/store/00000000000000000000000000000001-nodejs-24.18.0; rec nodejs 22.9.0 y /nix/store/00000000000000000000000000000002-nodejs-22.9.0; } > "$W/n19.tsv"
print "{\"rows\":[$(row nodejs 24.18.0 outdated)]}" > "$W/n19a.json"; print "{\"rows\":[$(row nodejs 22.9.0 outdated)]}" > "$W/n19b.json"
pl19() { env BUILDER_MEMORY_HEAVY="nodejs-24=100" "$@" ksh93 "$S" plan "$W/$P19" "$W/n19.tsv" 2> /dev/null < /dev/null; }
x=$(P19=n19a.json pl19 BUILDER_MEM_MB=32391; P19=n19b.json pl19 BUILDER_MEM_MB=32391; P19=n19a.json pl19 BUILDER_MEM_MB=131072; P19=n19a.json pl19 BUILDER_MEM_MB=32391 BUILDER_MEMORY_HEAVY=)
print -r -- "$x" | sed 's/^/   19d /'
[[ $(print -r -- "$x" | sed -n 1p) == 'nodejs SKIP (BUILDER_MEMORY_HEAVY: nodejs-24 needs 100 GB, this host has 32391 MB)' && $(print -r -- "$x" | sed -n 2p) == "nodejs BUILD "* &&
   $(print -r -- "$x" | sed -n 3p) == "nodejs BUILD "* && $(print -r -- "$x" | sed -n 4p) == "nodejs BUILD "* ]] &&
  ok "BUILDER_MEMORY_HEAVY nodejs-24=100: SKIP on a 32 GB host, nodejs 22 planned, a 128 GB host plans it, an empty table plans it" || no "19d: $x"
if neg19 "memory-class"; then x=$(P19=n19a.json S=$BLD3_BUILDER pl19 BUILDER_MEM_MB=32391)
  [[ $x == "nodejs BUILD "* ]] && ok "NEG origin/main's builder: nodejs 24 planned BUILD on a 32 GB host (only a BUILDER_SKIP entry stops it)" || no "BLD3 mem: $x"; fi
# 19e. A first publish of an out another publisher serves meanwhile (ghc-9.10.3 on a solnix build host: 2 h 53 min of NAR scan for an out
# served for hours): a nice wrapper publishes srvn's out to the fixture cache right after its first build here. The job skips
# pre-submit and the stage, never submits, and votes the served out.
mk19 srv "srvn = mk \"qb-srvn-${W##*/}\" \"echo srvn-${W##*/} > \$out\" { };"
SV19=$(e19 srv srvn); pub19 "srvn@$SV19"; [[ -n $SV19 ]] || no "fixture 19e"
mkdir -p "$W/nw19"; { print '#!/bin/sh'; print '/usr/bin/nice "$@"; r=$?'
  print 'case " $* " in *-qb-srvn-*) nix copy --to "file://$NWHC" "$NWOUT" > /dev/null 2>&1; XDG_CACHE_HOME=$NWX nix store sign --store "file://$NWHC" --key-file "$NWSK" "$NWOUT" > /dev/null 2>&1;; esac'
  print 'exit $r'; } > "$W/nw19/nice"; chmod +x "$W/nw19/nice"
tk19s() { tk19 srv BUILDER_PATH="$W/nw19:$W/vp:$W/fk:$PATH" NWHC=$W/hc NWOUT=$SV19 NWSK=$W/sk NWX=$W/fkst/x19 "$@"; }
ps19() { ls "$1/tried/" 2> /dev/null | grep -c "qb-$2-.*\.drv\^out\.presubmit$"; }
r19 srvn > "$W/p19.json"
if neg19 "served-meanwhile"; then S0=$S S=$BLD3_BUILDER; tk19s BUILDER_STATE=$W/st19eo; S=$S0
  [[ $(ps19 "$W/st19eo" srvn) == 1 ]] && ok "NEG origin/main's builder: the out served elsewhere after its first build, pre-submit (--check, the NAR scan) still runs" ||
    no "BLD3 srvn: $(print -r -- "$out" | grep ' srvn')"
  find "$W/hc" -name "$(print -r -- "${SV19#/nix/store/}" | cut -c1-32).narinfo" -exec rm -f {} +; fi	# unserved again
tk19s BUILDER_STATE=$W/st19e; print -r -- "$out" | grep ' srvn' | sed 's/^/   19e /'
[[ $(ps19 "$W/st19e" srvn) == 0 && $(begun srvn) == 0 && $(cl19 "$SV19") == 1 ]] && has "srvn: $SV19 is served now \(published elsewhere\): pre-submit-check" &&
  ok "an out served elsewhere after its first build here: pre-submit and the stage skipped, never submitted, the served out voted and claimed" ||
  no "19e srvn: $(print -r -- "$out" | grep ' srvn')"
# 19f. The drv gate's served-state probe blind (leaf mode's A0 "cannot judge": the cache did not answer it; cargo-readme on a solnix
# build host, 2026-11-18) says nothing of the out: a gates copy whose drv-gate prints that line. Never a refusal memo.
mk19 a0 "a0b = mk \"qb-a0b-${W##*/}\" \"echo a0b-${W##*/} > \$out\" { };"
AB19=$(e19 a0 a0b); pub19 "a0b@$AB19"; [[ -n $AB19 ]] || no "fixture 19f"
mkdir -p "$W/gates19"; cp -R "$W/gates/." "$W/gates19/"
# (leaf mode only has the probe: --closure, the builder's seed check, runs the real gate)
{ print '#!/bin/sh'; print "[ \"\$1\" = --closure ] && exec bash $W/gates/scripts/drv-gate.sh \"\$@\""
  print 'echo "FAIL A0 $2: the served-state probe does not see the served CA-lane path /nix/store/x-ca; leaf mode cannot judge"; exit 1'; } > "$W/gates19/scripts/drv-gate.sh"
r19 a0b > "$W/p19.json"
if neg19 "probe-blind"; then S0=$S S=$BLD3_BUILDER; tk19 a0 BUILDER_STATE=$W/st19fo BUILDER_GATES=$W/gates19; S=$S0
  [[ $(ls "$W/st19fo/tried/" 2> /dev/null | grep -c 'qb-a0b-.*\.pub$') == 1 ]] && ok "NEG origin/main's builder: the probe-blind A0 FAIL is memo'd as the out's refusal (a day)" ||
    no "BLD3 a0b: $(print -r -- "$out" | grep ' a0b')"; fi
tk19 a0 BUILDER_STATE=$W/st19f BUILDER_GATES=$W/gates19; print -r -- "$out" | grep ' a0b' | sed 's/^/   19f /'
[[ $(ls "$W/st19f/tried/" 2> /dev/null | grep -c 'qb-a0b-.*\.pub$') == 0 && $(begun a0b) == 0 ]] && has "decline a0b: the host, not the out, failed pre-submit-check.sh --leaf" &&
  ok "the drv gate's served-state probe blind (leaf mode cannot judge): the host's failure, not memo'd, a later tick retries" || no "19f a0b: $(print -r -- "$out" | grep ' a0b')"
# 20. A modified input (a root process wrote into it) makes the drv's build not the drv's. vin reads vdep at build time; a nix-store
# wrapper fails --verify-path for vdep while VPBAD names it, since damaging a real store path would need root and edit the store.
mk19 vin "vin = mk \"qb-vin-${W##*/}\" \"read x < \${dep}; echo \$x-in > \$out\" { }; vdep = dep;" "dep = mk \"qb-vdep-${W##*/}\" \"echo vdep-${W##*/} > \$out\" { };"
VI20=$(e19 vin vin) VD20=$(e19 vin vdep); pub19 "vin@$VI20"; [[ -n $VI20 && -n $VD20 ]] || no "fixture 20: $VI20 $VD20"
nix build --no-link "git+file://$W/r19vin?ref=main#packages.x86_64-solaris.vdep" >> "$W/fixture.log" 2>&1 || no "fixture 20: vdep does not build"
mkdir -p "$W/vp20"; { print '#!/bin/sh'; print '[ "$1" = --verify-path ] && [ -n "$VPBAD" ] && for p; do case $p in *"$VPBAD"*)'
  print '  echo "error: path '"'"'$p'"'"' was modified! expected hash '"'"'sha256:0'"'"', got '"'"'sha256:1'"'"'" >&2; exit 1;; esac; done'
  print "exec $W/vp/nix-store \"\$@\""; } > "$W/vp20/nix-store"; chmod +x "$W/vp20/nix-store"
tk20() { tk19 vin BUILDER_PATH="$W/vp20:$W/vp:$W/fk:$PATH" "$@"; }
r19 vin > "$W/p19.json"
if [[ -n ${G1_BUILDER:-} ]]; then S0=$S S=$G1_BUILDER; tk20 BUILDER_STATE=$W/st20o VPBAD=${VD20#/nix/store/}; S=$S0
  [[ $(begun vin) == 1 ]] && ok "NEG origin/main's builder ($G1_BUILDER): a drv whose input fails --verify-path is submitted" ||
    no "G1 vin: $(print -r -- "$out" | grep ' vin')"
  find "$W/hc" -name "$(print -r -- "${VI20#/nix/store/}" | cut -c1-32).narinfo" -exec rm -f {} +	# unserved again
else print "SKIP origin/main modified-input negative control: G1_BUILDER unset (not counted as a pass)"; fi
tk20 BUILDER_STATE=$W/st20 VPBAD=${VD20#/nix/store/}; print -r -- "$out" | grep ' vin' | sed 's/^/   20 /'
[[ $(begun vin) == 0 && $(cl19 "$VI20") == 0 && $(ls "$W/st20/tried/" 2> /dev/null | grep -c 'qb-vin-.*\.pub$') == 0 ]] &&
  has "decline vin: an input of .*qb-vin-.* fails nix-store --verify-path, so its build is not this drv's \(.*qb-vdep-.* was modified" &&
  ok "NEG an input fails --verify-path: declined before the stage, never submitted, not memo'd" || no "20 vin: $(print -r -- "$out" | grep ' vin')"
tk20 BUILDER_STATE=$W/st20; print -r -- "$out" | grep ' vin' | sed 's/^/   20b /'
[[ $(begun vin) == 1 && $(cl19 "$VI20") == 1 ]] && has "vin: published $VI20 " &&
  ok "the same drv once its inputs verify: the next tick publishes it (the input check passes intact inputs)" || no "20b vin: $(print -r -- "$out" | grep ' vin')"
rm -f "$W/bearer"
(( bad )) && print "RESULT: FAIL" || print "RESULT: PASS"
exit $bad
