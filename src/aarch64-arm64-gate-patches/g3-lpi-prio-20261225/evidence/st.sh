#!/bin/sh
# a64g3 remote: one-screen status.  Read-only.
Z=$(find /nix/store/dq7l9qnm60zh7hwzab0329wifwad4var-zlib-1.4 -name 'libz.so.1' | head -1)
LIBCTF_DECOMPRESSOR=$Z; export LIBCTF_DECOMPRESSOR
echo "$(date -u +%H:%M:%S) $(uptime | sed 's/,.*//') cpu=$(psrinfo -vp | tail -1 | awk '{print $2}') panics=$(egrep -c 'panic\[cpu' /var/adm/messages)"
echo "conf: $(grep -c '^pci-class-priorities' /kernel/drv/ena.conf) line(s): $(grep '^pci-class-priorities' /kernel/drv/ena.conf)"
echo '::interrupts' | mdb -k 2>/dev/null | grep LPI | awk '{printf "%s:%s:pil%s ", $1, $5, $4} END {print ""}'
echo '*gicv3_soft_state::softstate 0 | ::print gicv3_conf_t gc_lpi_prop | ::dump -q -w 1 -g 1 -l 8' | mdb -k 2>/dev/null | tail -1
kstat -p cpu:0:intrstat:level-5-count cpu:1:intrstat:level-5-count cpu:0:intrstat:level-6-count cpu:1:intrstat:level-6-count cpu:0:intrstat:level-7-count cpu:1:intrstat:level-7-count | awk '{printf "%s=%s ", $1, $2} END {print ""}' | sed 's/cpu:\([01]\):intrstat:level-\([0-9]*\)-count/c\1L\2/g'
