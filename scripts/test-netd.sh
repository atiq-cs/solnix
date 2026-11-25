#!/bin/sh
# test-netd.sh -- solnix-netd (modules/config/solnix-netd.{sh,nix}) against fake ipadm/netstat/ksh93/sleep on PATH:
#  (a) leased(): "dhcp:ok:?" (the addrobj before dhcpagent binds; ipadm prints "?" for 0.0.0.0) is no lease,
#      "dhcp:ok:<address>" is one, "disabled" and static are not. NEG: OLD_REV's leased() (type,state = dhcp:ok) takes
#      ok/? for a lease (lixi: "route add default ... Network is unreachable" 15-37 times a boot, to 2026-11-11);
#  (b) online(): NETD_ONLINE appears once there is a default route and an IPv4 address off lo0, not before, logged once;
#  (c) the start method returns when NETD_ONLINE appears (so svc:/site/solnix-netd goes online with the network, which
#      smf.networkOnline waits for), when the daemon dies, or after 60 s, and drops a marker left from before.
#      NEG: OLD_REV's method returns at once. The SMF side (svccfg services on dixi, 2026-11-12): net2 in
#      floki /scratch/solnix/net2/dixi-svc-test.log.
#  (d) apply() plumbs every managed wired link, up or not: usbecm reports carrier only once IP opens the link
#      (usbecm_m_start), so a dongle nobody plumbed stayed "down" with its cable in and never got DHCP (2026-11-14, 31 min).
#      With a fake usbecm (create-if brings its link up), two applies plumb usbecm0, then DHCP it; skipped, wifi,
#      unmanaged and already-plumbed links are left alone; a disabled persistent config is enabled. NEG: OLD_REV's apply()
#      (DHCP only on a link already up, the same loop to 72d2cda7) never plumbs it. Needs ksh93 (NETD_KSH, else on PATH).
#  (e) a wired link solnix-nm holds (Settings > Wired > Disconnect: <hold dir>/<link>.down, its addresses disabled) gets no
#      DHCP and loses its default route, while it stays plumbed; without the hold it is DHCPed. NEG: OLD_REV's apply()
#      runs DHCP on the held link again (the disconnect undone within a tick).
#  (f) a wired link with no lease file of its own (dhcpagent keys /etc/dhcp/<link>.dhc by name) starts DHCP from the
#      newest lease of another link with the same MAC (INIT-REBOOT, not a cold DISCOVER: BE 55, 2 min 9 s); another MAC's
#      lease is not used and its own is kept. NEG: OLD_REV's ensure_dhcp() seeds nothing.
#  (g) a wired link up with a cached lease that carries nothing (gateway silent, no packet in) loses its default to
#      wifi within NETD_MISS probes; a gateway that ignores ICMP on a link that takes in packets keeps it. NEG: OLD_REV's
#      probe never arms (BE 53, 2026-11-16: 6.5 h on a dead usbecm1).
#  (h) a USB NIC whose hub port reports no device (cfgadm "empty") is unplumbed, so its link can go and its address is
#      free for the replugged dongle's new link; plugged USB and PCI links are untouched. NEG: OLD_REV keeps it.
#  (i) a link that is up with no lease while dhcpagent has had no answer (INIT_REBOOT, received 0) gets its DHCP
#      restarted: NETD_DHCP_STUCK s after netd first sees it, then with backoff, and at once when the link comes up
#      without having had a lease (one that had a lease is dhcpagent's to re-verify: NETD_DHCP_STUCK s later); a
#      persistent addrobj by disable/enable-addr -t (ipadm.conf kept), netd's own by delete/create-addr; a lease, an
#      answer, or a held link is left alone. NEG: OLD_REV never restarts it (the X1 Extreme Gen 5, 2026-11-25: iwx0
#      "cannot send REQUEST packet" 843 times, through a wifi off/on and the dongle's unplug, so wifi had no route).
#
#   sh scripts/test-netd.sh [repo]   # floki: functions from the tree and OLD_REV (git), the start methods by nix eval
#   NETD_FILES=dir sh scripts/test-netd.sh   # dir holds new.sh old.sh new.m old.m (an illumos host: NETD_SH=/sbin/sh)
#   NETD_SAVE=dir sh scripts/test-netd.sh    # also copies those four files to dir
# Exits 0 on pass, 1 on any FAIL.
set -u
F=${1:-$(cd "$(dirname "$0")/.." && pwd)}
OLD_REV=${NETD_OLD_REV:-2a4a0cbf9998d7fabe4f20705276fe49a4d25ea6}	# main before the lease-address fix and the online point
SH=${NETD_SH:-sh}
T=$(mktemp -d); trap 'find "$T" -depth \( -type f -o -type l \) -exec rm -f {} + ; find "$T" -depth -type d -exec rmdir {} +' EXIT
bad=0
ok() { echo "ok: $1"; }
no() { echo "FAIL: $1"; [ -s "$T/log" ] && sed 's/^/    | /' "$T/log"; bad=1; }

