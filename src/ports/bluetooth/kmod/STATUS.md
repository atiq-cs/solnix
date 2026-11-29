# Bluetooth kernel modules: status (phase 1 P6, P7, P9, P10; bluetooth-phase1-plan.md 6)

Three modules from the same NetBSD netbt sources hcitest runs in userland (../netbt):

| module | what | state |
|---|---|---|
| misc/netbt | hci_unit/event/misc/link/ioctl + hci_socket (vendored, unmodified) over kshim_k/sock_k, the BSD mbufs | REAL; loads/unloads on EC2 |
| socketmod/sockbt | PF_BLUETOOTH (33) SOCK_RAW BTPROTO_HCI: socket, bind, connect, send, recv, get/setsockopt, the SIOC?BT* ioctls | REAL; T3 on EC2 (no unit) |
| drv/ubt | USBA transport: interface 0, pipes only while up, Intel 0xfc05 gate, CLEAR_FEATURE(HALT) before every 0x81 open, ACL bulk in/out | REAL code, never attached: no Bluetooth on EC2. First attach is T4 on lixi |

| piece | state | notes |
|---|---|---|
| locks | REAL | bt_lock = one kmutex, before any softc lock; USBA callbacks take only sc_lock and hci_devlock |
| cv_timedwait_sig | REAL | cv_reltimedwait_sig + btabi_cv_rv (unit-tested) |
| softint | REAL | one single-thread taskq, taskq_dispatch_ent; a disestablished handle stays valid until no callback can reach it |
| malloc/free | REAL | kmem with a size header; mbufs from a kmem cache, KM_NOSLEEP |
| kauth | REAL | net_config passes; otherwise hci_socket.c's own listener (the unprivileged command and event lists) |
| callout, pool | STUB (warn, fail safe) | only ACL links arm a callout or take an L2CAP PDU |
| L2CAP / SCO functions | STUB (warn, fail safe) | stubs_k.c; the lists are real and empty, so an incoming connection is refused |
| SCO output | STUB | isochronous, interface 1: phase 7 |
| power management | none | ubt creates no PM components; whether usb_mid suspends an up unit is a T4-T6 question |
| suspend/resume | refused | DDI_SUSPEND fails the detach |

## Tests

* `gmake test` (and the Nix build): `btabi_test` over every ../netbt/fixtures transcript
  (cv mapping; sockaddr_bt ABI round trip and length check; the Intel gate's TLV walk on
  good, bootloader, failed and malformed replies; ubt's event reassembly with the
  transcript cut into 64-, 16- and 1-byte packets), and `negative-controls.sh`: 8
  sabotages, each must fail it.
* The Nix build's symbol gate: unresolved 0 against the proto and kernel-nd, exports
  exactly the mapfiles', one-bogus-extern negative control.
* EC2, no Bluetooth (bt2-t1, July kernel ac45d71): T3 = `sockbt_test` 13/13 after
  `modload netbt sockbt` + `soconfig 33 4 1 sockbt`, with the NEG that both no module and
  no sock2path entry give EPROTONOSUPPORT; ubt modload fails with no major (NEG), loads
  with one (`drvconfig -b`), attaches 0 instances, holds netbt (modunload netbt = busy),
  and all three unload clean.
* lixi: docs/bluetooth-lixi-test-sheet.md (T4-T6, and recording a transcript).

## Known gaps

* No btconfig yet (P8). `sockbt_test -U/-D/-I ubt0` makes btconfig's up/down/inquiry
  socket calls until it is ported.
* One unit at a time is what the tests cover; two ubt instances share bt_lock and the taskq.
