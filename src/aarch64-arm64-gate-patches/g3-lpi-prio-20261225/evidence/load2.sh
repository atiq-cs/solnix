#!/bin/sh
# a64g3: interrupt load for the m7g repro: nvme reads/writes (LPI 8193, PIL 5) and ena traffic.
# Bounded: N rounds, each about 20 s.  Writes only under /var/tmp/a64g3-load.
N=${1:-30}
D=/var/tmp/a64g3-load; mkdir -p $D
i=0
while [ $i -lt $N ]; do
  i=$((i+1))
  dd if=/dev/urandom of=$D/f.$((i % 3)) bs=1024k count=200 2>/dev/null
  sync
  dd if=/dev/rdsk/c1t1d0p0 of=/dev/null bs=1024k count=1500 iseek=$((i * 300 % 6000)) 2>/dev/null &
  P1=$!
  dd if=/dev/rdsk/c1t1d0p0 of=/dev/null bs=4k count=150000 iseek=$((i * 40000 % 2000000)) 2>/dev/null &
  P2=$!
  wait $P1 $P2
  echo "round $i $(date -u +%H:%M:%S) $(kstat -p cpu:0:intrstat:level-5-count cpu:0:intrstat:level-6-count | awk '{printf "%s ", $2}')"
done
echo LOAD_DONE
