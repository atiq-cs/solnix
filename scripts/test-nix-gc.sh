#!/bin/sh
# test-nix-gc.sh [repo]: nix.gc (modules/config/nix-gc.{nix,sh}), the schedule arithmetic, the order
# of a pass, and what the module evaluates to.  POSIX sh; the eval checks need nix with flakes and a
# committed tree, and are skipped with NIX_GC_NO_EVAL=1.
#
#   sh scripts/test-nix-gc.sh        # exits 0 on pass, 1 on any FAIL
# shellcheck disable=SC2015,SC2016 # `a && ok || no` reports either way; the fake scripts keep their $VARs for later
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}; S=$F/modules/config/nix-gc.sh
T=$(mktemp -d); trap 'rm -r "$T"' EXIT
bad=0
ok() { echo "ok   $*"; }
no() { echo "FAIL $*"; bad=1; }

# --- last_due: Saturday 2026-12-26 05:31:20 UTC is 1798263080; midnight was 1798243200 ---
NOW=1798263080 MID=1798243200 SSM=19880
due() { sh "$S" --last-due $NOW "$1" "$2" $SSM "$3"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1: got $2, want $3"; }
eq "hourly: the top of this hour"                 "$(due 6 26 h)"          $((MID + 5 * 3600))
eq "daily: last midnight"                         "$(due 6 26 d:0)"        $MID
eq "03:15, already past today: today"             "$(due 6 26 d:11700)"    $((MID + 11700))
eq "05:31:20, this very second: now"              "$(due 6 26 d:19880)"    $NOW
eq "23:59, not yet today: yesterday"              "$(due 6 26 d:86340)"    $((MID - 86400 + 86340))
eq "weekly (Mon 00:00), on a Saturday: 5 days ago" "$(due 6 26 w:1:0)"     $((MID - 5 * 86400))
eq "Sat 04:30, on a Saturday after it: today"     "$(due 6 26 w:6:16200)"  $((MID + 16200))
eq "Sat 23:00, on a Saturday before it: last week" "$(due 6 26 w:6:82800)" $((MID - 7 * 86400 + 82800))
eq "Sun 00:00, on a Saturday: 6 days ago"         "$(due 6 26 w:7:0)"      $((MID - 6 * 86400))
eq "monthly, on the 26th: 25 days ago"            "$(due 6 26 m)"          $((MID - 25 * 86400))
eq "monthly, on the 1st: last midnight"           "$(due 2 1 m)"           $MID
sh "$S" --last-due $NOW 6 26 $SSM bogus > /dev/null 2>&1; eq "NEG a spec it does not know: exit 64" $? 64

# --- a pass, with fakes: roots, collect, reap, and collect again only when a BE went ---
cat > "$T/reap" <<'EOF2'
#!/bin/sh
echo "reap ${1:-all}" >> "$LOG"
[ "${1:-}" = roots ] && exit "${ROOTS_RC:-0}"
[ -z "${REAPED:-}" ] || echo "reap-be: destroyed $REAPED (generation 1 is deleted)"
EOF2
printf '#!/bin/sh\necho collect >> "$LOG"\n' > "$T/collect"; chmod +x "$T/reap" "$T/collect"
LOG=$T/log; export LOG
# ksh93 (illumos /sbin/sh) does not export `VAR=x run`'s VAR to what the function runs, so these are globals
REAPED='' ROOTS_RC=0 DATES=d:11700; export REAPED ROOTS_RC
run() { : > "$LOG"; NIX_GC_STATE=$T/st NIX_GC_COLLECT=$T/collect REAP_BE=$T/reap NIX_GC_DATES=$DATES sh "$S" "$@" > "$T/out" 2>&1; }
seq_is() { [ "$(tr '\n' ',' < "$LOG")" = "$2" ] && ok "$1" || no "$1: ran '$(tr '\n' ',' < "$LOG")', want '$2'"; }
run --once;             seq_is "pass: roots, collect, reap"                       "reap roots,collect,reap all,"
REAPED=solnix-1; run --once; seq_is "pass: a BE went, so collect once more"       "reap roots,collect,reap all,collect,"; REAPED=''
printf '#!/bin/sh\necho "collect $*" >> "$LOG"\n' > "$T/collect2"; chmod +x "$T/collect2"
: > "$LOG"; NIX_GC_COLLECT="$T/collect2 --max-freed \$((2 * 1024))" REAP_BE=$T/reap sh "$S" --once > /dev/null 2>&1
seq_is "the collect command is shell text (NixOS's --max-freed example)" "reap roots,collect --max-freed 2048,reap all,"
ROOTS_RC=1; run --once; rc=$?
seq_is "NEG reap-be roots fails: nothing is collected" "reap roots,"
[ $rc != 0 ] && ok "NEG reap-be roots fails: exit $rc" || no "NEG reap-be roots fails: exit 0"
grep -v 'guard:roots$' "$S" > "$T/mutant.sh"
: > "$LOG"; NIX_GC_COLLECT=$T/collect REAP_BE=$T/reap sh "$T/mutant.sh" --once > /dev/null 2>&1
grep -x collect "$LOG" > /dev/null && ok "NEG without guard:roots: it collects anyway (the case above can fail)" || no "NEG without guard:roots: still no collect"
ROOTS_RC=0

# --- the loop's tick: first start only stamps; a date that came due since the stamp runs once ---
tick() { run --tick "$1" 6 26 "$2"; }
tick $((MID + 11000)) 11000; seq_is "first start at 03:03: stamp only, no run" ""
tick $((MID + 11060)) 11060; seq_is "03:04: 03:15 is not due" ""
tick $((MID + 11700)) 11700; seq_is "03:15: due, runs" "reap roots,collect,reap all,"
tick $((MID + 11760)) 11760; seq_is "03:16: not again" ""
tick $((MID + 86400 + 40000)) 40000; seq_is "next day 11:06, off since: the missed 03:15 runs (persistent)" "reap roots,collect,reap all,"
tick $((MID + 86400 + 40060)) 40060; seq_is "a minute later: not again" ""
echo $((MID + 9 * 86400)) > "$T/st/stamp"
tick $((MID + 86400 + 50000)) 50000; seq_is "the clock went back: no run, stamp reset" ""
eq "the stamp is now the present" "$(cat "$T/st/stamp")" $((MID + 86400 + 50000))
DATES="d:86340 h"; tick $((MID + 86400 + 54000)) 54000; seq_is "two dates, the second due (hourly): runs once" "reap roots,collect,reap all,"; DATES=d:11700
grep -v 'guard:due$' "$S" > "$T/mutant.sh"
: > "$LOG"; NIX_GC_STATE=$T/st NIX_GC_COLLECT=$T/collect REAP_BE=$T/reap NIX_GC_DATES=d:11700 sh "$T/mutant.sh" --tick $((MID + 86400 + 54060)) 6 26 54060 > /dev/null 2>&1
grep -x collect "$LOG" > /dev/null && ok "NEG without guard:due: it runs every tick (the not-again cases can fail)" || no "NEG without guard:due: still no run"

# --- the module ---
if [ "${NIX_GC_NO_EVAL:-0}" != 1 ]; then
ev() { nix eval --json --impure --expr "let f = builtins.getFlake \"git+file://$F\";
  c = (f.lib.solnixSystem { system = \"x86_64-solaris\"; pkgs = f.lib.mkPkgs { };
    modules = [ $F/configurations/base.nix ($2) ]; }).config; in $1" 2>&1; }
want() { # want <name> <expect-regex> <expr> <module>
  out=$(ev "$3" "$4" | tail -1)
  if echo "$out" | grep -qE "$2"; then ok "$1"; else no "$1: got: $(echo "$out" | cut -c1-300)"; fi; }
want "off by default: no service" '^false$' 'c.smf.services ? nix-gc' '{ }'
want "the record reap-be needs is made at boot, before multi-user, by default" '^\["/sbin/sh /nix/store/[a-z0-9]{32}-reap-be note","transient",\["svc:/milestone/multi-user:default"\],true\]$' \
  'with c.smf.services.solnix-be-record; [ start.exec model dependents enable ]' '{ }'
want "automatic: a contract loop, svc:/system/nix-gc, default 03:15" '^\["/sbin/sh /nix/store/[a-z0-9]{32}-nix-gc.sh &",":kill","contract","svc:/system/nix-gc:default","d:11700"\]$' \
  'with c.smf.services.nix-gc; [ start.exec stop.exec model fmri environment.NIX_GC_DATES ]' '{ nix.gc.automatic = true; }'
want "every accepted form of dates" '^"w:1:0 w:6:16200 h m d:0 d:86340 w:7:0"$' 'c.smf.services.nix-gc.environment.NIX_GC_DATES' \
  '{ nix.gc.automatic = true; nix.gc.dates = [ "weekly" "Sat 04:30" "hourly" "monthly" "daily" "23:59" "Sun 00:00" ]; }'
want "dates as one string" '^"w:1:0"$' 'c.smf.services.nix-gc.environment.NIX_GC_DATES' '{ nix.gc.automatic = true; nix.gc.dates = "weekly"; }'
want "options reach nix-collect-garbage" '^"/nix/store/[a-z0-9]{32}-nix-[0-9.]+/bin/nix-collect-garbage --delete-older-than 30d"$' 'c.smf.services.nix-gc.environment.NIX_GC_COLLECT' \
  '{ nix.gc.automatic = true; nix.gc.options = "--delete-older-than 30d"; }'
for d in '*-*-* 03:15:00' 'Mon..Fri 03:15' '24:00' '03:60' 'Sat' 'Xyz 03:15' '3:15' 'fortnightly' 'Mon *-*-* 00:00:00' 'weekly UTC'; do
  want "NEG dates \"$d\": the build fails and says what is accepted" 'nix.gc.dates: cannot schedule.*accepts' 'c.system.assertionsChecked' "{ nix.gc.automatic = true; nix.gc.dates = [ \"03:15\" \"$d\" ]; }"
done
want "NEG dates [ ]: the build fails" 'nix.gc.dates: cannot schedule an empty list' 'c.system.assertionsChecked' '{ nix.gc.automatic = true; nix.gc.dates = [ ]; }'
want "NEG automatic without nix.enable: the build fails" 'nix.gc.automatic requires nix.enable' 'c.system.assertionsChecked' '{ nix.gc.automatic = true; nix.enable = false; }'
want "a bad date is not checked while automatic is off" '^true$' 'c.system.assertionsChecked' '{ nix.gc.dates = "fortnightly"; }'
fi

[ $bad = 0 ] && echo "PASS test-nix-gc" || echo "FAILED test-nix-gc"
exit $bad
