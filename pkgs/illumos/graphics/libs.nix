# graphics/libs.nix -- the C libraries under the Wayland/Mesa stack, from source.
# wl124: libwayland 1.24.0 + wayland-protocols 1.49 (x86, wave11); false keeps 1.23.1 + 1.38 (aarch64, until its rebuild).
{ mkSrcPkg, tools, pkgconf, zlib, world, perl ? null, hostTools ? [ ], gnupatch ? null, python3 ? null, wl124 ? false }:
let m = tools.mesonBuild; pc = "export PATH=${pkgconf}/bin:$PATH";
  # The device patch's major()/minor() fix, checked against the patched xf86drm.c (./libdrm-devnum-test.c): the
  # test must pass with the patch's lines and fail without them (the negative control).
  devnumCheck = ''
    sed -n '/^#undef major$/,/^#define makedev(a, b)/p' xf86drm.c > devnum.h
    [ "$(grep -c . devnum.h)" = 6 ] || { echo "FATAL: the device patch's major/minor block is not in xf86drm.c" >&2; exit 1; }
    $CC -D__EXTENSIONS__ -I. -o devnum-test ${./libdrm-devnum-test.c} && ./devnum-test \
      || { echo "FATAL: libdrm-devnum-test: a solnix DRM minor does not decode" >&2; exit 1; }
    $CC -D__EXTENSIONS__ -DDEVNUM_NEG -o devnum-neg ${./libdrm-devnum-test.c} && ./devnum-neg \
      || { echo "FATAL: libdrm-devnum-test's negative control passed: the test cannot see the bug" >&2; exit 1; }
    rm -f devnum.h devnum-test devnum-neg
  '';
  # patch is on /usr/gnu/bin on the OI bhost (gnupatch==null -> no-op); a solnix host has no /usr/gnu, so put the store patch on PATH.
  pp = if gnupatch == null then "" else "export PATH=${gnupatch}/bin:$PATH";
  # python3: dbus's test/data/copy_data_for_tests.py runs via /usr/bin/env python3 at BUILD time. OI bhost: /usr/bin/python3.14; solnix host: the store python3.
  py = if python3 == null then "mkdir -p \"$TMPDIR/py\" && ln -sf /usr/bin/python3.14 \"$TMPDIR/py/python3\" && export PATH=\"$TMPDIR/py:$PATH\"" else "mkdir -p \"$TMPDIR/py\" && ln -sf ${python3}/bin/python3 \"$TMPDIR/py/python3\" && export PATH=\"$TMPDIR/py:$PATH\"";
