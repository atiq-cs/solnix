# Wi-Fi TX rate and speed on lixi: the maintainer's test sheet

What this tests: wip/wifi1 (the iwx TX rate reported to dladm, and the iwx/net80211 move to OpenBSD
HEAD) on the X1 Extreme Gen 5's AX211, and it measures the link before and after.  EC2 has no Wi-Fi, so
on EC2 the module only loaded and unloaded (on main's kernel 4a5822399e3f, three times, with a negative
control); this is its first run on the radio.  Stop at the first step that differs and keep its output.

It's done when steps 1 and 4 have numbers in them and step 3 shows a rate that isn't 6 Mb/s.

You need: lixi on the same AP and the same spot for both runs (same desk, same lid angle), a wired host
on the same LAN running `iperf3 -s` (floki: `nix shell nixpkgs#iperf3 -c iperf3 -s`), and the wired link
(usbecm0) or a console for the session, because step 2 restarts the radio.

Paths: `$NEW` is `pkgs.solnix.iwx-driver` from wip/wifi1 (`nix build --print-out-paths .#iwx-driver`,
x86 out 09gjvy268pk14rj33pgdi489bvykcy93 when built on x1 2026-11-30).  `$SRV` is the iperf3 server's
address.  iperf3 on lixi: `nix shell nixpkgs#iperf3` (cache.solnix.io serves it).

## 1. Before: the running driver (no change)

    dladm show-wifi iwx0
    dladm show-phys iwx0
    kstat -p link:0:iwx0:ifspeed
    dladm show-linkprop -p _txrate iwx0      # expect: "_txrate ... ?" or a NOTFOUND line
    iperf3 -c $SRV -t 30                     # lixi -> server (TX)
    iperf3 -c $SRV -t 30 -R                  # server -> lixi (RX)
    iperf3 -c $SRV -t 30 -P 4                # 4 streams
    iperf3 -c $SRV -t 30 -P 4 -R

Expect what the audit saw (2026-11-30): show-wifi `n 6Mb`, show-phys SPEED 0, ifspeed 0, and no
`_txrate` property.  Write down the six iperf3 receiver lines (Mbits/sec).  While a `-P 4` run goes,
note `prstat -mL 1 1 | head` from another shell: if one kernel thread sits near 100% SYS, the giant lock
is the limit (PLAN section 4), not the radio.

## 2. Load the new module (reversible, no reboot)

The new driver replaces the running one for this boot only; the BE's kernel tree keeps the old one.

    pfexec svcadm disable -t solnix-netd     # it would rejoin iwx0 the moment it drops
    pfexec ipadm disable-if -t iwx0          # temporary: the persistent iwx0 config stays
    pfexec modunload -i $(modinfo | awk '$6 == "iwx" {print $1}')
    pfexec modload $NEW/kernel/drv/amd64/iwx
    pfexec devfsadm -i iwx                   # reattach iwx0 with the loaded module
    pfexec ipadm enable-if -t iwx0           # iwx0 and its iwx0/dhcp object, from the persistent config
    pfexec svcadm enable -t solnix-netd      # netd's wifi_keep joins; dhcpagent takes the lease

If `modunload` says busy, something still holds iwx0 (netd, an address object): `ipadm show-if`, then
retry.  If it can't be freed, do this step in a boot-once BE built from wip/wifi1 instead
(`solnix-rebuild boot` on the branch, `beadm activate -t`), which also proves the module in the tree.

Expect in /var/adm/messages: the usual `iwx0: hw rev 0x370, fw 77.f92b5fed.0, pnvm ...`, then
`iwx0 link up`.  No `firmware error`, no `SYSASSERT`.  The join should take as long as it does today.

## 3. The rate, read four ways

    dladm show-linkprop -p _txrate iwx0
    dladm show-wifi iwx0
    dladm show-phys iwx0
    kstat -p link:0:iwx0:ifspeed

Expect `_txrate` to read like `866.7 vht mcs9 nss2 80MHz gi0.4` or `300 ht mcs15 nss2 40MHz gi0.4`: the
rate in Mb/s, the mode (ofdm, ht, vht), MCS, streams, width, and guard interval.  show-phys SPEED and
ifspeed give the same rate (ifspeed in bit/s).  show-wifi SPEED is `--` for anything above 63.5 Mb/s
(dladm's wl_rates_t can't hold it; PLAN section 7), and its MODE still says `n` even on 11ac.

This answers the brief's question: **`vht` and `80MHz` mean lixi is already on 802.11ac**; `ht` means
11n, and then step 5.  Run `_txrate` a few times during an iperf3 run: the firmware raises the rate under
load and drops it when idle, so the idle value is often lower.

NEG (the old module, by step 1): no `_txrate`, ifspeed 0.

## 4. After: the same iperf3 runs

The six iperf3 runs from step 1, same server, same spot.  The rate change in step 2 is reporting only, so
throughput should be the same as step 1 within noise (run each twice if they differ by more than 10%).
A real difference would come from commit 2 (OpenBSD HEAD: the dynamic channel-width fix and the hwdecrypt
mbuf leak), which is worth knowing either way.

## 5. If step 3 says `ht` (11n) on channel 48

The AP offers 802.11ax/ac 80 MHz on channel 48 (floki, a Linux client of the same AP, sees 80 MHz there).
Collect, for the next lane:

    dladm scan-wifi iwx0                     # pfexec if it says permission denied
    grep -i 'iwx0' /var/adm/messages | tail -20

and `echo '::print -t struct iwx_softc sc_nvm' | pfexec mdb -k` is NOT on this sheet (no mdb on the
laptop's kernel during the day, per the lane rules); say if you want it and a lane will write the dcmd.

## 6. Put it back

Reboot.  The BE's kernel tree was never changed, and every change in step 2 was temporary (`-t`).
Without a reboot: step 2 again with `/kernel/drv/amd64/iwx` in place of `$NEW`.

Send back: steps 1, 3, and 4's output (the iperf3 lines and `_txrate`).  The plan these feed is
werk /scratch/solnix-fanout1/wifi1/PLAN.md.
