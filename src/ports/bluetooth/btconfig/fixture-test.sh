#!/bin/sh
# fixture-test.sh <btconfig> <btfx> <netbt> <sockbt> <polltest>: btconfig(8) end to end through sockbt and netbt, against
# misc/btfx's transcript units (solnix; bluetooth-phase1-plan.md P8). Root, on a host where nothing else uses
# Bluetooth (no ubt unit, no other PF_BLUETOOTH user): it loads netbt and sockbt by path if they are not loaded,
# registers `33 4 1 sockbt` if it is not registered, loads btfx, and undoes what it did. Prints one PASS/FAIL line
# per check; exit 0 only if every check passes. The unprivileged checks run as nobody.
#   poll   polltest btfx0: queued events wake poll(POLLIN) within 1 s; an empty socket is not readable
#   btfx0  up, -v, inquiry (2 devices, with names), down: the transcript consumed to its last record
#   btfx1  NEG: bootloader image (0x01): up fails "No such device", HCI_Reset never sent (stats: 1 command)
#   btfx2  NEG: inquiry Command Status 0x0c: inquiry fails with EIO
#   btfx3  NEG: no Remote Name Complete for the first device: btconfig's request times out (10 s)
set -u
BC=$1; FX=$2; NB=$3; SB=$4; PT=$5
fails=0; did_nb=0; did_sb=0; did_so=0
ok() { echo "PASS: $*"; }
no() { echo "FAIL: $*"; fails=$((fails + 1)); }
mid() { modinfo | awk -v n="$1" '$6 == n {print $1}'; }
run() {	# run <cmd...>: rc into $rc, stdout+stderr into $o
	"$@" > "$o" 2>&1; rc=$?
}
# Console checks read only what was logged since the last mark, so an earlier run's lines can't pass them.
mark() { m0=$(wc -l < /var/adm/messages); }
since() { sleep 1; tail -n +$((m0 + 1)) /var/adm/messages; }
o=$(mktemp "${TMPDIR:-/tmp}/btfx.XXXXXX")
trap 'rm -f "$o"' EXIT

# 0. Setup, and a NEG first: with no btfx loaded, btconfig lists no unit and exits 0.
[ -n "$(mid netbt)" ] || { modload "$NB" && did_nb=1; }
[ -n "$(mid sockbt)" ] || { modload "$SB" && did_sb=1; }
soconfig -l 2>/dev/null | awk '$1 == 33 && $4 ~ /sockbt/' | grep -q . || { soconfig 33 4 1 sockbt && did_so=1; }
run su nobody -c "$BC"
[ "$rc" -eq 0 ] && [ ! -s "$o" ] && ok "btconfig with no unit: no output, rc 0" || no "btconfig with no unit: rc $rc: $(head -2 "$o")"
run su nobody -c "$BC -l"
[ "$rc" -eq 0 ] && [ ! -s "$o" ] && ok "btconfig -l with no unit: no output, rc 0" || no "btconfig -l with no unit: rc $rc"
run su nobody -c "$BC btfx0"
[ "$rc" -ne 0 ] && grep -q 'btfx0: No such device or address' "$o" && ok "btconfig btfx0 before btfx: ENXIO" \
	|| no "btconfig btfx0 before btfx: rc $rc: $(head -1 "$o")"
modload "$FX" || { no "modload btfx"; exit 1; }

# 1. The unit list, as an unprivileged user.
run su nobody -c "$BC -l"
[ "$rc" -eq 0 ] && [ "$(tr -s ' \n' '  ' < "$o" | sed 's/ $//')" = "btfx0 btfx1 btfx2 btfx3" ] \
	&& ok "btconfig -l: btfx0 btfx1 btfx2 btfx3" || no "btconfig -l: rc $rc: $(cat "$o")"
run su nobody -c "$BC btfx0"
[ "$rc" -eq 0 ] && grep -q '^btfx0: bdaddr 00:00:00:00:00:00 flags 0$' "$o" \
	&& ok "btconfig btfx0 (down): bdaddr 0, no flags" || no "btconfig btfx0 (down): rc $rc: $(head -1 "$o")"

# 2. POS: btfx0 up, details, inquiry, down.
run su nobody -c "$BC btfx0 up"
[ "$rc" -ne 0 ] && grep -q 'SIOCSBTFLAGS: Not owner' "$o" && ok "unprivileged up: EPERM" \
	|| no "unprivileged up: rc $rc: $(head -1 "$o")"
# 1b. The receive path wakes poll(2) (the sd_poll regression; polltest.c says how).
run "$PT" btfx0
[ "$rc" -eq 0 ] && ok "polltest btfx0: poll(POLLIN) wakes on queued events, empty socket not readable" \
	|| no "polltest btfx0: rc $rc: $(grep -E '^(FAIL|empty|after)' "$o" | tr '\n' '|')"

mark
# With parameters btconfig prints nothing (btconfig.c: verbose += 2 only for a bare unit), so look after.
run "$BC" btfx0 up
[ "$rc" -eq 0 ] && [ ! -s "$o" ] && ok "btconfig btfx0 up: rc 0" || no "btconfig btfx0 up: rc $rc: $(head -3 "$o")"
run su nobody -c "$BC btfx0"
grep -q '^btfx0: bdaddr 00:00:5e:00:53:39 flags 0x3<UP,RUNNING>' "$o" \
	&& ok "btfx0 after up: bdaddr 00:00:5e:00:53:39 UP,RUNNING" || no "btfx0 after up: $(head -1 "$o")"