if [ -n "${NETD_FILES:-}" ]; then for f in new.sh old.sh new.m old.m; do cp "$NETD_FILES/$f" "$T/$f" || exit 1; done
else
  cp "$F/modules/config/solnix-netd.sh" "$T/new.sh" && git -C "$F" show "$OLD_REV:modules/config/solnix-netd.sh" > "$T/old.sh" || exit 1
  m() { # m <flake ref> <out>: the start method's exec text, configurations/base.nix with solnix-netd on
    nix eval --raw --impure --expr "let f = builtins.getFlake \"$1\"; in (f.lib.solnixSystem { system = \"x86_64-solaris\";
      pkgs = f.lib.mkPkgs { }; modules = [ \"\${f}/configurations/base.nix\" { networking.solnix-netd.enable = true; } ];
      }).config.smf.services.solnix-netd.start.exec" > "$2" 2>"$T/eval.err" || { echo "FAIL: eval $1: $(tail -2 "$T/eval.err")"; exit 1; }
  }
  m "git+file://$F" "$T/new.m"; m "git+file://$F?rev=$OLD_REV" "$T/old.m"
fi
[ -n "${NETD_SAVE:-}" ] && cp "$T/new.sh" "$T/old.sh" "$T/new.m" "$T/old.m" "$NETD_SAVE/"

