# fprint/ -- the fingerprint stack NixOS builds for services.fprintd: libusb, libgusb, libfprint and fprintd with
# pam_fprintd, plus basu (the sd-bus library pam_fprintd talks to fprintd through, as on any system without systemd).
# Lane fp1, 2026-11-29.  A new dir, so no served drv moves; x86 only.  Versions are nixpkgs 7f81d69's.
#
# USB access is libusb's own illumos backend (os/sunos_usb.c), which opens a device's ugen(4D) endpoints.  The X1 Extreme
# Gen 5's Goodix 27c6:6594 already has them: usb_mid attaches to it (class 0xef, no interface driver) and makes ugen nodes
# under /dev/usb/27c6.6594/0, so no driver binding is needed (modules/config/fprintd.nix has one as a fallback).
#
# Departures from nixpkgs, and why:
#   * no udev, no libgudev: libfprint's udev rules and hwdb are off (illumos has no udev; device permissions come from
#     fprintd running as root), and its SPI drivers are not built (its meson builds them on Linux only).
#   * no polkit: solnix has none.  ./fprintd-solnix.py adds -Dpolkit=false, which authorizes a D-Bus caller by its uid: verify
#     and enroll of the caller's own prints need root or a member of -Dauth_group (seat, the desktop user's group, as
#     solnix-power maps polkit's allow_active); another user's prints need root.  It replaces polkit's check only.
#   * no systemd: fprintd is started by D-Bus activation (its system-services file, User=root) or by SMF.  pam_fprintd is
#     built on basu (fprintd's -Dlibsystemd=basu).  basu has no session tracking, so pam_fprintd's "skip remote sessions"
#     test is the PAM_RHOST check alone.
#   * no gtk-doc, man pages or installed tests.
# The in-build checks run each package's own C test suite; the Python suites (libfprint's virtual devices, fprintd's
# tests/fprintd.py) need pygobject, pycairo and python-dbusmock, which solnix does not package, so they run outside the build
# against these outs (fp1's evidence).
{ base, world, graphics, cli, gtk, media }:
let
  inherit (base) mkSrcPkg hostTools pkgconf zlib gettext openssl;
  inherit (graphics) libffi dbus;
  inherit (gtk) glib pcre2 cairo gobject-introspection;
  inherit (media) json-glib;
  fetch = url: sha256: { inherit url sha256; };
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -20 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  mesonTools = [ gtk.meson_1_10 graphics.samurai cli.python3 pkgconf gtk.gtkTools ] ++ hostTools;
  mesonBuild = flags: ''
    export PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true ${flags}
    samu -C _b -j''${NIX_BUILD_CORES:-8}
    samu -C _b install
  '';
  # GObject introspection: g-ir-scanner on PATH and the deps' GIRs on XDG_DATA_DIRS (desktop/gtk/base.nix giEnv)
  giSh = ''export XDG_DATA_DIRS="$(for d in $depsArg $linkDepsArg; do printf '%s/share:' "$d"; done)"'';
  # .pc Requires.private chains (glib -> pcre2/libffi, cairo -> png/freetype/fontconfig/pixman, freetype -> brotli/bz2)
  pcPriv = [ pcre2 libffi zlib gtk.libpng gtk.freetype gtk.fontconfig graphics.pixman graphics.expat
             base.nixChain.brotli base.nixChain.bzip2 ];
  # meson test with every test listed in <ok>, each required to pass; <env> goes in front (a bus, a machine id)
  mesonTests = env: ok: ''
    ${env} meson test -C _b --print-errorlogs --timeout-multiplier 4 ${ok} > "$W/test.log" 2>&1 \
      || { echo "FATAL: meson test failed:" >&2; tail -40 "$W/test.log" >&2; exit 1; }
    grep -E '^ *[0-9]+/[0-9]+ ' "$W/test.log" >&2
  '';