grep -q 'acl_mtu = 1021' "$o" && grep -q 'num_acl = 8 (max 8)' "$o" \
	&& ok "up: buffer sizes from Read_Buffer_Size" || no "up: buffer sizes: $(grep acl "$o")"
run su nobody -c "$BC -v btfx0"
[ "$rc" -eq 0 ] && grep -q 'HCI version: \[12\] rev 0x375b' "$o" && grep -q 'name: "solnix"' "$o" \
	&& grep -q 'inquiry mode: std' "$o" && ok "btconfig -v btfx0 (unprivileged): version, name, inquiry mode" \
	|| no "btconfig -v btfx0: rc $rc: $(head -6 "$o" | tr '\n' '|')"
run su nobody -c "$BC btfx0 inquiry"
[ "$rc" -eq 0 ] && grep -q 'Device Discovery from device: btfx0 ... 2 responses' "$o" \
	&& grep -q '1: bdaddr 00:00:5e:00:53:01' "$o" && grep -q 'name "Phone A"' "$o" \
	&& grep -q '2: bdaddr 00:00:5e:00:53:02' "$o" && grep -q 'name "Headset B"' "$o" \
	&& ok "btconfig btfx0 inquiry (unprivileged): 2 responses with names" \
	|| no "btconfig btfx0 inquiry: rc $rc: $(tr '\n' '|' < "$o" | cut -c1-300)"
grep -q 'clock offset 13330' "$o" && grep -q 'page scan rep mode 0x01' "$o" \
	&& ok "inquiry: the result fields decoded" || no "inquiry fields: $(grep -E 'offset|rep mode' "$o" | head -2)"
run "$BC" btfx0 down
r0=$rc
run su nobody -c "$BC btfx0"
[ "$r0" -eq 0 ] && grep -q '^btfx0: bdaddr 00:00:5e:00:53:39 flags 0$' "$o" \
	&& ok "btconfig btfx0 down: flags 0" || no "btconfig btfx0 down: rc $r0: $(head -1 "$o")"
since | grep -q 'btfx0: replay of btfx0.hcx: all 49 records consumed' \
	&& ok "btfx0: every record of the transcript consumed (exact command sequence)" \
	|| no "btfx0 replay: $(since | grep 'btfx0: replay' | tail -1)"

# 3. NEG: bootloader. up fails ENODEV; the unit sent nothing (the gate is in enable, before HCI_Reset).
mark
run "$BC" btfx1 up
[ "$rc" -ne 0 ] && grep -q 'SIOCSBTFLAGS: No such device' "$o" && ok "NEG btfx1 up (bootloader): ENODEV" \
	|| no "NEG btfx1 up: rc $rc: $(head -1 "$o")"
since | grep -q 'btfx1: controller not operational (image type 0x01)' \
	&& ok "NEG btfx1: console says image type 0x01" || no "NEG btfx1: no console line"
run "$BC" -s btfx1
grep -q 'Commands sent 0,' "$o" && ok "NEG btfx1: 0 commands sent (no HCI_Reset)" || no "NEG btfx1: $(grep Commands "$o")"

# 4. NEG: inquiry refused by the controller.
run "$BC" btfx2 up
[ "$rc" -eq 0 ] && ok "btfx2 up" || no "btfx2 up: rc $rc"
run "$BC" btfx2 inquiry
[ "$rc" -ne 0 ] && grep -q 'failed' "$o" && grep -q 'btfx2: I/O error' "$o" \
	&& ok "NEG btfx2 inquiry (Command Status 0x0c): EIO" || no "NEG btfx2 inquiry: rc $rc: $(tr '\n' '|' < "$o")"
"$BC" btfx2 down > /dev/null 2>&1

# 5. NEG: the first name never comes: bt_devreq times out after btconfig's 10 s.
run "$BC" btfx3 up
run "$BC" btfx3 inquiry
[ "$rc" -ne 0 ] && grep -q '2 responses' "$o" && grep -q 'cmd (01|019): Connection timed out' "$o" \
	&& ok "NEG btfx3 (no Remote Name Complete): ETIMEDOUT" || no "NEG btfx3: rc $rc: $(tr '\n' '|' < "$o")"
"$BC" btfx3 down > /dev/null 2>&1

# 6. Unload: btfx refuses while a unit is up, then everything this script loaded goes.
"$BC" btfx0 up > /dev/null 2>&1
modunload -i "$(mid btfx)" 2> /dev/null && no "modunload btfx with btfx0 up succeeded" \
	|| ok "modunload btfx refused while btfx0 is up"
"$BC" btfx0 down > /dev/null 2>&1
modunload -i "$(mid btfx)" && ok "modunload btfx" || no "modunload btfx"
[ $did_so -eq 0 ] || soconfig 33 4 1
[ $did_sb -eq 0 ] || modunload -i "$(mid sockbt)"
[ $did_nb -eq 0 ] || modunload -i "$(mid netbt)"
[ "$(modinfo | grep -cw btfx)" -eq 0 ] && ok "btfx gone" || no "btfx still loaded"
echo "fixture-test: $([ $fails -eq 0 ] && echo PASS || echo FAIL) ($fails failures)"
[ $fails -eq 0 ]
