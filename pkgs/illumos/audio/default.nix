# audio/ -- PipeWire on illumos (NixOS services.pipewire): the daemon, its SPA plugins, pipewire-pulse (the built-in Pulse protocol
# server) and the illumos OSS audio(4I) SPA backend (spa/plugins/oss, ./spa-oss: FreeBSD's out-of-tree pw-oss does the same over
# its OSS). Its own dir: no graphics/ (COSMIC fixups = ./.) or desktop/gtk/ derivation moves.
# Meson options: nixpkgs f4a03c0's pipewire/package.nix with its isLinux arms off (alsa, udev, logind, v4l2, avb, selinux, bluez5,
# libcamera) and the optional backends solnix has no library for yet off (gstreamer, ffmpeg, avahi/raop, roc, x11, vulkan, sndfile,
# libpulse's tunnel, webrtc, mysofa, opus, lv2, jack). The PipeWire version is the x86 queue job's (1.6.9), not nixpkgs' 1.6.11.
{ mkSrcPkg, world, hostTools, pkgconf, dbus, samurai, meson, python3, gnupatch, gtkTools }:
let
  mesonTools = [ meson samurai python3 pkgconf gnupatch gtkTools ] ++ hostTools;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
{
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
}
