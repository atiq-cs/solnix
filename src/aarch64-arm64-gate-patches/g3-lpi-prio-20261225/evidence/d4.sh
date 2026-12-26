#!/bin/sh
# a64g3 remote: compact read of one compressed dump ($1 = N of vmdump.N).  Makes ena safe first
# (level 7) because this runs on the m7g.  Leaves no expanded files behind.
N=$1
Z=$(find /nix/store/dq7l9qnm60zh7hwzab0329wifwad4var-zlib-1.4 -name 'libz.so.1' | head -1)
LIBCTF_DECOMPRESSOR=$Z; export LIBCTF_DECOMPRESSOR
sh /var/tmp/patchpil.sh ena_ 0x6 0x7 | grep wrote
echo "== panic lines since 02:58"
egrep 'panic\[cpu' /var/adm/messages | tail -5 | cut -c1-52
ls -l /var/crash/solnix | awk '{print $5, $6, $7, $8, $9}' | tail -6
cd /var/crash/solnix || exit 1
savecore -f vmdump.$N . >/dev/null 2>&1
M="mdb unix.$N vmcore.$N"
echo "== dump $N"
echo '::status' | $M 2>&1 | egrep 'panic message|image uuid'
echo '::panicinfo' | $M | egrep '^ +(cpu|thread|x24|x4) '
echo '*panic_thread::print kthread_t t_flag t_pil t_intr' | $M
echo '::walk cpu | ::print cpu_t cpu_id cpu_intr_actv cpu_base_spl cpu_m.mcpu_pri' | $M | tr '\n' ' '; echo
echo '::interrupts' | $M | grep LPI
SP=$(echo '::panicinfo' | $M | awk '$1=="sp"{print $2}')
STK=$(echo '*panic_thread::print kthread_t t_stk' | $M | awk '{print $3}')
echo "$SP,((($STK-$SP)%8)+4)/nap" | $M > /var/tmp/d4.$N.stack 2>&1
echo "== frames"
egrep 'intr_thread_prolog\+|do_interrupt\+|from_current_el_irq|dispatch_hardint\+|av_dispatch_autovect\+|nvme_|ena_|blkdev|bd_|switch_sp_and_call' /var/tmp/d4.$N.stack | awk '{print $2}' | tr '\n' ' '; echo
echo "== intr_thread_prolog frame (fp lr cpu rp pil x19 intid newipl iar rp)"
L=$(grep -n 'do_interrupt+0x120' /var/tmp/d4.$N.stack | head -1 | cut -d: -f1)
sed -n "$((L-1)),$((L+8))p" /var/tmp/d4.$N.stack | awk '{printf "%s ", $2} END {print ""}'
rm unix.$N vmcore.$N
