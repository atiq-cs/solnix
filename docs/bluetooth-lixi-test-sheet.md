# Bluetooth phase 1 on lixi: the maintainer's test sheet

What this tests: the kernel half of phase 1 (docs/bluetooth-phase1-plan.md T2 and T4-T6)
on the X1 Extreme Gen 5's AX211 (USB 8087:0033), and it records an HCI transcript for the
fixtures. EC2 has no Bluetooth, so this is the first time ubt meets the hardware. Each step
says what to expect. Stop at the first step that differs and keep its output.

Phase 1 is done when `btconfig ubt0 up` brings the unit up and `btconfig ubt0 inquiry`
lists a device in range (the plan's acceptance, step 4 below). btconfig is NetBSD's,
unmodified (src/ports/bluetooth/btconfig); on EC2 it passed the same steps against a
transcript-replay unit (btconfig/STATUS.md).

You need: a Bluetooth device in discoverable mode within a few metres (a phone with its
Bluetooth settings page open), the wired link (usbecm0) for the session, and `dumpadm`
armed. A kernel module bug in steps 3-6 can panic the machine.

Paths below: `$BT` is `pkgs.solnix.bluetooth-driver` (netbt, sockbt, ubt, sockbt_test),
`$FW` is `pkgs.solnix.btintelfw`, `$HT` is `pkgs.solnix.hcitest`, and
`$UG` is `/dev/usb/8087.33/0`, the AX211's ugen directory. With
`hardware.bluetoothUbt.enable = true` in the generation, the modules are in the BE kernel
tree, ubt has a major, /etc/sock2path.d/solnix-bluetooth registers the socket family, and
`btconfig` (`pkgs.solnix.btconfig`) is on PATH. Before that generation, run it as
`$(nix build --print-out-paths .#btconfig)/bin/btconfig`.

## 1. Before anything: the userland core on the real controller (T2, no kernel change)

    pfexec $FW/bin/btintelfw -d $UG -l   # load the firmware (once per power-on)
    pfexec $HT/bin/hcitest -d $UG -i -W /var/tmp/lixi-up-inquiry.hcx

Expect: `ubt0: bdaddr ...  flags 0x0003 UP RUNNING`, the buffer sizes and features,
then `inquiry: complete, N devices` with N >= 1 and `rc=0`. The `-W` file is the
recorded transcript, scrubbed as it is written (remote addresses keep only their OUI).

NEG: after a reboot and before `btintelfw -d $UG -l`, the same `hcitest` must print
`controller not operational (img_type 0x01)` and `rc=4`, and send no HCI_Reset.

Send `/var/tmp/lixi-up-inquiry.hcx` back: it becomes `src/ports/bluetooth/netbt/fixtures/
lixi-up-inquiry.hcx`, and every later build replays it (hcitest and btabi_test both).
Look through it first; it should hold no full remote address.

## 2. Load the stack without binding the device (T3, reversible, no reboot)

    pfexec modload -p misc/netbt
    pfexec modload -p socketmod/sockbt
    $BT/bin/sockbt_test                 # as yourself: an unprivileged socket
    btconfig; echo rc=$?                # as yourself

Expect `sockbt_test: PASS (0 failures)`. With no ubt unit, SIOCNBTINFO gives ENXIO, so
`btconfig` lists nothing: no output and `rc=0`.
(With the option on, inittab's soconfig already registered 33 4 1 sockbt at boot:
`soconfig -l | grep sockbt` shows it.)

## 3. Bind ubt to the HCI interface (T4: needs a boot-once BE)

The plan (section 5) puts every ubt attach in a boot-once BE, because the attach writes
/etc/path_to_inst and /dev links. Build the generation with
`hardware.bluetoothUbt.attachAtBoot = true` (which adds the driver_aliases line
`ubt "usbif8087,33.config1.0"`), stage it boot-once, reboot into it, then:

    prtconf -D | grep -i -B2 -A2 ubt    # ubt, instance 0, under the 8087,33 device node
    ls /dev/usb/8087.33/0/              # ugen is still there (usb_mid kept the device)
    btconfig -l                         # the unit list
    pfexec $FW/bin/btintelfw -d $UG -l  # the loader still works while ubt is down

Expect ubt0 attached to interface 0 only (one instance, not two), `btconfig -l` printing
`ubt0` and nothing else, and the ugen nodes still present. The run-time alternative, without attachAtBoot:
`pfexec update_drv -a -i '"usbif8087,33.config1.0"' ubt`, then replug or
`cfgadm -c unconfigure usb1/10; cfgadm -c configure usb1/10`. That also writes
/etc/path_to_inst, so do it in the boot-once BE too.

## 4. Up and inquiry (T5: the phase-1 acceptance)

    pfexec btconfig ubt0 up
    btconfig ubt0                       # as yourself
    btconfig -v ubt0
    btconfig ubt0 inquiry

Expect `btconfig ubt0 up` to print nothing and exit 0, then `ubt0: bdaddr <the adapter's>
flags 0x3<UP,RUNNING>` with the buffer sizes (`num_acl`, `acl_mtu`), and from `-v` the HCI
version, class, name and options. Expect from `inquiry` `Device Discovery from device:
ubt0 ... N responses` with N >= 1, then for each responder its bdaddr, name, class, page
scan mode, clock offset and rssi. It runs about 10 s, plus a name request per device.
Before you send the output back, cut each responder's bdaddr to its first three bytes.

Without pfexec, `btconfig ubt0 up` must fail with `SIOCSBTFLAGS: Not owner`. The other
three need no privilege.

NEG (bootloader guard): after a reboot and before `btintelfw -d $UG -l`, `pfexec btconfig
ubt0 up` must fail with `btconfig: SIOCSBTFLAGS: No such device`, the console must say
`ubt0: controller not operational (image type 0x01)`, `btconfig -s ubt0` must show
`Commands sent 0`, and afterwards `btintelfw -d $UG -r` must still read the controller (no
HCI_Reset was sent).

NEG (exclusive endpoint): with ubt0 up, `pfexec $FW/bin/btintelfw -d $UG -V` must fail with
EBUSY at once, not hang.

## 5. Down/up eight times (T6: the data toggle)

    for i in 1 2 3 4 5 6 7 8; do pfexec btconfig ubt0 down; pfexec btconfig ubt0 up || echo FAIL $i; done

Expect 8 of 8 ups. Each up runs the Intel Read Version and the HCI init sequence, so a
lost first event shows up as an init timeout: `SIOCSBTFLAGS: Resource temporarily
unavailable` (EWOULDBLOCK, which is EAGAIN on illumos).

NEG: add `ubt-no-toggle-reset=1;` to /kernel/drv/ubt.conf in the test BE (create it),
`update_drv ubt`, and repeat: expect failures on alternating cycles. Remove the file after.

## 6. Unload (still in the test BE)

    pfexec btconfig ubt0 down
    pfexec modunload -i <ubt id from modinfo>    # refused while ubt0 is up: down it first
    pfexec soconfig 33 4 1; pfexec modunload -i <sockbt id>; pfexec modunload -i <netbt id>

Expect each modunload to succeed once the unit is down; netbt is refused while ubt or
sockbt is loaded. The next ordinary reboot returns to the default BE.

## What to send back

The outputs of steps 1-6, `/var/tmp/lixi-up-inquiry.hcx`, and
`grep -iE 'ubt|netbt|sockbt' /var/adm/messages`.