in
rec {
  # libusb 1.0.30 (LGPL-2.1-or-later): nixpkgs' libusb1, without udev (its illumos backend reads devinfo and opens ugen
  # nodes) and without docs.  The check is upstream's own test programs (stress, stress_mt, set_option, init_context).
  libusb1 = mkSrcPkg {
    pname = "libusb"; version = "1.0.30";
    src = fetch "https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2" "fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf";
    deps = [ world ]; nativeTools = [ cli.bzip2-bin pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-udev --enable-tests-build
      gmake -j''${NIX_BUILD_CORES}
      gmake check > "$W/check.log" 2>&1 || { tail -40 "$W/check.log" >&2; exit 1; }
      ${chk ''grep -E "^# (PASS|FAIL): " "$W/check.log" | tr -s ' ' | tr '\n' ' ' '' "^# PASS: 4 # FAIL: 0 $"}
      gmake install
    '';
  };

  # basu 0.2.1 (LGPL-2.1-or-later): systemd's sd-bus as a library of its own, nixpkgs' basu (audit and libcap off, as nixpkgs
  # has them off off Linux).  ./basu-illumos.py ports it: getpeerucred(3C) for the peer's credentials, the XPG4.2 socket
  # interfaces, the byte-order builtins, no file sealing, -lsocket -lnsl.  The check is basu's test suite under a private
  # session bus; test-bus-chat also needs a machine id, which a build has none of, so it is left out (it passes 20/20 on
  # x1 with /var/lib/dbus/machine-id present, and fails 20/20 without one, before and after the port).
  basu = mkSrcPkg {
    pname = "basu"; version = "0.2.1";
    src = fetch "https://git.sr.ht/~emersion/basu/archive/v0.2.1.tar.gz" "43b327073d1ac7bc6cbc0d3dfff729348fc970dfff0551ad40e366332e990204";
    deps = [ world ]; nativeTools = [ gtk.gperf dbus ] ++ mesonTools;
    build = ''
      python3 ${./basu-illumos.py} "$PWD"
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Daudit=disabled -Dlibcap=disabled"}
      export XDG_RUNTIME_DIR="$W/xdg"; mkdir -m 700 "$XDG_RUNTIME_DIR"
      ${mesonTests ''dbus-run-session --config-file=${dbus}/share/dbus-1/session.conf --''
        "test-bus-error test-bus-vtable test-bus-introspect test-bus-marshal test-bus-signature test-bus-cleanup test-bus-server test-bus-gvariant test-bus-creds test-bus-match test-bus-objects"}
    '';
  };

  # libgusb 0.4.9 (LGPL-2.1-or-later): GLib's libusb wrapper, libfprint's USB layer.  nixpkgs' gusb with introspection (libfprint's
  # GIR includes GUsb's) and no vapi or docs.  usb.ids is the world's.  Its self-test needs a real USB device, so the check is
  # gusbcmd listing the bus (no device on a build host is a valid answer, an unreadable bus is not).
  libgusb = mkSrcPkg {
    pname = "libgusb"; version = "0.4.9";
    src = fetch "https://github.com/hughsie/libgusb/releases/download/0.4.9/libgusb-0.4.9.tar.xz" "9df5ef301d6a4b361002aa52cce1165a87a89744055879bdbab31e7e86f1e846";
    deps = [ world glib libusb1 json-glib ]; linkDeps = pcPriv ++ [ gobject-introspection ];
    nativeTools = [ glib gobject-introspection ] ++ mesonTools;
    build = ''${giSh}
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Ddocs=false -Dintrospection=true -Dvapi=false -Dtests=false -Dumockdev=disabled -Dusb_ids=${world}/usr/share/hwdata/usb.ids"}
      ${chk ''"$out/bin/gusbcmd" show; echo "rc=$?"'' "^rc=0$"}
    '';
  };

  # libfprint 1.94.10 (LGPL-2.1-only): nixpkgs' libfprint with -Ddrivers=all (the virtual drivers fprintd's tests use, and
  # every USB driver: goodixmoc lists 27c6:6594), no udev rules or hwdb, no gtk-doc.  The check is libfprint's C test suite
  # (fpi-ssm, fpi-device, fp-context, fp-device, the hwdb listing) and the supported-devices list naming 27c6:6594 as goodixmoc's.
  # ./libfprint-1.94.10-wakeup-no-port-path.patch: libusb's illumos backend reports no parent device, so the wakeup/persist
  # sysfs path came out empty and its length underflowed: fprintd aborted at startup with any USB reader (lixi, 2026-12-02;
  # upstream issue #900).  Its /driver/configure_wakeup/no_parent test in fpi-device aborts without the fix.
  # ./libfprint-1.94.10-usb-reset-not-supported.patch: the same backend has no USB device reset, so libusb_reset_device()
  # returns LIBUSB_ERROR_NOT_SUPPORTED and goodixmoc's probe gave up, dropping lixi's 27c6:6594 (2026-12-02).  Drivers now
  # reset through fpi_usb_device_reset(), which treats NOT_SUPPORTED as success; its fpi-usb test fails without that case.
  # ./libfprint-1.94.10-goodixmoc-crc-read-return.patch: upstream 19719bf2.  goodixmoc's receive callback carried on after
  # "Package crc read failed" and failed its freed command machine again, so fprintd crashed during enrolment on lixi
  # (2026-12-03).  Its goodixmoc-receive test fails without the return.
  # ./libfprint-1.94.10-close-usb-on-failed-open.patch: upstream MR !691 (issue #905, unmerged).  A driver open that failed
  # left the GUsbDevice open, so after one bad read in goodixmoc's open every later Claim failed "Device 27c6:6594 is already
  # open" until fprintd restarted (lixi, 2026-12-04).  Its /goodixmoc/open/after_failed_open test fails without the close.
  libfprint = mkSrcPkg {
    pname = "libfprint"; version = "1.94.10";
    src = fetch "https://gitlab.freedesktop.org/libfprint/libfprint/-/archive/v1.94.10/libfprint-v1.94.10.tar.gz" "8d5b202e836f69076c90ead0a654b0ee275788922359ebc9d7706bb5cde7ca54";
    deps = [ world glib libgusb libusb1 json-glib graphics.pixman openssl cairo ]; linkDeps = pcPriv ++ [ gobject-introspection ];
    nativeTools = [ glib gobject-introspection cli.gnupatch ] ++ mesonTools;
    build = ''${giSh}
      patch -p1 < ${./libfprint-1.94.10-wakeup-no-port-path.patch}
      patch -p1 < ${./libfprint-1.94.10-usb-reset-not-supported.patch}
      patch -p1 < ${./libfprint-1.94.10-goodixmoc-crc-read-return.patch}
      patch -p1 < ${./libfprint-1.94.10-close-usb-on-failed-open.patch}
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild "-Ddrivers=all -Dudev_rules=disabled -Dudev_hwdb=disabled -Dgtk-examples=false -Ddoc=false -Dintrospection=true -Dinstalled-tests=false"}
      ${mesonTests "" "fpi-ssm fpi-device fpi-usb goodixmoc-receive fp-context fp-device udev-hwdb"}
      ${chk ''_b/tests/test-fpi-device -p /driver/configure_wakeup/no_parent'' "^ok [0-9]+ /driver/configure_wakeup/no_parent$"}
      ${chk ''_b/tests/test-fpi-usb -p /usb/device_reset/not_supported'' "^ok [0-9]+ /usb/device_reset/not_supported$"}
      ${chk ''_b/tests/test-goodixmoc-receive -p /goodixmoc/receive/package_too_long'' "^ok [0-9]+ /goodixmoc/receive/package_too_long$"}
      ${chk ''_b/tests/test-goodixmoc-receive -p /goodixmoc/open/after_failed_open'' "^ok [0-9]+ /goodixmoc/open/after_failed_open$"}
      ${chk ''_b/libfprint/fprint-list-supported-devices | grep -F "27c6:6594"'' "^27c6:6594 \\| Goodix MOC Fingerprint Sensor$"}
    '';
  };

  # fprintd 1.94.5 (GPL-2.0-or-later) with pam_fprintd: nixpkgs' fprintd without polkit (./fprintd-solnix.py, -Dpolkit=false
  # -Dauth_group=seat), on basu, no systemd unit, no man pages or gtk-doc.  sysconfdir is /etc (fprintd.conf ships in $out/etc
  # and the module lays /etc/fprintd.conf); prints live in /var/lib/fprint.  gettext is a build tool only (msgfmt): as a dep its
  # libintl.h would rename gettext() to libintl_gettext, and the link takes illumos libc's.  dbus is a tool only, too: as a dep
  # its dbus-1.pc points fprintd's interface and policy install dirs into dbus's own out (fprintd's meson defaults are $out's).  The check starts fprintd on a private system bus with
  # libfprint's virtual device and asks the manager for it.
  fprintd = mkSrcPkg {
    pname = "fprintd"; version = "1.94.5";
    src = fetch "https://gitlab.freedesktop.org/libfprint/fprintd/-/archive/v1.94.5/fprintd-v1.94.5.tar.gz" "a026ef34c31b25975275cc29a5e4eba2b54524769672095a5228098a08acd82c";
    deps = [ world glib libfprint basu ]; linkDeps = pcPriv ++ [ libgusb libusb1 json-glib graphics.pixman openssl cairo ];
    nativeTools = [ glib gettext cli.perl dbus ] ++ mesonTools;
    build = ''
      python3 ${./fprintd-solnix.py} "$PWD"
      "$BASH" ${../version-script-mapfile.sh} wrap
      ${mesonBuild ''--localstatedir=/var --sysconfdir=etc -Dpolkit=false -Dauth_group=seat -Dpam=true -Dlibsystemd=basu -Dsystemd=false -Dman=false -Dgtk_doc=false -Dpam_modules_dir="$out/lib/amd64/security" -Ddbus_service_dir="$out/share/dbus-1/system-services"''}
      grep -qxF "Exec=$out/libexec/fprintd" "$out/share/dbus-1/system-services/net.reactivated.Fprint.service" \
        || { echo "FATAL: fprintd service Exec" >&2; exit 1; }
      [ ! -e "$out/share/polkit-1" ] || { echo "FATAL: a polkit policy was installed" >&2; exit 1; }
      cat > "$W/bus.conf" <<BUS
<busconfig><type>system</type><listen>unix:path=$W/bus</listen><auth>EXTERNAL</auth>
<policy context="default"><allow user="*"/><allow own="*"/><allow send_destination="*" eavesdrop="true"/>
<allow receive_sender="*"/></policy></busconfig>
BUS
      export FP_VIRTUAL_DEVICE="$W/vdev" FP_DRIVERS_ALLOWLIST=virtual_device STATE_DIRECTORY="$W/state" DBUS_SYSTEM_BUS_ADDRESS="unix:path=$W/bus"
      mkdir "$W/state"
      ${chk ''dbus-daemon --config-file="$W/bus.conf" --nofork & B=$!; sleep 1; "$out/libexec/fprintd" -t & F=$!; sleep 3; timeout 20 gdbus call --system --dest net.reactivated.Fprint --object-path /net/reactivated/Fprint/Manager --method net.reactivated.Fprint.Manager.GetDefaultDevice 2>&1 | grep "^(objectpath"; kill $F $B'' "^\\(objectpath .?/net/reactivated/Fprint/Device/0.?,\\)$"}
    '';
  };
}
