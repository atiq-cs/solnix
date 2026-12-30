# btconfig (phase 1 P8): provenance and licence

## Vendored, unmodified (`upstream/`, read-only)

NetBSD src trunk 26c769bcf6ba (git mirror, 2026-11-01), the tree ../netbt and ../kmod vendor from; each file was
compared byte for byte with that commit. Licences: BSD (Itronix Inc. 2006 for btconfig; Maksim Yevmenkin 2001-2009
and Iain Hibbert 2009 for libbluetooth) and BSD-2 (The NetBSD Foundation 2002, 2024 for snprintb.c). Each file keeps
its own copyright block. `grep -c 'advertising materials'` is 0 on every file. No GPL; BlueZ and Linux were not read.

| file | lines | $NetBSD$ revision | sha256 |
|---|---|---|---|
| btconfig/btconfig.c | 1141 | 1.28 2017/12/21 | 2a3bee88fc02c9cedec0c1facaa45e7457e7a3eee88a7ce6c4a8bc546b31c59c |
| btconfig/btconfig.8 | 204 | 1.19 2021/12/02 | 16405ae313ec4c9517544eeaa18586d070757de93772a4828268fe160a282b59 |
| libbluetooth/bt_dev.c | 899 | 1.5 2023/06/24 | 664be87324bd9e72d38f6b5c37c22292f7edeba725aa70e0f31717f33e1b7589 |
| libbluetooth/bluetooth.c | 373 | 1.2 2024/06/18 | a4954afb8fca63354bdfcb0616fef399d802506d92eae4c57acd6e6eb480fac9 |
| libbluetooth/bluetooth.h | 197 | 1.5 2011/11/28 | de16bbbdcdfa42c41ae7fcdcc939e82f3c8288a5f7edd4dcfb91c063dc360d9c |
| libutil/snprintb.c | 323 | 1.51 2026/03/14 | b91b13ce30b35be0cfdc78f0ef26a486a6c9b5c15f6007c927543c50ccf47355 |

Paths upstream: usr.sbin/btconfig/, lib/libbluetooth/, common/lib/libutil/. Of libbluetooth only bt_dev.c (the
bt_dev* calls) and bluetooth.c (bt_aton/bt_ntoa, the /etc/bluetooth/hosts lookup) are built; the SDP part waits for
phase 3 (plan 1). No upstream file is edited and there is no patch file.

## New solnix code (CDDL-compatible; no NetBSD code copied outside upstream/)

* `compat/sys/cdefs.h`: __RCSID/__COPYRIGHT (dropped), __dead, __arraycount, __BEGIN_DECLS, and NetBSD's
  __BIT/__BITS/__SHIFTOUT bit-field macros, written from their documented meaning.
* `compat/sys/endian.h`: le16dec; illumos <endian.h> has the rest.
* `compat/util.h`: the snprintb prototypes.
* `compat/sys/event.h`, `compat/kevent.c`: the one kqueue/kevent use in bt_devrecv (one EVFILT_READ wait with a
  timeout), on poll(2). Not event ports: port_get with a zero timeout returns 0 on illumos without an event.
* `compat/netbt/bluetooth.h`: includes ../netbt's vendored <netbt/bluetooth.h> with its sockaddr_bt renamed, and
  defines the kernel's 16-byte one (kmod/btabi.h; plan 2.6), whose last pad byte is named bt_len so the vendored
  `sa.bt_len = sizeof(sa)` lines compile and are never read. AF_BLUETOOTH/PF_BLUETOOTH 33.
* `compat_test.c`, `negative-controls.sh`: the compat layer's test and 8 sabotages it must catch.
* `btfx.c`, `hcx2c.awk`, `mkfx.sh`, `fixtures/btconfig-up-inquiry.hcx`: misc/btfx, a test-only netbt unit that
  replays transcripts (the ../netbt/xport_fixture.c format); the transcript is written from the Bluetooth Core spec,
  NetBSD hci_event.c and btconfig.c, with RFC 7042 documentation addresses; not recorded.
* `polltest.c`, `fixture-test.sh`: the receive-path regression test and the end-to-end test against btfx.
* `Makefile.illumos`.
