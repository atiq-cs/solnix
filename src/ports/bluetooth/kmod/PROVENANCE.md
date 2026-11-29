# kmod (Bluetooth phase 1 P6, P7, P9): provenance and licence

## Vendored, unmodified (`upstream/netbt/`, read-only)

| file | lines | $NetBSD$ revision | sha256 |
|---|---|---|---|
| hci_socket.c | 952 | 1.48 2024/07/05 | 7af7992c48cbc1363b9f3db5443ef213d340550bab1b4b6abfa99baac3bb44f5 |

From NetBSD src trunk 26c769bcf6ba (git mirror, 2026-11-01), the same tree as
`../netbt/upstream/netbt/` (see ../netbt/PROVENANCE.md), whose five hci_*.c the
kernel build also compiles, unmodified. Licence: BSD, Iain Hibbert 2005; the file
keeps its copyright block, and `grep -c 'advertising materials'` is 0. No GPL code:
Linux btusb, btintel and BlueZ were not read.

## Reused, unchanged

* `../netbt/mbuf.c`, `../netbt/mbuf_ops.c`, `../netbt/compat/mbuf.h`: the BSD mbuf
  subset the userland core uses; `shadow/` maps their libc calls onto kmem.
* `../iwmbtfw/ugen_evq.c`: bt1's event reassembly from 64-byte interrupt packets
  (plan 2.1), linked into ubt.

## New solnix code (CDDL-compatible; no NetBSD code copied outside upstream/)

* `kshim_k.h`, `kshim_k.c`: the NetBSD KPI the core names over the illumos DDI:
  kmutex/kcondvar (cv_timedwait_sig -> cv_reltimedwait_sig), softint -> one
  single-thread taskq, malloc with a size header, kauth -> secpolicy_net_config plus
  the listener hci_init registers, callout/pool STUBs that warn and fail safe.
* `sock_k.h`, `sock_k.c`: the NetBSD socket-buffer and sockopt calls hci_socket.c
  makes, over a sockfs socket module (sbappendaddr -> T_UNITDATA_IND -> su_recv).
* `sockbt.c`: socketmod/sockbt, `smod_reg_t` + `sock_downcalls_t` shaped like the
  gate's sockmod_pfp.c, each downcall one hci_usrreqs call under bt_lock.
* `ubt.c`: drv/ubt over USBA. Structure and state machine after NetBSD
  sys/dev/usb/ubt.c (Itronix 2006), rewritten (no line compiled); the Intel
  bootloader gate is FreeBSD ng_ubt_intel.c's rule, reimplemented.
* `btabi.h`: pure code shared with the userland test (cv results, the user
  sockaddr_bt without bt_len, the 0xfc05 TLV walk).
* `netbt_mod.c`, `mbuf_k.c`, `stubs_k.c`, `shadow/`, `*.mapfile`,
  `Makefile.illumos`, `btabi_test.c`, `negative-controls.sh`, `sockbt_test.c`.
