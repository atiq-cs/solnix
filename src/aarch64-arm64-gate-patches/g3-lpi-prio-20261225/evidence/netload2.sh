#!/usr/bin/env bash
# a64g3: ena RX load: stream the local raw to /dev/null on the instance.  usage: netload2.sh <streams> <seconds-each>
W=/scratch/solnix/tmp-a64g3
for i in $(seq 1 "$1"); do
  timeout -s KILL "$2" ssh -i $W/key.pem -o BatchMode=yes -o ConnectTimeout=20 -o UserKnownHostsFile=$W/known_hosts \
    root@"$(cat $W/repro.ip)" 'cat > /dev/null' < $W/a64.raw
  echo "stream $i rc=$? $(date -u +%H:%M:%S)"
done
echo NETLOAD_DONE