# fakes. $NB/addrs: "addrobj:type:state:addr" lines; $NB/routes: netstat -rn lines; $NB/clock counts sleeps.
mkdir -p "$T/bin"
cat > "$T/bin/ipadm" <<'E'
#!/bin/sh
case "$*" in
"show-addr -p -o type,state,addr "*/) grep "^${5%/}/" "$NB/addrs" | cut -d: -f2- ;;
"show-addr -p -o type,state "*/) grep "^${5%/}/" "$NB/addrs" | cut -d: -f2,3 ;;	# OLD_REV's leased()
"show-addr -p -o addrobj,state,addr") cut -d: -f1,3- "$NB/addrs" ;;
*) echo "fake ipadm: $*" >&2; exit 1 ;;
esac
E
printf '#!/bin/sh\ncat "$NB/routes"\n' > "$T/bin/netstat"
cat > "$T/bin/sleep" <<'E'
#!/bin/sh
c=$(($(cat "$NB/clock") + 1)); echo $c > "$NB/clock"
[ $c -ge "$ONLINE_AT" ] && : > "$NETD_ONLINE"	# the daemon got the network
exit 0
E
cat > "$T/bin/ksh93" <<'E'
#!/bin/sh
echo $$ > "$NB/dpid"; [ "$DIES" = 1 ] && exit 3
PATH=$RPATH exec sleep 120	# the daemon, alive until the test kills it
E
chmod +x "$T/bin"/*
st() { NB=$T/st$1; mkdir -p "$NB"; echo 0 > "$NB/clock"; : > "$NB/addrs"; : > "$NB/routes"; : > "$NB/log"; }

# (a) leased(), (b) online(): the functions as they are in the daemon, a plain log()
for v in new old; do
  { echo 'log() { echo "$*" >> "$NB/log"; }'; sed -n '/^leased() /p; /^online() {/,/^}/p' "$T/$v.sh"; } > "$T/$v.fn"
  [ "$(grep -c '^leased() ' "$T/$v.fn")" = 1 ] || { echo "FAIL: no one leased() in $v"; exit 1; }
done
lease() { # lease <new|old> <iwx0's addrobj line>
  st a; echo "$2" > "$NB/addrs"; NB=$NB PATH="$T/bin:$PATH" $SH -c ". '$T/$1.fn'; leased iwx0" ; }
lease new 'iwx0/dhcp:dhcp:ok:?' && no "(a) ok/? is a lease" || ok "(a) dhcp ok with ADDR ? is not a lease"
lease new 'iwx0/dhcp:dhcp:ok:192.0.2.10/24' && ok "(a) dhcp ok with an address is a lease" || no "(a) a bound lease is not one"
lease new 'iwx0/dhcp:dhcp:disabled:?' && no "(a) disabled is a lease" || ok "(a) dhcp disabled is not a lease"
lease new 'iwx0/v4:static:ok:10.0.0.5/24' && no "(a) static is a lease" || ok "(a) a static address is not a lease"
lease old 'iwx0/dhcp:dhcp:ok:?' && ok "(a) NEG $OLD_REV's leased() takes ok/? for a lease" || no "(a) NEG the old leased() should take ok/?"
lease old 'iwx0/dhcp:dhcp:ok:192.0.2.10/24' && ok "(a) $OLD_REV's leased() takes a bound lease (sanity)" || no "(a) old leased() on a bound lease"

st b; : > "$T/log"
cat > "$T/b.sh" <<E
. '$T/new.fn'
echo 'lo0/v4:static:ok:127.0.0.1/8' > "\$NB/addrs"; echo 'iwx0/dhcp:dhcp:ok:?' >> "\$NB/addrs"
online; [ -e "\$NETD_ONLINE" ] && echo "1: online with no route, no address"
echo 'default 192.0.2.1 UG 1 0 iwx0' > "\$NB/routes"
online; [ -e "\$NETD_ONLINE" ] && echo "2: online with a route and no address (ok/?)"
echo 'lo0/v4:static:ok:127.0.0.1/8' > "\$NB/addrs"; echo 'iwx0/dhcp:dhcp:ok:192.0.2.10/24' >> "\$NB/addrs"
: > "\$NB/routes"; online; [ -e "\$NETD_ONLINE" ] && echo "3: online with an address and no route"
echo 'default 192.0.2.1 UG 1 0 iwx0' > "\$NB/routes"
online; [ -e "\$NETD_ONLINE" ] || echo "4: not online with a route and an address"
online; online
E
NB=$NB NETD_ONLINE=$NB/online PATH="$T/bin:$PATH" $SH "$T/b.sh" > "$T/log" 2>&1
if ! [ -s "$T/log" ] && [ "$(grep -c '^online: ' "$NB/log")" = 1 ] &&
  grep -qx 'online: default via 192.0.2.1, iwx0/dhcp:ok:192.0.2.10/24' "$NB/log"
then ok "(b) online(): marker only with a default route and an address (not ok/?), logged once"
else cat "$NB/log" >> "$T/log"; no "(b) online()"; fi

# (c) the start method, its daemon a fake that stays (or dies), the marker written at sleep ONLINE_AT
for v in new old; do
  { echo "sleep() { $T/bin/sleep \"\$@\"; }"	# ksh93 (illumos /sbin/sh) has sleep built in, ahead of PATH
    sed "s|/usr/bin/ksh93|$T/bin/ksh93|g" "$T/$v.m"; } > "$T/$v.ms"
  grep -q "^$T/bin/ksh93 /nix/store/[a-z0-9]*-solnix-netd.sh &" "$T/$v.ms" || { echo "FAIL: $v method does not start the daemon"; exit 1; }
  if sed 1d "$T/$v.ms" | grep -v '^[ 	]*#' | sed 's|/dev/null||g; s|/nix/store/[^ ]*||g' | grep -vF "$T/bin/" | grep -nE '(^|[^A-Za-z0-9_.@])/(usr|sbin|bin|etc|lib|var|dev)/'
  then echo "FAIL: $v method has a host path the fakes do not cover (above)"; exit 1; fi
done
meth() { # meth <new|old> <ONLINE_AT> <DIES> [stale]: the method's output in $T/log, sleeps in $n, daemon alive in $alive
  st "c-$1-$2-$3"; [ -n "${4:-}" ] && : > "$NB/online"
  NB=$NB ONLINE_AT=$2 DIES=$3 RPATH=$PATH NETD_ONLINE=$NB/online PATH="$T/bin:$PATH" $SH "$T/$1.ms" > "$T/log" 2>&1
  n=$(cat "$NB/clock"); i=0
  while ! [ -s "$NB/dpid" ] && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done	# the old method returns before its & child ran
  p=$(cat "$NB/dpid" 2>/dev/null); alive=no
  [ -n "$p" ] && kill -0 "$p" 2>/dev/null && { alive=yes; kill "$p"; }
}
meth new 5 0
[ "$n" = 5 ] && [ $alive = yes ] && ! [ -s "$T/log" ] && ok "(c) returns when the daemon is online (5 s), the daemon running" || no "(c) online at 5 s (sleeps $n, daemon $alive)"
meth new 3 0 stale
[ "$n" = 3 ] && ok "(c) a marker left from before does not count (3 s)" || no "(c) stale marker (sleeps $n)"
meth new 999 0
[ "$n" = 60 ] && [ $alive = yes ] && grep -qx 'solnix-netd: not online after 60 s; the service goes online without it' "$T/log" &&
  ok "(c) never online: returns after 60 s, says so, the daemon running" || no "(c) never online (sleeps $n, daemon $alive)"
meth new 999 1
[ "$n" -lt 60 ] && grep -q 'solnix-netd: not online after' "$T/log" && ok "(c) the daemon dies: returns at once ($n s)" || no "(c) daemon died (sleeps $n)"
meth old 5 0
[ "$n" = 0 ] && [ $alive = yes ] && ok "(c) NEG $OLD_REV's method returns at once (online before the network)" || no "(c) NEG old method (sleeps $n, daemon $alive)"

# (d) apply() against a fake dladm/ipadm. $NB/phys: "link:media:state"; $NB/ifs: "ifname:state"; $NB/carrier/<link>: the
# cable is in, so create-if (the driver's m_start) brings the link up; $NB/calls: every ipadm action.
KSH=${NETD_KSH:-$(command -v ksh93 || command -v ksh)}
if [ -z "$KSH" ]; then no "(d) needs ksh93: set NETD_KSH"; else
mkdir -p "$T/dbin"
cat > "$T/dbin/dladm" <<'E'
#!/bin/sh
case "$*" in
"show-phys -p -o link,media,state") cat "$NB/phys" ;;
"show-wifi -p -o status "*) echo connected ;;
*) exit 1 ;;
esac
E
cat > "$T/dbin/ipadm" <<'E'
#!/bin/sh
set_if() { grep -v "^$1:" "$NB/ifs" > "$NB/ifs.n"; echo "$1:$2" >> "$NB/ifs.n"; mv "$NB/ifs.n" "$NB/ifs"; }
case "$*" in
"show-if -p -o ifname,state") cat "$NB/ifs" ;;
"show-addr -p -o "*) grep "^${5%/}/" "$NB/addrs" ;;	# "<addrobj>:<state>": hasaddr's shape
"create-if -t "*) echo "$*" >> "$NB/calls"; grep -q "^$3:" "$NB/ifs" && exit 1; set_if "$3" ok
  [ -e "$NB/carrier/$3" ] && sed "s/^$3:\([^:]*\):down\$/$3:\1:up/" "$NB/phys" > "$NB/phys.n" && mv "$NB/phys.n" "$NB/phys" ;;
"enable-if -t "*) echo "$*" >> "$NB/calls"; grep -q "^$3:disabled\$" "$NB/ifs" || exit 1; set_if "$3" ok ;;
"create-addr "*) echo "$*" >> "$NB/calls" ;;
*) echo "fake ipadm: $*" >&2; exit 1 ;;
esac
E
for c in netstat route dhcpinfo ping; do printf '#!/bin/sh\nexit 0\n' > "$T/dbin/$c"; done
chmod +x "$T/dbin"/*
for v in new old; do sed '/^trap /,$d; /^PATH=/d' "$T/$v.sh" > "$T/$v.d"; done
plumbrun() { # plumbrun <new|old> <name> <DHCP_ALL> <SKIP>; $NB/phys, ifs, carrier set by the caller; two applies
  ( cd "$NB" && NB=$NB NETD_WIFI=iwx0=/bin/true NETD_DHCP_ALL=$3 NETD_SKIP_LINKS=$4 NETD_DHCP_LINKS= PATH="$T/dbin:$PATH" \
    "$KSH" -c ". '$T/$1.d'; PATH=$T/dbin:\$PATH; apply; wait; apply; wait" > "$NB/log" 2>&1 ) ; }
dset() { st "d-$1"; mkdir -p "$NB/carrier"; : > "$NB/calls"
  printf '%s\n' iwx0:WiFi:up usbecm0:Ethernet:down e1000g0:Ethernet:down igb0:Ethernet:down usbecm1:Ethernet:down > "$NB/phys"
  printf '%s\n' lo0:ok igb0:ok usbecm1:disabled > "$NB/ifs"	# iwx0 unplumbed: plumbing wifi is its join script's job
  : > "$NB/carrier/usbecm0"
  echo 'iwx0/dhcp:ok' > "$NB/addrs"; }
has() { grep -qx "$1" "$NB/calls"; }
dset new; plumbrun new new 1 e1000g0; cp "$NB/log" "$T/log"; cat "$NB/calls" >> "$T/log"
has 'create-if -t usbecm0' && grep -q 'usbecm0: plumbed, so its driver reports carrier' "$NB/log" &&
  grep -qx 'usbecm0:Ethernet:up' "$NB/phys" && ok "(d) a down, unplumbed managed link is plumbed, and its carrier comes up" ||
  no "(d) usbecm0 not plumbed"
has 'create-addr -t -T dhcp -w 30 usbecm0/dhcp' && grep -q 'usbecm0: up with no address: DHCP' "$NB/log" &&
  ok "(d) the next apply runs DHCP on it" || no "(d) no DHCP on usbecm0 after plumbing"
has 'enable-if -t usbecm1' && grep -q 'usbecm1: enabled its persistent ipadm config (plumbed)' "$NB/log" &&
  ok "(d) a disabled persistent config is enabled" || no "(d) usbecm1's disabled config"
grep -E -q '(create|enable)-if -t (e1000g0|iwx0|igb0)$' "$NB/calls" && no "(d) plumbed a skipped, wifi or already-plumbed link" ||
  ok "(d) skipped, wifi and already-plumbed links are left alone"
dset un; plumbrun new un 0 ""; [ -s "$NB/calls" ] && { cat "$NB/calls" > "$T/log"; no "(d) plumbed with useDHCP off"; } ||
  ok "(d) unmanaged links (no useDHCP, not named) are left alone"
dset old; plumbrun old old 1 e1000g0; cat "$NB/calls" > "$T/log"
! has 'create-if -t usbecm0' && grep -qx 'usbecm0:Ethernet:down' "$NB/phys" && ! grep -q create-addr "$NB/calls" &&
  ok "(d) NEG $OLD_REV's apply() leaves usbecm0 unplumbed, down, with no DHCP" || no "(d) NEG the old apply() plumbed usbecm0"

# (e) held wired link. $NB/routes: netstat -rn lines (a default via usbecm0); NETD_DRY=1 logs route changes
mkdir -p "$T/ebin"; printf '#!/bin/sh\ncat "$NB/routes"\n' > "$T/ebin/netstat"; chmod +x "$T/ebin/netstat"
erun() { # erun <new|old> <name> <held 0|1>
  st "e-$2"; mkdir -p "$NB/hold"; : > "$NB/calls"; [ "$3" = 1 ] && : > "$NB/hold/usbecm0.down"
  printf '%s\n' iwx0:WiFi:up usbecm0:Ethernet:up > "$NB/phys"; printf '%s\n' lo0:ok usbecm0:ok > "$NB/ifs"
  echo 'usbecm0/dhcp:disabled' > "$NB/addrs"; echo 'default 192.0.2.1 UG 1 0 usbecm0' > "$NB/routes"
  ( cd "$NB" && NB=$NB NETD_WIFI=iwx0=/bin/true NETD_DHCP_ALL=1 NETD_SKIP_LINKS= NETD_DHCP_LINKS= NETD_DRY=1 NETD_HOLD_DIR=$NB/hold \
    "$KSH" -c ". '$T/$1.d'; PATH=$T/ebin:$T/dbin:\$PATH; apply; wait" > "$NB/log" 2>&1 ) ; }
erun new held 1; cat "$NB/log" "$NB/calls" > "$T/log"
! grep -q 'create-addr.* usbecm0/' "$NB/calls" && grep -q 'dry: route delete default 192.0.2.1 -ifp usbecm0' "$NB/log" &&
  ok "(e) a held wired link gets no DHCP and loses its default route" || no "(e) held usbecm0 was DHCPed or kept its default"
erun new free 0; cat "$NB/calls" > "$T/log"
has 'create-addr -t -T dhcp -w 30 usbecm0/dhcp' && ! grep -q 'route delete' "$NB/log" &&
  ok "(e) the same link without a hold is DHCPed and keeps its default" || no "(e) unheld usbecm0 not DHCPed"
erun old held 1; cat "$NB/calls" > "$T/log"
has 'create-addr -t -T dhcp -w 30 usbecm0/dhcp' && ok "(e) NEG $OLD_REV's apply() DHCPs the held link" || no "(e) NEG old apply() left it"

# (f) seed_lease(): a wired link with no lease file of its own starts DHCP from another link's lease for the same MAC.
# dhcpagent keys /etc/dhcp/<link>.dhc by link name, so the same dongle as usbecm0 had none while usbecm1.dhc held its
# lease: a cold DISCOVER and RFC 2131's backoff, 2 min 9 s to a lease on BE 55. The fixture is a lease file as a 64-bit
# dhcpagent writes it (magic, 8-byte time_t, 4-byte length, the BOOTP packet: chaddr at packet byte 28, the magic cookie
# at 236). NEG: OLD_REV's ensure_dhcp() never copies one.
mkdir -p "$T/fbin" "$T/fdhc"
cat > "$T/fbin/dladm" <<'E'
#!/bin/sh
case "$*" in	# dladm -p: colons escaped, no leading zeros
"show-phys -m -p -o link,address usbecm0") echo 'usbecm0:2\:0\:5e\:0\:53\:a1' ;;
"show-phys -m -p -o link,address usbecm3") echo 'usbecm3:2\:0\:5e\:0\:53\:ff' ;;
*) exit 1 ;;
esac
E
chmod +x "$T/fbin/dladm"
mklease() { # mklease <file> <6 MAC bytes as octal escapes>: a minimal 64-bit dhcpagent ACK file
  { printf '\001CHD'; printf '\0\0\0\0\0\0\0\0'; printf '\0\0\001\030'; printf '\002\001\006\0'
    i=0; while [ $i -lt 24 ]; do printf '\0'; i=$((i + 1)); done; printf "$2"
    i=0; while [ $i -lt 202 ]; do printf '\0'; i=$((i + 1)); done; printf '\143\202\123\143\065\001\005\377'; } > "$1"; }
fset() { st "f-$1"; find "$T/fdhc" -type f -exec rm -f {} +
  mklease "$T/fdhc/usbecm1.dhc" '\002\000\136\000\123\241'; printf 'x' > "$T/fdhc/iwx0.dhc"; }
frun() { # frun <new|old> <link>: ensure_dhcp on a link with no address, as apply() calls it
  ( cd "$NB" && NB=$NB NETD_DHCP_DIR=$T/fdhc PATH="$T/fbin:$T/dbin:$PATH" \
    "$KSH" -c ". '$T/$1.d'; PATH=$T/fbin:$T/dbin:\$PATH; ensure_dhcp $2; wait" > "$NB/log" 2>&1 ) ; }
fset new; frun new usbecm0; cp "$NB/log" "$T/log"
cmp -s "$T/fdhc/usbecm1.dhc" "$T/fdhc/usbecm0.dhc" && grep -q 'usbecm0: no lease file; seeded from usbecm1.dhc' "$NB/log" &&
  ok "(f) a link with no lease file starts from the lease of the same MAC (usbecm1.dhc -> usbecm0.dhc)" || no "(f) usbecm0 not seeded"
fset other; frun new usbecm3; [ -e "$T/fdhc/usbecm3.dhc" ] && no "(f) seeded from another MAC's lease" ||
  ok "(f) a link whose MAC no lease has gets none"
fset own; printf 'own' > "$T/fdhc/usbecm0.dhc"; frun new usbecm0
[ "$(cat "$T/fdhc/usbecm0.dhc")" = own ] && ok "(f) a link's own lease file is kept" || no "(f) its own lease was overwritten"
fset old; frun old usbecm0; [ -e "$T/fdhc/usbecm0.dhc" ] && no "(f) NEG the old ensure_dhcp() seeded a lease" ||
  ok "(f) NEG $OLD_REV's ensure_dhcp() leaves usbecm0 without a lease file (a cold DISCOVER)"
# (g) a wired link that is up with a cached lease but carries nothing (BE 53, 2026-11-16: usbecm1 on a USB 2 port, its
# gateway never answered, dhcpagent could not send its REQUEST; the default stayed on usbecm1 for 6.5 h with wifi
# associated). Fakes: the gateway never answers ping, usbecm1's ipackets counter does not move, iwx0 is leased. Fixed:
# the wired default is demoted within NETD_MISS probes and iwx0 gets the default. A gateway that ignores ICMP on a link
# that does take in packets keeps the default. NEG: OLD_REV's probe never arms (it waits for one answer).
mkdir -p "$T/gbin"
cat > "$T/gbin/dladm" <<'E'
#!/bin/sh
case "$*" in
"show-phys -p -o link,media,state") printf '%s\n' iwx0:WiFi:up usbecm1:Ethernet:up ;;
"show-wifi -p -o status "*) echo connected ;;
"show-link -s -p -o ipackets usbecm1") n=$(cat "$NB/rx"); [ -e "$NB/rx-moves" ] && echo $((n + 7)) > "$NB/rx"; cat "$NB/rx" ;;
*) exit 1 ;;
esac
E
cat > "$T/gbin/ipadm" <<'E'
#!/bin/sh
case "$*" in
"show-if -p -o ifname,state") printf '%s\n' lo0:ok iwx0:ok usbecm1:ok ;;
"show-addr -p -o type,state,addr usbecm1/") echo 'dhcp:ok:192.0.2.11/24' ;;
"show-addr -p -o type,state,addr iwx0/") echo 'dhcp:ok:192.0.2.12/24' ;;
"show-addr -p -o addrobj,state usbecm1/") echo 'usbecm1/dhcp:ok' ;;
"show-addr -p -o addrobj,state iwx0/") echo 'iwx0/dhcp:ok' ;;
*) exit 0 ;;
esac
E
printf '#!/bin/sh\necho "default 192.0.2.1 UG 1 0 usbecm1"\n' > "$T/gbin/netstat"
printf '#!/bin/sh\nexit 1\n' > "$T/gbin/ping"	# the gateway never answers
printf '#!/bin/sh\n[ "$2" = iwx0 ] && [ "$3" = Router ] && echo 192.0.2.1\nexit 0\n' > "$T/gbin/dhcpinfo"	# usbecm1 unbound
chmod +x "$T/gbin"/*
grun() { # grun <new|old> <name> <rx moves 0|1>: five applies, one probe each
  st "g-$2"; echo 100 > "$NB/rx"; [ "$3" = 1 ] && : > "$NB/rx-moves"
  ( cd "$NB" && NB=$NB NETD_WIFI=iwx0=/bin/true NETD_DHCP_ALL=1 NETD_SKIP_LINKS= NETD_DHCP_LINKS= NETD_DRY=1 NETD_TICK=0 NETD_MISS=3 \
    "$KSH" -c ". '$T/$1.d'; PATH=$T/gbin:\$PATH; apply; apply; apply; apply; apply; wait" > "$NB/log" 2>&1 ) ; }
grun new dead 0; cp "$NB/log" "$T/log"
grep -q 'usbecm1: gateway 192.0.2.1 silent and no packet in since the last probe' "$NB/log" &&
  grep -q 'usbecm1: gateway 192.0.2.1 silent for 3 probes: default route demoted' "$NB/log" &&
  grep -q 'dry: route add default 192.0.2.1 -ifp iwx0' "$NB/log" &&
  ok "(g) a wired link that takes in nothing loses the default within NETD_MISS probes, and wifi gets it" ||
  no "(g) the dead wired link kept the default"
grun new icmp 1; cp "$NB/log" "$T/log"
! grep -q 'demoted\|-ifp iwx0' "$NB/log" && ok "(g) a gateway that ignores ICMP on a link that takes in packets keeps the default" ||
  no "(g) demoted a working link whose gateway ignores ICMP"
grun old dead 0; cp "$NB/log" "$T/log"
! grep -q 'demoted\|-ifp iwx0' "$NB/log" && ok "(g) NEG $OLD_REV's probe never arms: the default stays on the dead link" ||
  no "(g) NEG the old probe demoted it"
# (h) an unplugged USB NIC: the dongle left xhci1 port 3 (lixi 2026-11-19: cfgadm usb2/3 "empty configured"), its
# usbecm0 stayed IP-plumbed with the lease's address, and the replug's usbecm1 (High-Speed, another controller) could
# not take that address. Fixed: apply() unplumbs usbecm0 (disable-if -t, temporary) and does not plumb it back; the
# plugged usbecm1 and a PCI link are left alone. NEG: OLD_REV's apply() keeps usbecm0 plumbed. The fixture is lixi's.
mkdir -p "$T/hbin" "$T/hdev"
X=/pci@0,0/pci8086,51b0@1d/pci8086,1136@0/pci8086,1136@2/pci8086,1138@0
ln -s "../devices$X/device@3:usbecm0" "$T/hdev/usbecm0"
ln -s ../devices/pci@0,0/pci17aa,22f8@14/device@1:usbecm1 "$T/hdev/usbecm1"
ln -s ../devices/pci@0,0/pci8086,15bb@1f,6:e1000g0 "$T/hdev/e1000g0"
cat > "$T/hbin/cfgadm" <<E
#!/bin/sh
[ "\$*" = "-l -s cols=ap_id:r_state:physid" ] || exit 1
echo 'Ap_Id                          Receptacle   Phys_Id'
echo 'usb1/1                         connected    /devices/pci@0,0/pci17aa,22f8@14:1'
echo 'usb2/3                         empty        /devices$X:3'
E
cat > "$T/hbin/ipadm" <<E
#!/bin/sh
case "\$1" in
disable-if) echo "\$*" >> "\$NB/calls"; grep -v "^\$3:" "\$NB/ifs" > "\$NB/ifs.n"; mv "\$NB/ifs.n" "\$NB/ifs" ;;
*) exec "$T/dbin/ipadm" "\$@" ;;
esac
E
chmod +x "$T/hbin"/*
hrun() { # hrun <new|old> <name>: two applies with the dongle gone from usb2/3 and back as usbecm1 on usb1/1
  st "h-$2"; : > "$NB/calls"
  printf '%s\n' iwx0:WiFi:up usbecm0:Ethernet:down usbecm1:Ethernet:up e1000g0:Ethernet:down > "$NB/phys"
  printf '%s\n' lo0:ok usbecm0:failed usbecm1:ok e1000g0:ok > "$NB/ifs"; echo 'usbecm1/dhcp:ok' > "$NB/addrs"
  ( cd "$NB" && NB=$NB NETD_DEV=$T/hdev NETD_WIFI=iwx0=/bin/true NETD_DHCP_ALL=1 NETD_SKIP_LINKS= NETD_DHCP_LINKS= NETD_DRY=1 \
    "$KSH" -c ". '$T/$1.d'; PATH=$T/hbin:$T/ebin:$T/dbin:\$PATH; apply; wait; apply; wait" > "$NB/log" 2>&1 ) ; }
hrun new new; cat "$NB/log" "$NB/calls" > "$T/log"
[ "$(grep -c 'disable-if -t usbecm0' "$NB/calls")" = 1 ] && ! grep -q 'create-if -t usbecm0' "$NB/calls" &&
  grep -q 'usbecm0: device unplugged: unplumbed' "$NB/log" &&
  ok "(h) an unplugged dongle's stale usbecm0 is unplumbed once and not plumbed back" || no "(h) usbecm0 not unplumbed"
grep -E -q '(disable|create|enable)-if -t (usbecm1|e1000g0)$' "$NB/calls" &&
  no "(h) touched the plugged usbecm1 or a PCI link" || ok "(h) the plugged usbecm1 and a PCI link are left alone"
hrun old old; cat "$NB/calls" > "$T/log"
! grep -q 'disable-if' "$NB/calls" && grep -qx 'usbecm0:failed' "$NB/ifs" &&
  ok "(h) NEG $OLD_REV's apply() keeps the unplugged usbecm0 plumbed" || no "(h) NEG the old apply() unplumbed it"
# (i) a stuck DHCP: iwx0 up, its addrobj ok with no address, dhcpagent in INIT_REBOOT with nothing received. $NB/st:
# the "dhcp status" line; $NB/pers: the addrobj's PERSISTENT field (U-- from ipadm.conf, --- netd's own); $NB/phys
# flips iwx0 down/up. SECONDS is moved by hand between applies (ksh93 lets a script set it).
mkdir -p "$T/ibin"
cat > "$T/ibin/dladm" <<'E'
#!/bin/sh
case "$*" in
"show-phys -p -o link,media,state") cat "$NB/phys" ;;
"show-wifi -p -o status "*) echo connected ;;
*) exit 1 ;;
esac
E
cat > "$T/ibin/ipadm" <<'E'
#!/bin/sh
a=$(cat "$NB/addr")	# iwx0/dhcp's state:addr
case "$*" in
"show-if -p -o ifname,state") printf '%s\n' lo0:ok iwx0:ok ;;
"show-addr -p -o addrobj,state iwx0/") echo "iwx0/dhcp:${a%%:*}" ;;
"show-addr -p -o type,state,addr iwx0/") echo "dhcp:$a" ;;
"show-addr -p -o type,state iwx0/") echo "dhcp:${a%%:*}" ;;	# OLD_REV's leased()
"show-addr -p -o addrobj,type,persistent iwx0/") echo "iwx0/dhcp:dhcp:$(cat "$NB/pers")" ;;
"show-addr -p -o addrobj,state,addr") echo "iwx0/dhcp:$a" ;;
delete-addr*|create-addr*|disable-addr*|enable-addr*) echo "$*" >> "$NB/calls" ;;
*) exit 0 ;;
esac
E
printf '#!/bin/sh\ncat "$NB/routes"\n' > "$T/ibin/netstat"
cat > "$T/ibin/ifconfig" <<'E'
#!/bin/sh
[ "$*" = "iwx0 dhcp status" ] || exit 1
echo 'Interface  State         Sent  Recv  Declined  Flags'; cat "$NB/st"
E
chmod +x "$T/ibin"/*
iset() { # iset <name> <persistent field> <dhcp status line> <state:addr>
  st "i-$1"; : > "$NB/calls"; echo "$2" > "$NB/pers"; echo "$3" > "$NB/st"; echo "$4" > "$NB/addr"
  echo iwx0:WiFi:up > "$NB/phys"; }
irun() { # irun <new|old> <ksh body>: the daemon's functions, then the body (applies and SECONDS jumps)
  ( cd "$NB" && NB=$NB NETD_WIFI=iwx0=/bin/true NETD_DHCP_ALL=0 NETD_SKIP_LINKS= NETD_DHCP_LINKS= NETD_DRY=1 \
    NETD_HOLD_DIR=$NB/hold "$KSH" -c ". '$T/$1.d'; PATH=$T/ibin:$T/dbin:\$PATH; $2" > "$NB/log" 2>&1 ) ; }
STUCK='iwx0       INIT_REBOOT      2     0         0  ' SDESC='INIT_REBOOT, sent 2, received 0'
nres() { grep -c '^disable-addr -t iwx0/dhcp$' "$NB/calls"; }
iset wait U-- "$STUCK" 'ok:?'
irun new 'apply; wait; SECONDS=$((SECONDS + 30)); apply; wait
  echo "n30 $(grep -c disable-addr "$NB/calls")" >> "$NB/n"; SECONDS=$((SECONDS + 20)); apply; wait'
cat "$NB/log" "$NB/calls" > "$T/log"
grep -qx 'n30 0' "$NB/n" && [ "$(nres)" = 1 ] && grep -qx 'enable-addr -t iwx0/dhcp' "$NB/calls" &&
  ! grep -q 'delete-addr' "$NB/calls" &&
  grep -q "iwx0: no lease (dhcpagent: $SDESC): DHCP restarted" "$NB/log" &&
  ok "(i) stuck 45 s with no lease: DHCP restarted once, by disable/enable-addr -t (the persistent config stays)" ||
  no "(i) a stuck persistent iwx0/dhcp was not restarted after NETD_DHCP_STUCK"
iset back U-- "$STUCK" 'ok:?'
irun new 'apply; wait; for t in 50 100 150 200 260 340 400 500 560; do SECONDS=$t; apply; wait; done'
cp "$NB/log" "$T/log"
[ "$(nres)" = 4 ] && ok "(i) still stuck: restarts back off (45, 90, 180 s: 4 restarts in 560 s, not 9)" ||
  no "(i) backoff: $(nres) restarts in 560 s"
iset temp --- "$STUCK" 'ok:?'
irun new 'apply; wait; SECONDS=$((SECONDS + 50)); apply; wait'
cp "$NB/calls" "$T/log"
grep -qx 'delete-addr iwx0/dhcp' "$NB/calls" && grep -qx 'create-addr -t -T dhcp -w 30 iwx0/dhcp' "$NB/calls" &&
  ! grep -q 'disable-addr' "$NB/calls" &&
  ok "(i) netd's own temporary addrobj is restarted by delete-addr + create-addr -t" ||
  no "(i) temporary addrobj restart"
iset up U-- "$STUCK" 'ok:?'; echo iwx0:WiFi:down > "$NB/phys"
irun new 'apply; wait; echo iwx0:WiFi:up > "$NB/phys"; apply; wait'
cat "$NB/log" "$NB/calls" > "$T/log"
[ "$(nres)" = 1 ] && grep -q "iwx0: link up with no lease (dhcpagent: $SDESC): DHCP restarted" "$NB/log" &&
  ok "(i) the link comes up with no lease: DHCP restarted at once" || no "(i) link up with a stuck lease not restarted"
iset relink U-- "$STUCK" 'ok:192.0.2.12/24'	# the status line matters only once the lease is gone
irun new 'apply; wait; echo iwx0:WiFi:down > "$NB/phys"; echo inaccessible:192.0.2.12/24 > "$NB/addr"; apply; wait
  echo iwx0:WiFi:up > "$NB/phys"; echo "ok:?" > "$NB/addr"; apply; wait
  echo "n0 $(grep -c disable-addr "$NB/calls")" >> "$NB/n"; SECONDS=$((SECONDS + 50)); apply; wait'
cat "$NB/log" "$NB/calls" > "$T/log"
grep -qx 'n0 0' "$NB/n" && [ "$(nres)" = 1 ] &&
  ok "(i) the link comes back up after a lease: dhcpagent re-verifies it, restarted only NETD_DHCP_STUCK s later" ||
  no "(i) link up after a lease: restarted at once, or never"
iset unplug U-- "$STUCK" 'ok:?'; printf '%s\n' iwx0:WiFi:up usbecm0:Ethernet:up > "$NB/phys"
echo 'default 192.0.2.1 UG 1 0 usbecm0' > "$NB/routes"
irun new 'apply; wait; SECONDS=$((SECONDS + 1)); apply; wait
  : > "$NB/routes"; echo iwx0:WiFi:up > "$NB/phys"; apply; wait'
cat "$NB/log" "$NB/calls" > "$T/log"
[ "$(nres)" = 1 ] && grep -q "iwx0: wired default gone, no lease (dhcpagent: $SDESC): DHCP restarted" "$NB/log" &&
  ok "(i) the wired default goes (dongle unplugged) with wifi stuck: wifi's DHCP restarted at once" ||
  no "(i) wired default gone: wifi not restarted"
quiet() { # quiet <name> <status line> <state:addr> [held]: 600 s of applies, no restart
  iset "$1" U-- "$2" "$3"; [ -n "${4:-}" ] && { mkdir -p "$NB/hold"; : > "$NB/hold/iwx0.down"; }
  irun new 'apply; wait; SECONDS=$((SECONDS + 600)); apply; wait'; cp "$NB/calls" "$T/log"; [ ! -s "$NB/calls" ]; }
quiet bound 'iwx0       BOUND            4     1         0  ' 'ok:192.0.2.12/24' &&
  ok "(i) a bound lease is left alone" || no "(i) restarted a bound lease"
quiet answered 'iwx0       REQUESTING       3     1         0  ' 'ok:?' &&
  ok "(i) a DHCP exchange with an answer (received 1) is left alone" || no "(i) restarted one that had an answer"
quiet held "$STUCK" 'ok:?' held && ok "(i) a link solnix-nm holds is left alone" || no "(i) restarted a held link"
iset old U-- "$STUCK" 'ok:?'; echo iwx0:WiFi:down > "$NB/phys"
irun old 'apply; wait; echo iwx0:WiFi:up > "$NB/phys"; apply; wait; SECONDS=$((SECONDS + 600)); apply; wait'
cp "$NB/calls" "$T/log"
! grep -q -- '-addr' "$NB/calls" && ok "(i) NEG $OLD_REV's apply() never restarts the stuck DHCP" ||
  no "(i) NEG the old apply() restarted it"
fi

[ $bad = 0 ] && echo "RESULT PASS" || echo "RESULT FAIL"
exit $bad
