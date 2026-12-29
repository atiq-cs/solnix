#!/bin/sh
# test-nvidia-guard.sh -- modules/config/nvidia-guard.sh against stub tools (no GPU, no EC, no reboot).
# The stub kstat prints the temperature in $T/temp (empty = unreadable), psta and pr3_sta from $T/psta and
# $T/pr3_sta (default 1 = powered). A sequence file $T/seq.<stat> gives one value per sample instead (the
# sample counter advances on each read of the temperature). PASS when the guard reboots exactly in the
# failure cases, never in the healthy one, and DRYRUN=1 only logs "would reboot".
# usage: sh scripts/test-nvidia-guard.sh   (GUARD=<file> tests another copy: the negative controls)
set -u
G=${GUARD:-$(cd "$(dirname "$0")/.." && pwd)/modules/config/nvidia-guard.sh}
T=$(mktemp -d "${TMPDIR:-/tmp}/nvguard.XXXXXX"); trap 'find "$T" -depth -delete' EXIT
mkdir -p "$T/bin"
for c in dmesg sync modload; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done
printf '#!/bin/sh\necho REBOOT >> "%s/reboots"\nexit 0\n' "$T" > "$T/bin/reboot"
# fuser names one fake GPU client, pid 999999; the stub kill records each signal sent to it.  $T/fuser.exact
# and $T/fuser.d hold what plain fuser and fuser -d print: nvidia clones a minor per open, so on the real
# driver plain fuser prints nothing (the clients-cloned cases empty fuser.exact).
# shellcheck disable=SC2016 # $1 belongs to the stub, not to this script
# $T/fuser.nodes (nouveau cases): fuser -d answers only when asked about exactly those nodes, as the real
# fuser finds no nouveau client through the nvidia nodes.  Every call's arguments go to $T/fuser.args.
printf '#!/bin/sh\necho "$*" >> %s/fuser.args\nif [ "$1" = -d ]; then shift\n  if [ -f %s/fuser.nodes ] && [ "$*" != "$(cat %s/fuser.nodes)" ]; then exit 0; fi\n  cat %s/fuser.d; else cat %s/fuser.exact; fi\n' "$T" "$T" "$T" "$T" "$T" > "$T/bin/fuser"
echo 999999 > "$T/fuser.d"; echo 999999 > "$T/fuser.exact"
# svcs names the bring-up's contract from $T/ctid (none by default); pgrep -c lists its processes
printf '#!/bin/sh\ncat %s/ctid 2>/dev/null\n' "$T" > "$T/bin/svcs"; printf '#!/bin/sh\necho 999998\n' > "$T/bin/pgrep"
cat > "$T/bin/kstat" <<EOF
#!/bin/sh
s=\${2##*:}; T=$T
if [ "\$s" = gput_C ] || [ "\$s" = tmp0_C ]; then f=\$T/temp; echo \$((\$(cat \$T/n 2>/dev/null || echo 0) + 1)) > \$T/n
elif [ "\$s" = rm_up ]; then f=\$T/rm_up  # absent unless a test sets it (a kernel without nvidia-oss patches/0005)
elif [ "\$s" = managed ]; then f=\$T/managed  # nouveau:0:gsp:managed, absent unless a test sets it
elif [ "\$s" = snaptime ]; then t=\$(cat \$T/up 2>/dev/null || echo 10); [ "\$t" = none ] || printf '%s\\t%s.5\\n' "\$2" "\$t"; exit 0  # seconds since boot
else f=\$T/\$s; [ -f \$f ] || [ -f \$T/seq.\$s ] || { printf '%s\\t1\\n' "\$2"; exit 0; }; fi
n=\$(cat \$T/n 2>/dev/null || echo 1)
if [ -f \$T/seq.\$s ]; then t=\$(sed -n "\${n}p" \$T/seq.\$s); [ -n "\$t" ] || t=\$(tail -1 \$T/seq.\$s)
else t=\$(cat \$f 2>/dev/null); fi
[ "\$t" = none ] && t=
[ -n "\$t" ] && printf '%s\\t%s\\n' "\$2" "\$t"
exit 0
EOF
chmod +x "$T"/bin/*
fail=0
run() {  # name want(reboot|ok|would) temp [env...]; psta/pr3_sta/seq.* files are set by the caller
  name=$1 want=$2; : > "$T/reboots"; : > "$T/log"; printf '%s' "$3" > "$T/temp"; rm -f "$T/n"; shift 3
  sed -e "s#^PATH=.*#PATH=$T/bin:/usr/bin:/bin:$PATH#" \
      -e "s#kill -\"\$1\" \"\$p\"#echo \"\$1\" >> $T/sigs#" "$G" > "$T/g.sh"; : > "$T/sigs"
  env MAXT=80 INTERVAL=0 SAMPLES=50 LOG="$T/log" OKFILE="$T/ok" "$@" sh "$T/g.sh" > /dev/null 2>&1
  got=ok; grep -q 'would reboot' "$T/log" && got=would; grep -q REBOOT "$T/reboots" && got=reboot
  if [ "$got" = "$want" ]; then echo "PASS $name ($got)"; else echo "FAIL $name: want $want, got $got"; tail -2 "$T/log"; fail=1; fi
}
run healthy        ok     52
run hot            reboot 94
run at-limit       reboot 80
run unreadable     reboot ""
run garbage        reboot "?"
run negative       reboot -1
run dryrun-hot     would  94 DRYRUN=1
run dryrun-quiet   ok     52 DRYRUN=1
# runtime D3cold: no reading is fine only while the hardware says the GPU is off
off() { printf '%s' "$1" > "$T/psta"; printf '%s' "$2" > "$T/pr3_sta"; }
off 0 0; run off-both-0       ok     -1
off 0 0; run off-empty        ok     ""
off 0 1; run off-psta-only    reboot -1
off 1 0; run off-sta-only     reboot -1
off "" 0; run off-psta-unread reboot -1
off 0 0; run off-but-hot      reboot 94
rm -f "$T/psta" "$T/pr3_sta"
# off -> on: up to GRACE (5 here) unreadable samples while powered, then a reading
printf '%s\n' -1 -1 -1 -1 -1 -1 55 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run on-grace-ok       ok     x SAMPLES=7 GRACE=5
printf '%s\n' -1 -1 -1 -1 -1 -1 -1 55 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run on-grace-over     reboot x SAMPLES=8 GRACE=5
# no grace without a preceding off: powered and unreadable from the first sample
printf '%s\n' -1 55 > "$T/seq.gput_C"; printf '%s\n' 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run no-off-no-grace   reboot x SAMPLES=2
rm -f "$T"/seq.*
# no RM: a warm reading does not reboot; MAXT (80) does once the reading is not falling
run warm-start       ok     75
run dryrun-warm      ok     75 DRYRUN=1
printf '%s\n' 75 78 81 > "$T/seq.gput_C"; run unmanaged-rising      reboot x SAMPLES=3
printf '%s\n' 75 78 81 > "$T/seq.gput_C"; run unmanaged-rising-dry  would  x SAMPLES=3 DRYRUN=1
printf '%s\n' 86 83 80 79 > "$T/seq.gput_C"; run unmanaged-falling   ok     x SAMPLES=4
printf '%s\n' -1 -1 75 > "$T/seq.gput_C"; printf '%s\n' 0 0 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run warm-first-after-off ok     x SAMPLES=3
rm -f "$T"/seq.*
# EXPECT_OFF=1 (rtd3: tzmon keeps its boot-time power-off). The NORMAL start: off, no reading, psta 0, pr3_sta 0.
off 0 0; run cold-start-off        ok     -1 EXPECT_OFF=1
off 0 0; run cold-start-off-empty  ok     "" EXPECT_OFF=1
# negative controls: anything powered at the first sample means tzmon did not cut it -> reboot
off 1 1; run expect-off-hot        reboot 75 EXPECT_OFF=1
off 1 1; run expect-off-powered-cool reboot 45 EXPECT_OFF=1
off 0 0; run expect-off-reading-off reboot 45 EXPECT_OFF=1
off 1 0; run expect-off-psta-on    reboot -1 EXPECT_OFF=1
off 0 1; run expect-off-pr3-on     reboot -1 EXPECT_OFF=1
off "" 0; run expect-off-psta-unread reboot -1 EXPECT_OFF=1
off 0 0; run expect-off-dryrun     would  45 EXPECT_OFF=1 DRYRUN=1
# Not a boot (a live switch restarted the guard, or enabled it for the first time): the cold attach powered the GPU
# long ago, so the first-sample rule does not apply.  The stub kstat answers snaptime from $T/up (default 10, a
# boot).  2026-12-28, lixi: 68 C powered, 82000 s up, must not reboot.  The limits still apply from that first
# sample: 94 C powered reboots.  At the edge of the window it is still a boot.  Unreadable uptime is a boot.
echo 82000 > "$T/up"; off 1 1; run switch-powered-warm    ok     68 EXPECT_OFF=1
echo 82000 > "$T/up"; off 1 1; run switch-powered-hot     reboot 94 EXPECT_OFF=1
echo 120 > "$T/up";   off 1 1; run boot-window-edge       reboot 68 EXPECT_OFF=1
echo 121 > "$T/up";   off 1 1; run boot-window-past       ok     68 EXPECT_OFF=1
echo none > "$T/up";  off 1 1; run uptime-unreadable      reboot 68 EXPECT_OFF=1
echo 30 > "$T/up";    off 1 1; run boot-window-own        ok     68 EXPECT_OFF=1 BOOTWIN=20
# A late start may fall inside a power-on: powered and no reading yet.  It gets the off -> on grace, and a sensor
# that stays unreadable past the grace still reboots.
echo 82000 > "$T/up"; off 1 1; printf '%s\n' -1 -1 -1 55 > "$T/seq.gput_C"; run switch-powering-on  ok     x EXPECT_OFF=1 SAMPLES=4 GRACE=5
echo 82000 > "$T/up"; off 1 1; printf '%s\n' -1 > "$T/seq.gput_C";          run switch-stays-unread reboot x EXPECT_OFF=1 SAMPLES=8 GRACE=5
rm -f "$T"/seq.*
rm -f "$T/up"
rm -f "$T/psta" "$T/pr3_sta"
# off at start, then the cold attach powers it on: grace, then a reading below COLDT
printf '%s\n' -1 -1 -1 48 48 > "$T/seq.gput_C"; printf '%s\n' 0 0 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run cold-attach-on        ok     x SAMPLES=5 EXPECT_OFF=1
# 2026-11-20 15:07Z on the X1 Extreme Gen 5 (BE 61f): off, the cold attach powers it on, RM up and released, then one reading of
# 75 C with no RM as RTD3 cuts the power. The old guard rebooted here (first unmanaged reading >= MAXT - 10).
printf '%s\n' -1 -1 -1 -1 -1 -1 -1 75 -1 -1 > "$T/seq.gput_C"; printf '%s\n' 0 0 0 0 0 1 1 1 0 0 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run replay-20261120       ok     x SAMPLES=10 EXPECT_OFF=1
# ... and if RTD3 does not cut it and it heats past MAXT, the guard reboots
printf '%s\n' -1 -1 72 75 78 81 83 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run cold-attach-heats     reboot x SAMPLES=7 EXPECT_OFF=1
# 2026-11-17 13:53Z on the X1 Extreme Gen 5 (a kernel without rm_up): off at start, the probe powers it on and RM starts, one
# reading of 70 C 2 s later, off again. The old guard rebooted here; RM init is not an unmanaged GPU.
printf '%s\n' -1 -1 -1 -1 -1 70 -1 -1 > "$T/seq.gput_C"; printf '%s\n' 0 0 0 0 0 1 0 0 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run replay-20261117       ok     x SAMPLES=8 EXPECT_OFF=1
# ... but at RMMAXT (93) even that one reading reboots
printf '%s\n' -1 -1 93 -1 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 0 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run unmanaged-rmmaxt      reboot x SAMPLES=4 EXPECT_OFF=1
# RM manages the GPU (rtd3 rm_up 1, nvidia-oss patches/0005): RM throttles, as on Linux (87 C at target there)
printf '%s\n' -1 72 85 89 89 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 1 1 1 > "$T/seq.rm_up"
run rm-managed-hot        ok     x SAMPLES=5 EXPECT_OFF=1
printf '%s\n' -1 72 85 93 > "$T/seq.gput_C"; run rm-managed-rmmaxt reboot x SAMPLES=4 EXPECT_OFF=1
printf '%s\n' -1 72 85 93 > "$T/seq.gput_C"; run rm-managed-dryrun would x SAMPLES=4 EXPECT_OFF=1 DRYRUN=1
# RM-managed steps before RMMAXT (93): stop the GPU's clients at HOLDT (88), resume them at RESUMET (82)
printf '%s\n' -1 80 88 89 84 82 80 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 1 1 1 1 1 > "$T/seq.rm_up"
run rm-hold-resume        ok     x SAMPLES=7 EXPECT_OFF=1
sigs() {  # sigs name want: the signals the guard sent its fake client, in order
  if [ "$(tr '\n' ' ' < "$T/sigs")" = "$2" ]; then echo "PASS $1 signals"; else echo "FAIL $1 signals: $(tr '\n' ' ' < "$T/sigs")"; fail=1; fi; }
sigs rm-hold-resume "STOP CONT "
# ... and at KILLT (91) kill them: TERM, CONT, KILL; still no reboot under RMMAXT
printf '%s\n' -1 80 88 91 85 > "$T/seq.gput_C"
run rm-kill               ok     x SAMPLES=5 EXPECT_OFF=1
sigs rm-kill "STOP TERM CONT KILL "
# DRYRUN logs the steps and signals nothing
printf '%s\n' -1 80 88 91 85 > "$T/seq.gput_C"
run rm-kill-dryrun        ok     x SAMPLES=5 EXPECT_OFF=1 DRYRUN=1
sigs rm-kill-dryrun ""
grep -q 'killing its clients' "$T/log" || { echo "FAIL rm-kill-dryrun: no kill logged"; fail=1; }
# 2026-11-25 on the X1 Extreme Gen 5: the client's fd names a cloned minor, so plain fuser found no one
# ("0 stopped", "0 TERMed") and only the 93 C reboot acted.  The guard must find it by device instance.
: > "$T/fuser.exact"
printf '%s\n' -1 80 88 91 85 > "$T/seq.gput_C"
run clients-cloned        ok     x SAMPLES=5 EXPECT_OFF=1
sigs clients-cloned "STOP TERM CONT KILL "
# the bring-up (site/solnix-nvidia, contract 77) holds the GPU too: never signal it
echo "999998 999999" > "$T/fuser.d"; echo 77 > "$T/ctid"
printf '%s\n' -1 80 88 91 85 > "$T/seq.gput_C"
run clients-not-bringup   ok     x SAMPLES=5 EXPECT_OFF=1
grep -q '1 stopped' "$T/log" || { echo "FAIL clients-not-bringup: $(grep -o '[0-9]* stopped' "$T/log")"; fail=1; }
echo 999999 > "$T/fuser.d"; echo 999999 > "$T/fuser.exact"; rm -f "$T/ctid"
rm -f "$T"/seq.*
printf '%s\n' -1 72 85 89 89 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 1 1 1 > "$T/seq.rm_up"
# the sensor stops reading while RM manages it: GRACE (5) samples, then too hot if the last reading was hot
printf '%s\n' -1 72 -1 -1 -1 -1 -1 75 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 1 1 1 1 1 1 > "$T/seq.rm_up"
run rm-unreadable-grace   ok     x SAMPLES=8 EXPECT_OFF=1 GRACE=5
printf '%s\n' -1 72 -1 -1 -1 -1 -1 -1 75 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 1 1 1 1 1 1 1 > "$T/seq.rm_up"
run rm-unreadable-cool    ok     x SAMPLES=9 EXPECT_OFF=1 GRACE=5
printf '%s\n' -1 85 -1 -1 -1 -1 -1 -1 75 > "$T/seq.gput_C"
run rm-unreadable-over    reboot x SAMPLES=9 EXPECT_OFF=1 GRACE=5
rm -f "$T"/seq.*
# 2026-11-26 16:39:26-28Z on the X1 Extreme Gen 5: off, the cold attach powers it on, one reading of 62 C with no RM,
# then -1 with the GPU still powered (psta 1, pr3_sta 0).  The guard rebooted on that -1 (and 3 times on 11-24).
printf '%s\n' -1 -1 -1 62 -1 -1 -1 -1 -1 -1 > "$T/seq.gput_C"; printf '%s\n' 0 0 0 1 1 1 1 1 0 0 > "$T/seq.psta"
printf '%s\n' 0 0 0 0 0 0 0 0 0 0 > "$T/seq.pr3_sta"
printf '%s\n' 0 0 0 0 0 0 0 0 0 0 > "$T/seq.rm_up"
run replay-20261126       ok     x SAMPLES=10 EXPECT_OFF=1
# ... the sensor stays blind with the GPU powered: past GRACE a cool last reading still does not reboot
printf '%s\n' 0 0 0 1 > "$T/seq.psta"
run cold-attach-blind-cool ok    x SAMPLES=50 EXPECT_OFF=1 GRACE=5
grep -q 'not rebooting' "$T/log" || { echo "FAIL cold-attach-blind-cool: nothing logged"; fail=1; }
# ... but once 1 C per 15 samples from the last reading (78 C) reaches MAXT (80), it does
printf '%s\n' -1 78 -1 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 > "$T/seq.psta"
run blind-warm-reboots    reboot x SAMPLES=40 EXPECT_OFF=1 GRACE=5
grep -q 'last reading 78 C, 30 samples ago' "$T/log" || { echo "FAIL blind-warm-reboots: $(tail -1 "$T/log")"; fail=1; }
# ... and a blind sensor whose last unmanaged reading was hot (83 C, falling) reboots after GRACE
printf '%s\n' -1 86 83 -1 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
run unmanaged-hot-blind   reboot x SAMPLES=12 EXPECT_OFF=1 GRACE=5
# RM goes down (an RM failure) with the GPU still powered and warm: the unmanaged limits are back after RMWAIT
printf '%s\n' -1 85 85 85 85 85 85 85 > "$T/seq.gput_C"; printf '%s\n' 0 1 1 1 1 1 1 1 > "$T/seq.psta"; cp "$T/seq.psta" "$T/seq.pr3_sta"
printf '%s\n' 0 1 0 0 0 0 0 0 > "$T/seq.rm_up"
run rm-lost-hot           reboot x SAMPLES=8 EXPECT_OFF=1
printf '%s\n' 0 1 0 0 1 1 > "$T/seq.rm_up"; run rm-back-in-time ok x SAMPLES=6 EXPECT_OFF=1
# RM drops at 87 C and the GPU heats: MAXT trips on the first unmanaged reading that is not falling
printf '%s\n' -1 87 88 > "$T/seq.gput_C"; printf '%s\n' 0 1 0 > "$T/seq.rm_up"; run rm-lost-rising reboot x SAMPLES=3 EXPECT_OFF=1 RMWAIT=1
rm -f "$T"/seq.*
# DRIVER=nouveau: "managed" is nouveau:0:gsp:managed and the clients are nouveau's card/renderD holders.  An idle
# GPU under nouveau is in D3hot with the slot still powered, so it has readings (psta 1, pr3_sta 1: the defaults).
# NB: rm_up is never set in these cases, so a guard reading nvidia's kstat sees an unmanaged GPU.  nouveau clones a
# minor per open (nouveau_illumos.c), so plain fuser finds no client, as with nvidia.
echo "/dev/dri/card0 /dev/dri/renderD128" > "$T/fuser.nodes"; : > "$T/fuser.exact"
printf '%s\n' 72 85 89 89 > "$T/seq.gput_C"; printf '%s\n' 1 1 1 1 > "$T/seq.managed"
run nouveau-managed-hot   ok     x SAMPLES=4 DRIVER=nouveau
# ... the negative control: the same GPU without DRIVER=nouveau is judged unmanaged and rebooted at MAXT (80)
run nouveau-as-nvidia     reboot x SAMPLES=4
# ... GSP-RM stops answering at 85 C (an RPC timeout: managed 0): the unmanaged limits are back
printf '%s\n' 85 85 85 85 85 > "$T/seq.gput_C"; printf '%s\n' 1 0 0 0 0 > "$T/seq.managed"
run nouveau-gsp-lost      reboot x SAMPLES=5 DRIVER=nouveau
# ... idle and powered off by N5 (managed 0, D3hot, cool): no reboot
printf '%s\n' 50 49 48 47 > "$T/seq.gput_C"; printf '%s\n' 0 0 0 0 > "$T/seq.managed"
run nouveau-idle-d3hot    ok     x SAMPLES=4 DRIVER=nouveau
# the steps under nouveau: stop at HOLDT, kill at KILLT, found through fuser -d on nouveau's nodes
: > "$T/fuser.args"; printf '%s\n' 80 88 91 85 > "$T/seq.gput_C"; printf '%s\n' 1 1 1 1 > "$T/seq.managed"
run nouveau-kill          ok     x SAMPLES=4 DRIVER=nouveau
sigs nouveau-kill "STOP TERM CONT KILL "
grep -q -- '-d /dev/dri/card0 /dev/dri/renderD128' "$T/fuser.args" || { echo "FAIL nouveau-kill: fuser args $(tr '\n' ';' < "$T/fuser.args")"; fail=1; }
# ... the negative control: asked about the nvidia nodes (no DRIVER), fuser finds no nouveau client: nothing signalled
printf '%s\n' 80 88 91 85 > "$T/seq.gput_C"; printf '%s\n' 1 1 1 1 > "$T/seq.rm_up"
run nouveau-clients-nvnodes ok   x SAMPLES=4
sigs nouveau-clients-nvnodes ""
rm -f "$T/seq.rm_up"
# ... a hybrid laptop where i915 is card0: DRMNODES names nouveau's card1/renderD129, and only those are asked
echo "/dev/dri/card1 /dev/dri/renderD129" > "$T/fuser.nodes"
printf '%s\n' 80 88 91 85 > "$T/seq.gput_C"
run nouveau-kill-card1    ok     x SAMPLES=4 DRIVER=nouveau "DRMNODES=/dev/dri/card1 /dev/dri/renderD129"
sigs nouveau-kill-card1 "STOP TERM CONT KILL "
printf '%s\n' 80 88 91 85 > "$T/seq.gput_C"
run nouveau-kill-card0-wrong ok  x SAMPLES=4 DRIVER=nouveau
sigs nouveau-kill-card0-wrong ""
rm -f "$T/fuser.nodes" "$T"/seq.*; echo 999999 > "$T/fuser.exact"
# nouveau with nouveau.conf pr3=1: an idle GPU is cut (D3cold, src/drm-port/dgpu-pr3), so it has no reading, and
# the guard accepts that only when the power resource and the power GPIO both say off, as for nvidia's RTD3
echo 0 > "$T/managed"
off 0 0; run nouveau-off-d3cold       ok     "" SAMPLES=5 DRIVER=nouveau
# ... the negative controls: the slot reads powered (the cut failed, or the sensor broke) with no reading
off 1 0; run nouveau-off-psta-on      reboot "" SAMPLES=40 DRIVER=nouveau GRACE=5
off 0 1; run nouveau-off-pr3-on       reboot "" SAMPLES=40 DRIVER=nouveau GRACE=5
rm -f "$T/managed" "$T/psta" "$T/pr3_sta"
# nouveau with nvidia.pr3 (EXPECT_OFF=1): tzmon keeps its boot cut, so the FIRST sample must see the GPU off
# (no reading, psta 0, pr3_sta 0), exactly as for nvidia's rtd3.  The cold attach (site/solnix-nouveau-up)
# brings it on later.  EXPECT_OFF is driver-agnostic in the guard; these prove it under DRIVER=nouveau.
echo 0 > "$T/managed"
off 0 0; run nouveau-pr3-cold-start     ok     -1 SAMPLES=5 DRIVER=nouveau EXPECT_OFF=1
off 0 0; run nouveau-pr3-cold-start-empty ok   "" SAMPLES=5 DRIVER=nouveau EXPECT_OFF=1
# ... the negative controls: the dGPU is powered at the first sample (tzmon did not cut it), so reboot
off 1 1; run nouveau-pr3-powered-hot    reboot 75 DRIVER=nouveau EXPECT_OFF=1
off 1 0; run nouveau-pr3-powered-psta   reboot -1 DRIVER=nouveau EXPECT_OFF=1
off 0 1; run nouveau-pr3-powered-pr3    reboot -1 DRIVER=nouveau EXPECT_OFF=1
off 0 0; run nouveau-pr3-reading-off    reboot 45 DRIVER=nouveau EXPECT_OFF=1
rm -f "$T/managed" "$T/psta" "$T/pr3_sta"
# the bring-up (nvidia-up.sh) must refuse to start RM unless the guard renews OKFILE
U=$(dirname "$G")/nvidia-up.sh
for c in devfsadm dumpadm mdb; do printf '#!/bin/sh\nexit 0\n' > "$T/bin/$c"; done; chmod +x "$T"/bin/*
sed -e "s#^PATH=.*#PATH=$T/bin:/usr/bin:/bin:$PATH#" -e "s#sleep 10#sleep 1#" "$U" > "$T/u.sh"
: > "$T/log"; rm -f "$T/ok"; PROBE=/bin/false LOG="$T/log" OKFILE="$T/ok" sh "$T/u.sh" > /dev/null 2>&1
if grep -q 'guard is not sampling' "$T/log"; then echo "PASS up-without-guard (refused)"; else echo "FAIL up-without-guard"; fail=1; fi
: > "$T/log"; ( while :; do touch "$T/ok"; /bin/sleep 0.2; done ) & tp=$!
PROBE=/bin/false LOG="$T/log" OKFILE="$T/ok" sh "$T/u.sh" > /dev/null 2>&1; kill $tp
if grep -q 'guard is not sampling' "$T/log"; then echo "FAIL up-with-guard (refused)"; fail=1; else echo "PASS up-with-guard (past the guard check: $(grep -o 'FAILED: no /dev/nvidiactl' "$T/log"))"; fi
exit $fail
