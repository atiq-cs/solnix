# Graviton3 panic at armv8/os/intr.c:257: an LPI nests inside its own level (a64g3, 2026-12-25)

Status: root cause located by measurement on one m7g.large.  The kernel patch here
(p14) is UNTESTED: not compiled, not booted.  A configuration stopgap is TESTED.

## What happens

The solnix aarch64 image (main 6bb8bf6f, kernel `arm64-gate-0-g6cd2521c`, DEBUG) panics on
m7g.large with

    assertion failed: (cpu->cpu_intr_actv & (1 << pil)) == 0, file: ../../armv8/os/intr.c, line: 257

Line 257 is in intr_thread_prolog(), the entry for a hardware interrupt at PIL 10 or below.
All 11 crash dumps I read show the same thing (evidence/all-dumps-one-line-each.txt, and
evidence/dump1-pass1.txt and dump1-pass2.txt for one in full):

- the panic thread is an interrupt thread (`t_flag` 0x809) whose `t_pil` equals the PIL of the
  interrupt being entered, and `cpu_intr_actv` holds exactly that one bit;
- the stack is vpanic, assfail, intr_thread_prolog+0x164, do_interrupt+0x120, the EL1 IRQ
  vector, then the handler that was running (ena_io_intr under av_dispatch_autovect, or the
  instruction right after dispatch_hardint() unmasks IRQs);
- both interrupts are LPIs (MSI-X) of one driver: ena INTIDs 0x2003 and 0x2004 at PIL 6 in nine
  dumps.  Twice an INTID interrupted its own handler (an LPI has no active state);
- it happens on either CPU of the two.

So a PIL 6 LPI is delivered while a PIL 6 handler runs with ICC_PMR_EL1 set for PIL 6.  The
driver runs EOImode=1 and writes EOIR before the handler (do_interrupt()), so the priority mask
is the only thing that holds a same-level interrupt off.

## What decides it: the LPI's priority value

Each row is a run on m7g.large.  "PMR" is what gicv3_intr_enter() writes for the handler's
level, 0xF8 - 8 * ipl (`gc_pri32` is 1 on both machine types).  "LPI prio" is the byte in the LPI
property table, read with mdb.

| LPI prio | PMR  | how it was set                               | result                          |
|----------|------|----------------------------------------------|---------------------------------|
| 0xC8     | 0xC8 | stock: ena at PIL 6                          | panics, PIL 6 (9 dumps)         |
| 0xC8     | 0xC0 | ena handler level 6 -> 7 with mdb -kw        | 1.05M interrupts, no panic      |
| 0xC8     | 0xC8 | the same boot, level put back to 6           | panic within seconds of load    |
| 0xC0     | 0xC0 | ena at PIL 7 through ena.conf                | 887k interrupts, no panic       |
| 0xB8     | 0xB8 | ena at PIL 8 through ena.conf                | down as the stream began (no record), panics on the next two boots; the dump shows PIL 8 |
| 0xD0     | 0xD0 | stock: nvme at PIL 5                         | 619k interrupts, no panic       |
| 0xD0     | 0xD8 | nvme handler level 5 -> 4 with mdb -kw       | panic, PIL 4 (see note)         |

Note on the last row: a PMR of 0xD8 is not meant to mask priority 0xD0, so that panic is what the
GIC rules predict.  It shows disk load nests as readily as network load once unmasked, so the
stock nvme level is safe only because of its priority value.

On m6g.large the stock setting (0xC8 against 0xC8) took 481k ena interrupts without a panic.

An LPI whose priority has bit 3 set is not masked by a PMR equal to that priority; one with
bit 3 clear is.  The simplest model that fits all rows: on this platform an LPI is delivered
when `(priority & 0xF0) < PMR`, that is, LPI priorities carry 16 levels while PMR carries 32.
(Rounding PMR up to 16 levels for LPIs fits equally well; the fix is the same.)  The kernel maps
IPL to 0xF8 - 8 * ipl, which has bit 3 set at every even IPL.  ena sits at 6, nvme at 5, which
is why network load panics the machine and disk load does not.

The E7 and E8 rows were predictions written down before the runs
(/scratch/solnix-fanout1/a64g3/HANDOFF.md on werk).

## What this rules out

- A missing barrier after the PMR write: the same instructions mask correctly when the value
  is 0xC0.
- Redistributor assignment, PPI or SGI priorities, softints, a stale `cpu_intr_actv` bit, a
  blocked interrupt thread: none appears in any dump.
- A difference in what the guest programs: the property bytes and `gc_pri32` are identical on
  m6g and m7g.

## Not known

- Why the platform does this.  It is not visible from the guest.  My guess, unchecked, is that
  Graviton3 Nitro delivers LPIs by a path with four priority bits.
- Whether SPIs, PPIs, or SGIs behave the same.  Not tested.
- Any Graviton3 size other than m7g.large, c7g or r7g, metal, or Graviton4.

## The fix (p14, UNTESTED)

`p14-its-lpi-prio16.py <gate>` edits usr/src/uts/armv8/io/gicv3_its.c at 6cd2521c1e (the
upstream branch tip of 2026-12-24 still has the same three call sites).  An LPI at IPL n gets
the priority of the odd IPL at or below n, which is always a multiple of 16:

    #define ITS_LPI_PRIO(ipl)  GIC_IPL_TO_PRIO(((ipl) - 1) | 1)

The handler still runs at its own IPL.  The cost: an LPI at an even IPL no longer preempts a
handler one level below it (ena at 6 will not preempt nvme at 5).  `p14-its-lpi-prio16.diff` is
the patcher's output for review.  The patcher was run against the pinned file: it applies,
refuses to apply twice, and fails when an anchor is missing.  Nothing was compiled.

gicv3_its is one of the nine kmods-v4 objects (pkgs/illumos/aarch64/kernel.nix), so the fix
needs that module rebuilt and a new kmods tarball.

## The stopgap (TESTED, configuration only)

One line appended to /kernel/drv/ena.conf moves ena to an odd PIL:

    pci-class-priorities=0x20000,0xff0000,7;

With it, m7g.large passed 8 of 8 reboots each followed by a 60 s network stream (721k
interrupts, evidence/m7g-rate-ena-pil7-8boots.txt) and the 600 s run in the table; m6g.large
passed one boot and a 150 s stream (evidence/m6g-regression-ena-pil7.txt).  It covers ena only.
Any other MSI device at an even PIL would need the same treatment, which is what p14 removes.

A non-DEBUG kernel would not hit the assertion, but the fault would remain: a handler could
run nested in its own level, and (my inference, not tested) could interrupt a thread that has
raised its level to hold that handler's own spin mutex.  The assertion is the messenger.

## Evidence files

evidence/*.txt are command output from the instance.  evidence/*.sh are the scripts as they
ran: patchpil.sh (level change with mdb -kw), setconf.sh (ena.conf), st.sh (status line),
load2.sh and netload2.sh (load), d4.sh (dump reader).  The dumps themselves (2.2 GB) are in the
lane bank, werk and floki /scratch/solnix/solnix-bank-a64g3/.