in
rec {
  expat = mkSrcPkg {
    pname = "expat"; version = "2.10.0";   # 11 High in 2.6.4; 2.10.0 (2026-11-02) is the first with CVE-2026-115506
    src = { url = "https://github.com/libexpat/libexpat/releases/download/R_2_10_0/expat-2.10.0.tar.xz";
            sha256 = "c624ba2998fc65df1163a49641ff3f9ab73138b11641d92c86bee0fb01b1bc7f"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static \
        --without-docbook --without-examples --without-tests
      gmake -j8 && gmake install
    '';
  };

  libffi = mkSrcPkg {
    pname = "libffi"; version = "3.4.6";
    src = { url = "https://github.com/libffi/libffi/releases/download/v3.4.6/libffi-3.4.6.tar.gz";
            sha256 = "b0dea9df23c863a7a50e825440f3ebffabd65df1497108e5d437747843895a4e"; };
    # make_sunver.pl (the libffi.map-sun version script) is perl: the OI build host had /usr/bin/perl, a solnix host has none (wave4, on a build host)
    nativeTools = if perl == null then [ ] else [ perl ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static \
        --disable-docs --disable-multi-os-directory
      gmake -j8 && gmake install
    '';
  };

  # libwayland-{client,server,egl,cursor} + wayland-scanner. One illumos patch:
  # wl_os_socket_peercred via getpeerucred(3C) (wayland #errors otherwise).
  # epoll/signalfd/timerfd are native on illumos, so no epoll-shim.
  wayland = let v = if wl124 then "1.24.0" else "1.23.1"; in mkSrcPkg {
    pname = "wayland"; version = v;
    src = { url = "https://gitlab.freedesktop.org/wayland/wayland/-/releases/${v}/downloads/wayland-${v}.tar.xz";
            sha256 = if wl124 then "82892487a01ad67b334eca83b54317a7c86a03a89cfadacfef5211f11a5d0536"
                     else "864fb2a8399e2d0ec39d56e9d9b753c093775beadc6022ce81f441929a81e5ed"; };
    deps = [ expat libffi ];
    build = ''
      ${pp}
      patch -p1 < ${./patches/wayland-1.23.1-illumos-peercred.patch}
      ${pc}
      ${m "-Ddocumentation=false -Dtests=false -Ddtd_validation=false -Dc_args=-D__EXTENSIONS__ '-Dc_link_args=-lsocket -lnsl'"}
    '';
  };

  wayland-protocols = let v = if wl124 then "1.49" else "1.38"; in mkSrcPkg {
    pname = "wayland-protocols"; version = v;
    src = { url = "https://gitlab.freedesktop.org/wayland/wayland-protocols/-/releases/${v}/downloads/wayland-protocols-${v}.tar.xz";
            sha256 = if wl124 then "ec4c8f74942d6dff7ace8b4ce4764f0ef9ff618a935d974ea77edee2ad240b14"
                     else "ff17292c05159d2b20ce6cacfe42d7e31a28198fa1429a769b03af7c38581dbe"; };
    deps = [ wayland ];
    build = ''
      ${pc}
      ${m "-Dtests=false"}
    '';
  };

  # The reference D-Bus daemon + libdbus-1 (NixOS pkgs.dbus): the session bus cosmic-session
  # and every COSMIC app talk on (start-cosmic runs dbus-run-session). Prefix-relative config
  # (session.conf in $out/share/dbus-1), so a session bus needs nothing in /etc. No systemd,
  # no X11 autolaunch; poll, not epoll (NixOS enables epoll on Linux only). -lsocket: meson's
  # has_function(socket) passes, but tools/ links with -z defs and no network_libs.
  dbus = mkSrcPkg {
    pname = "dbus"; version = "1.16.2";
    src = { url = "https://dbus.freedesktop.org/releases/dbus/dbus-1.16.2.tar.xz";
            sha256 = "0ba2a1a4b16afe7bceb2c07e9ce99a8c2c3508e5dec290dbb643384bd6beb7e2"; };
    deps = [ expat world ];   # world: libbsm (ADT audit, the Solaris arm) for the launch helper
    build = ''
      # meson calls illumos "sunos"; dbus's Solaris arms test for "solaris" (meson.build:174
      # -D_XOPEN_SOURCE=500 for SCM_RIGHTS fd passing; :535 console owner file; :1382 summary). Same OS family.
      grep -c "host_os.contains('solaris')" meson.build | grep -qx 3 || { echo "FATAL: dbus solaris anchors" >&2; exit 1; }
      sed -i "s/host_os.contains('solaris')/(host_os.contains('solaris') or host_os == 'sunos')/" meson.build
      # ...and upstream writes ' -D_XOPEN_SOURCE=500' with a leading space, so
      # cc.get_supported_arguments() drops it (msghdr then has no msg_control: measured).
      grep -q "' -D_XOPEN_SOURCE=500'" meson.build || { echo "FATAL: dbus XOPEN anchor" >&2; exit 1; }
      sed -i "s/' -D_XOPEN_SOURCE=500'/'-D_XOPEN_SOURCE=500'/" meson.build
      # --localstatedir=/var, as NixOS: the system bus address, its pid file and the machine-id path compiled into
      # libdbus are /var/run/dbus/system_bus_socket, /var/run/dbus/pid and /var/lib/dbus/machine-id, where
      # modules/config/dbus.nix runs the bus (under the default prefix-relative var, every libdbus client missed it).
      # runtime_dir is /var/run, not NixOS's /run: /run is per boot environment here.  Like NixOS's
      # meson-install-dirs.patch, install neither /var/run/dbus nor /var/lib/dbus: they are the running system's.
      grep -qx "        runstatedir / 'dbus'," bus/meson.build \
        && grep -qx "    get_option('localstatedir') / 'lib' / 'dbus'," tools/meson.build \
        || { echo "FATAL: dbus install_emptydirs anchors" >&2; exit 1; }
      sed -i "/^        runstatedir \/ 'dbus',\$/d" bus/meson.build
      sed -i "/^    get_option('localstatedir') \/ 'lib' \/ 'dbus',\$/d" tools/meson.build
      ${py}   # test/data/copy_data_for_tests.py: /usr/bin/env python3
      ${pc}
      ${m "--localstatedir=/var -Druntime_dir=/var/run -Dsystemd=disabled -Dx11_autolaunch=disabled -Dselinux=disabled -Dapparmor=disabled -Dlibaudit=disabled -Depoll=disabled -Dinotify=disabled -Dkqueue=disabled -Dlaunchd=disabled -Ddoxygen_docs=disabled -Dducktype_docs=disabled -Dxml_docs=disabled -Dqt_help=disabled -Dmodular_tests=disabled -Dsession_socket_dir=/tmp '-Dc_link_args=-lsocket -lnsl'"}
      grep -qx 'system_bus_default_address=unix:path=/var/run/dbus/system_bus_socket' "$out/lib/amd64/pkgconfig/dbus-1.pc" \
        || { echo "FATAL: dbus system bus address is not /var/run/dbus/system_bus_socket" >&2; exit 1; }
      # run check: dbus-run-session (what start-cosmic uses) starts a bus that answers ListNames.
      # dbus-run-session execs "dbus-daemon" by bare name, so the just-built daemon must be on PATH
      # (on the OI host a /usr/bin/dbus-daemon satisfied this; a clean solnix host has none -- test the built one).
      export PATH="$out/bin:$PATH"
      "$out/bin/dbus-run-session" -- "$out/bin/dbus-send" --session --print-reply --dest=org.freedesktop.DBus \
        /org/freedesktop/DBus org.freedesktop.DBus.ListNames | grep -q '"org.freedesktop.DBus"' \
        || { echo "FATAL: session bus did not answer ListNames" >&2; exit 1; }
    '';
  };

  # libdrm core only (no vendor sublibs: iris/anv talk i915 ioctls directly).
  # The patch forces the Linux _IOC encoding the i915 port decodes
  # (src/drm-port/i915/i915_drmioc.h) and installs the shim beside drm.h.
  libdrm = mkSrcPkg {
    pname = "libdrm"; version = "2.4.120";
    src = { url = "https://dri.freedesktop.org/libdrm/libdrm-2.4.120.tar.xz";
            sha256 = "3bf55363f76c7250946441ab51d3a6cc0ae518055c0ff017324ab76cdefb327a"; };
    build = ''
      ${pp}
      patch -p1 < ${./patches/libdrm-2.4.120-illumos-ioctl.patch}
      # drmGetDevice2 & co. on illumos (no DRM major 226, clone minors): Mesa's loader needs it.
      patch -p1 < ${./patches/libdrm-2.4.120-illumos-device.patch}
      # PCI info through the caller's fd (seatd passes card0; /dev/dri stays 0600 root)
      patch -p1 < ${./patches/libdrm-2.4.120-illumos-fd-pciinfo.patch}
      ${devnumCheck}
      ${pc}
      ${m "-Dintel=disabled -Dradeon=disabled -Damdgpu=disabled -Dnouveau=disabled -Dvmwgfx=disabled -Dfreedreno=disabled -Dvc4=disabled -Detnaviv=disabled -Dcairo-tests=disabled -Dman-pages=disabled -Dvalgrind=disabled -Dtests=false -Dudev=false -Dc_args=-D__EXTENSIONS__"}
    '';
  };
}
