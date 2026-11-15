# audio/ -- PipeWire on illumos (NixOS services.pipewire): the daemon, its SPA plugins, pipewire-pulse (the built-in Pulse protocol
# server) and the illumos OSS audio(4I) SPA backend (spa/plugins/oss, ./spa-oss: FreeBSD's out-of-tree pw-oss does the same over
# its OSS). Its own dir: no graphics/ (COSMIC fixups = ./.) or desktop/gtk/ derivation moves.
# Meson options: nixpkgs f4a03c0's pipewire/package.nix with its isLinux arms off (alsa, udev, logind, v4l2, avb, selinux, bluez5,
# libcamera) and the optional backends solnix has no library for yet off (gstreamer, ffmpeg, avahi/raop, roc, x11, vulkan, sndfile,
# libpulse's tunnel, webrtc, mysofa, opus, lv2, jack). The PipeWire version is the x86 queue job's (1.6.9), not nixpkgs' 1.6.11.
{ mkSrcPkg, world, hostTools, pkgconf, dbus, samurai, meson, python3, gnupatch, gtkTools, glib, lua5_4, pcPriv }:
let
  mesonTools = [ meson samurai python3 pkgconf gnupatch gtkTools ] ++ hostTools;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
rec {
  pipewire = mkSrcPkg {
    pname = "pipewire"; version = "1.6.9";
    src = { url = "https://gitlab.freedesktop.org/pipewire/pipewire/-/archive/1.6.9/pipewire-1.6.9.tar.gz";
            sha256 = "dbc3624cf71215c26a22fc98f6f71f7b8599f5f6b415eab4a5c90ca96c170c7c"; };
    deps = [ world dbus ]; nativeTools = mesonTools;
    build = ''
      # memfd (tmpfile in /tmp), getpeerucred, getexecname, _lwp_self, BSWAP_*, alloca.h, no cpu affinity or d_type, the Linux-only
      # rlimits; the Linux-multicast network modules (netjack2-manager, rtp-source/-sap, vban-recv) are not built: ./patches/
      # _XOPEN_SOURCE=700: msghdr's msg_control (SCM_RIGHTS fd passing), POSIX getpw*_r; _GNU_SOURCE means nothing on illumos.
      patch -p1 < ${./patches/pipewire-1.6.9-illumos.patch}
      export PYTHONDONTWRITEBYTECODE=1
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        -Dsysconfdir=/etc -Dsession-managers='[]' -Ddocs=disabled -Dman=disabled -Dtests=disabled -Dexamples=disabled \
        -Dinstalled_tests=disabled -Dalsa=disabled -Dpipewire-alsa=disabled -Dudev=disabled -Dlogind=disabled -Dlibsystemd=disabled \
        -Dsystemd-system-service=disabled -Dsystemd-user-service=disabled -Dselinux=disabled -Davb=disabled -Dv4l2=disabled \
        -Dpipewire-v4l2=disabled -Dlibcamera=disabled -Dbluez5=disabled -Dlibffado=disabled -Droc=disabled -Davahi=disabled \
        -Draop=disabled -Dsnap=disabled -Dcompress-offload=disabled -Dvulkan=disabled -Dx11=disabled -Dx11-xfixes=disabled \
        -Dlibcanberra=disabled -Dgstreamer=disabled -Dgstreamer-device-provider=disabled -Dffmpeg=disabled -Dpw-cat-ffmpeg=disabled \
        -Decho-cancel-webrtc=disabled -Dlibmysofa=disabled -Donnxruntime=disabled -Dsdl2=disabled -Dlibpulse=disabled \
        -Djack=disabled -Dpipewire-jack=disabled -Dlv2=disabled -Dsndfile=disabled -Dopus=disabled -Dlibusb=disabled \
        -Dreadline=disabled -Dflatpak=disabled -Dgsettings=disabled -Dgsettings-pulse-schema=disabled -Debur128=disabled \
        -Dfftw=disabled -Drlimits-install=false -Dlegacy-rtkit=false -Dvideoconvert=disabled -Dvideotestsrc=disabled \
        '-Dc_args=-D__EXTENSIONS__ -D_XOPEN_SOURCE=700' '-Dc_link_args=-lsocket -lnsl'
      samu -C _b -k 0 -j''${NIX_BUILD_CORES}
      samu -C _b install
      ${chk ''"$out/bin/pipewire" --version'' "Compiled with libpipewire 1\\.6\\.9"}
    '';
  };

  # WirePlumber 0.5.19 (MIT), the session manager NixOS runs with PipeWire (services.pipewire.wireplumber). nixpkgs' flags, with
  # systemd/elogind off (module-logind is sd-login) and lua5_4 (solnix's served Lua; nixpkgs takes lua5_5, which solnix lacks):
  # upstream's lua probe takes 5.5, 5.4 or 5.3.
  wireplumber = mkSrcPkg {
    pname = "wireplumber"; version = "0.5.19";
    src = { url = "https://gitlab.freedesktop.org/pipewire/wireplumber/-/archive/0.5.19/wireplumber-0.5.19.tar.gz";
            sha256 = "f9454eae3a5a6ca903c05ead2a7e47d7d3957fb0ffac3ebb11d92842603ae80f"; };
    deps = [ world pipewire glib lua5_4 dbus ]; linkDeps = pcPriv; nativeTools = mesonTools;
    build = ''
      # gettid() -> _lwp_self (the journal TID); monitors/oss.lua (the audio(4I) sink + source, PipeWire spa/plugins/oss) as
      # hardware.audio, in place of monitor.alsa (no ALSA/udev on illumos)
      patch -p1 < ${./patches/wireplumber-0.5.19-illumos.patch}
      export PYTHONDONTWRITEBYTECODE=1
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        -Dsysconfdir=/etc -Dsystem-lua=true -Dsystem-lua-version=5.4 -Delogind=disabled -Dsystemd=disabled \
        -Dsystemd-system-service=false -Dsystemd-user-service=false -Dintrospection=disabled -Ddoc=disabled -Dtests=false \
        -Ddbus-tests=false '-Dc_args=-D__EXTENSIONS__ -D_XOPEN_SOURCE=700' '-Dc_link_args=-lsocket -lnsl'
      samu -C _b -k 0 -j''${NIX_BUILD_CORES}
      samu -C _b install
      ${chk ''"$out/bin/wireplumber" --version'' "Compiled with libwireplumber 0\\.5\\.19"}
    '';
  };
}
