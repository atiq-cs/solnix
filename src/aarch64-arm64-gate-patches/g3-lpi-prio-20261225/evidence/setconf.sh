#!/bin/sh
# a64g3 remote: set (or with "none" remove) the ena PIL through ena.conf, then reboot.
# usage: setconf.sh <pil|none>
C=/kernel/drv/ena.conf
[ -f /var/tmp/ena.conf.orig ] || cp -p $C /var/tmp/ena.conf.orig
cp /var/tmp/ena.conf.orig /var/tmp/ena.conf.new
[ "$1" = none ] || echo "pci-class-priorities=0x20000,0xff0000,$1;" >> /var/tmp/ena.conf.new
chmod u+w $C; cat /var/tmp/ena.conf.new > $C; chmod u-w $C
tail -1 $C; sync
nohup sh -c 'sleep 3; reboot' > /dev/null 2>&1 < /dev/null &
