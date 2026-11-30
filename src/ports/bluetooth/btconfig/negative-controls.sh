#!/bin/sh
# negative-controls.sh: break each piece compat_test covers and require it to fail (the
# ../kmod/negative-controls.sh pattern), then require hcx2c.awk to refuse a bad transcript.
# Run from btconfig/ after `gmake check`'s compat_test build; UTSINC as for the Makefile.
set -u
here=$(cd .. && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/btconfig-neg.XXXXXX") || exit 1
trap 'find "$work" -depth -delete' EXIT
caught=0; total=0; bad=0

sab() {	# file (relative to bluetooth/), sed expression, label
	total=$((total + 1))
	d="$work/$total"; mkdir -p "$d"
	cp -R "$here/btconfig" "$here/kmod" "$here/netbt" "$d/"
	find "$d" \( -name '*.o' -o -name '*.a' -o -name compat_test \) -type f -delete
	chmod -R u+w "$d"
	f="$d/$1"
	sed "$2" "$f" > "$f.new" && mv "$f.new" "$f"
	if cmp -s "$here/$1" "$f"; then
		echo "NEG $total ($3): target text not found -- PROBLEM"; bad=1; return
	fi
	if ! (cd "$d/btconfig" && gmake -f Makefile.illumos UTSINC="${UTSINC:-/usr/include}" compat_test \
	    > build.log 2>&1); then
		echo "NEG $total ($3): sabotaged tree did not build -- PROBLEM"; bad=1; return
	fi
	if (cd "$d/btconfig" && ./compat_test > run.log 2>&1); then
		echo "NEG $total ($3): NOT caught -- PROBLEM"; bad=1
	else
		echo "NEG $total ($3): caught ($(grep -c '^FAIL' "$d/btconfig/run.log") checks failed)"
		caught=$((caught + 1))
	fi
}

sab btconfig/compat/netbt/bluetooth.h 's/^	uint8_t		bt_zero\[4\];/	uint8_t		bt_zero[5];/' \
    "sockaddr_bt one byte too long"
sab btconfig/compat/netbt/bluetooth.h 's/^	sa_family_t	bt_family;/	uint8_t bt_pad; sa_family_t bt_family;/' \
    "sockaddr_bt with NetBSD's leading byte"
sab btconfig/compat/kevent.c 's/if ((r = poll(&pfd, 1, (int)ms)) <= 0)/if ((r = poll(\&pfd, 1, (int)ms)) < 0)/' \
    "kevent reports a poll timeout as readiness"
sab btconfig/compat/kevent.c 's/ev->data = 1;/ev->data = 0;/' "kevent reports readiness as a timeout"
sab btconfig/compat/sys/cdefs.h 's/((__BIT((m) > (n) ? (m) : (n)) - 1 + __BIT/((__BIT((m) > (n) ? (m) : (n)) - 1 + 0 * __BIT/' \
    "__BITS drops its top bit"
sab btconfig/compat/sys/cdefs.h 's| / ((mask)| >> 0 * ((mask)|' "__SHIFTOUT does not shift"
sab btconfig/compat/sys/endian.h 's/(p\[0\] | (p\[1\] << 8))/(p[1] | (p[0] << 8))/' "le16dec big-endian"

# hcx2c.awk must refuse a transcript whose event length byte is wrong.
total=$((total + 1))
sed -E '/^E [^ ]+ 0e0a01091000/s/0e0a01091000/0e0b01091000/' "$here/btconfig/fixtures/btconfig-up-inquiry.hcx" \
    > "$work/badlen.hcx"
if cmp -s "$here/btconfig/fixtures/btconfig-up-inquiry.hcx" "$work/badlen.hcx"; then
	echo "NEG $total (transcript with a wrong event length): target text not found -- PROBLEM"; bad=1
elif awk -f "$here/btconfig/hcx2c.awk" "$work/badlen.hcx" > /dev/null 2>&1; then
	echo "NEG $total (transcript with a wrong event length): NOT caught -- PROBLEM"; bad=1
else
	echo "NEG $total (transcript with a wrong event length): caught (hcx2c refused it)"
	caught=$((caught + 1))
fi

echo "negative controls: $caught/$total caught"
[ "$bad" -eq 0 ] && [ "$caught" -eq "$total" ]
