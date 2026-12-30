#!/bin/sh
# negative-controls.sh: sabotage each piece btabi_test covers and require the test to fail
# (the ../netbt/negative-controls.sh pattern). Run from kmod/ after `gmake btabi_test`.
set -u
here=$(cd .. && pwd)
work=$(mktemp -d /tmp/btabi-neg.XXXXXX) || exit 1
trap 'find "$work" -depth -delete' EXIT
caught=0; total=0; bad=0

sab() {	# file (relative to bluetooth/), sed expression, label
	total=$((total + 1))
	d="$work/$total"; mkdir -p "$d"
	cp -R "$here/kmod" "$here/iwmbtfw" "$here/netbt" "$d/"
	find "$d" -name '*.o' -type f -delete; find "$d" -name btabi_test -type f -delete
	chmod -R u+w "$d"
	f="$d/$1"
	sed "$2" "$f" > "$f.new" && mv "$f.new" "$f"
	if cmp -s "$here/$1" "$f"; then
		echo "NEG $total ($3): target text not found -- PROBLEM"; bad=1; return
	fi
	if ! (cd "$d/kmod" && gmake -f Makefile.illumos btabi_test >build.log 2>&1); then
		echo "NEG $total ($3): sabotaged tree did not build -- PROBLEM"; bad=1; return
	fi
	if (cd "$d/kmod" && ./btabi_test ../netbt/fixtures/*.hcx >run.log 2>&1); then
		echo "NEG $total ($3): NOT caught -- PROBLEM"; bad=1
	else
		echo "NEG $total ($3): caught ($(grep -c 'selftest FAIL' "$d/kmod/run.log") checks failed)"
		caught=$((caught + 1))
	fi
}

sab kmod/btabi.h 's/return (EWOULDBLOCK);\t\/\* timed out \*\//return (0);/' "cv timeout reported as a wakeup"
sab kmod/btabi.h 's/return (EINTR);/return (EWOULDBLOCK);/' "cv signal reported as a timeout"
sab kmod/btabi.h 's/(ulen) != sizeof (struct btabi_sockaddr) ? EINVAL :/0 ? EINVAL :/' "sockaddr length not checked"
sab kmod/btabi.h 's/memcpy(&(k)->bt_bdaddr, (u)->bt_bdaddr, 6),/memcpy(\&(k)->bt_bdaddr, (u)->bt_bdaddr + 1, 5),/' "bdaddr copied one byte off"
sab kmod/btabi.h 's/ev\[3\] != 0x05 || ev\[4\] != 0xfc || ev\[5\] != 0x00)/ev[3] != 0x05 || ev[4] != 0xfc)/' "gate ignores a failed status"
sab kmod/btabi.h 's/if (i + 2 + ev\[i + 1\] > end)/if (0)/' "gate TLV walk runs past the event"
sab iwmbtfw/ugen_evq.c 's/elen = 2 + (size_t)q->buf\[1\];/elen = 1 + (size_t)q->buf[1];/' "event length one byte short"
sab iwmbtfw/ugen_evq.c 's/if (q->len < elen)/if (q->len + 1 < elen)/' "event popped before its last packet"

echo "negative controls: $caught/$total caught"
[ "$bad" -eq 0 ] && [ "$caught" -eq "$total" ]
