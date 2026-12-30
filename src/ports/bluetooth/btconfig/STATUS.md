# btconfig: status (phase 1 P8, bluetooth-phase1-plan.md 6)

`btconfig` is NetBSD's btconfig(8), unmodified, linked with libbluetooth's bt_dev.c and bluetooth.c. It reaches a
unit only through PF_BLUETOOTH raw HCI sockets (socketmod/sockbt, ../kmod), so it is the phase-1 acceptance tool:
`btconfig ubt0 up` then `btconfig ubt0 inquiry` (plan 0; docs/bluetooth-lixi-test-sheet.md).

| piece | state | notes |
|---|---|---|
| btconfig: list, up/down, -v info, -s/-z stats, inquiry with remote names | REAL, tested on btfx | the other set options (name, class, scan modes, auth, ...) are the same SIOCSBT*/bt_devreq paths, untested |
| libbluetooth bt_dev* | REAL | bt_devopen/bt_devreq/bt_devinquiry/bt_devenum/bt_devinfo/bt_devfilter |
| bt_gethostbyaddr | REAL | reads /etc/bluetooth/hosts if it exists; nothing ships one |
| kqueue/kevent | REAL, one use only | poll(2) underneath; any other kevent call is EINVAL |
| SDP (sdp_*.c) | not built | phase 3 |
| misc/btfx | TEST ONLY | not in any kernel tree; `modload` by path for fixture-test.sh |

## Tests

* `gmake check` (and the Nix build): `compat_test` (sockaddr_bt = the kernel's 16 bytes, read by the kernel's own
  BTABI_FROM_USER; bt_devrecv's timeout, whole-packet and short-packet paths over kevent; bt_devsend; the bit
  macros on a class of device; le16dec; snprintb on btconfig's flags format; bt_aton/bt_ntoa) and
  `negative-controls.sh`: 8 sabotages, each must fail it (7 in the compat layer, 1 a transcript hcx2c must refuse).
* The Nix build's symbol gate for btfx: unresolved 0 against the proto and kernel-nd plus misc/netbt, exports
  exactly _init/_fini/_info, one bogus extern = one more unresolved.
* `fixture-test.sh` (root, a host with no Bluetooth; EC2 bt3-t1, July kernel ac45d71): with no unit, `btconfig`
  and `btconfig -l` print nothing and exit 0; with btfx loaded, 4 units listed; btfx0 up/-v/inquiry/down with the
  transcript consumed exactly (49 records); unprivileged up = EPERM while unprivileged -v and inquiry work (the
  hci_socket.c command list); NEGs: bootloader image -> ENODEV with 0 commands sent, inquiry Command Status 0x0c ->
  EIO, no Remote Name Complete -> ETIMEDOUT; btfx refuses modunload while a unit is up. `polltest btfx0`: queued
  events wake poll(POLLIN) within 1 s and an empty socket is not readable. Against bt2's sockbt (sd_poll =
  sock_poll_notsupp) polltest fails both checks and every btconfig request times out.

## Known gaps

* No hardware yet: the first `btconfig ubt0 up` on an AX211 is the lixi sheet's step 4.
* The transcript is written from the spec, not recorded; the lixi recording (sheet step 1) replaces it when it exists.
