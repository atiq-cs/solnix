#!/usr/bin/env python3
# p14-its-lpi-prio16.py <gate> : a64g3.  A Graviton3 (m7g) Nitro VM behaves as if an LPI is taken
# when (its priority & 0xf0) < ICC_PMR_EL1: an LPI's priority counts at 16 levels while the CPU
# interface reports 5 priority bits, so PMR keeps 32 (measured on m7g.large, see README.md).
# gicv3_its.c gives an LPI the priority 0xf8 - 8*ipl, which has bit 3 set at every even IPL, so
# PMR at the handler's own level does not mask a second LPI of that level (ena, IPL 6: 0xc8
# against PMR 0xc8) and intr_thread_prolog() trips ASSERT((cpu->cpu_intr_actv & (1 << pil)) == 0)
# at armv8/os/intr.c:257.  Give an LPI the priority of the odd IPL at or below its own (a multiple
# of 16), which PMR masks at the LPI's own level on both Graviton2 and Graviton3.  The handler
# still runs at its own IPL; the cost is that an LPI at an even IPL no longer preempts a handler
# one level below it.
# UNTESTED: not compiled, not booted.  Run against 6cd2521c1e and the upstream tip of 2026-12-24.
import sys
p = sys.argv[1] + '/usr/src/uts/armv8/io/gicv3_its.c'
s = open(p).read()
if 'ITS_LPI_PRIO' in s:
    print('p14 already applied')
    sys.exit(0)
D = '#define\tGITS_CMD_INVALL\t\t\t0x0d\n'
M = ('\n/*\n'
     ' * The priority programmed for an LPI at a given IPL.  Some platforms (AWS\n'
     ' * Graviton3 guests) compare an LPI\'s priority against ICC_PMR_EL1 at 16\n'
     ' * levels although the CPU interface reports 32, so a priority with bit 3\n'
     ' * set is not masked by a PMR of the same value.  Use the priority of the\n'
     ' * odd IPL at or below this one, which is always a multiple of 16.\n'
     ' */\n'
     '#define\tITS_LPI_PRIO(ipl)\t\tGIC_IPL_TO_PRIO(((ipl) - 1) | 1)\n')
U = 'GIC_IPL_TO_PRIO(hdlp->ih_pri)'
assert s.count(D) == 1, ('GITS_CMD_INVALL define', s.count(D))
assert s.count(U) == 3, ('LPI priority call sites', s.count(U))
s = s.replace(D, D + M).replace(U, 'ITS_LPI_PRIO(hdlp->ih_pri)')
open(p, 'w').write(s)
print('p14 ok')
