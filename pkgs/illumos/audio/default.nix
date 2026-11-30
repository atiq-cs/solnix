# audio/ -- PipeWire on illumos (NixOS services.pipewire): the daemon, its SPA plugins, pipewire-pulse (the built-in Pulse protocol
# server) and the illumos OSS audio(4I) SPA backend (spa/plugins/oss, ./spa-oss: FreeBSD's out-of-tree pw-oss does the same over
# its OSS). Its own dir: no graphics/ (COSMIC fixups = ./.) or desktop/gtk/ derivation moves.
# Meson options: nixpkgs f4a03c0's pipewire/package.nix with its isLinux arms off (alsa, udev, logind, v4l2, avb, selinux, bluez5,
# libcamera) and the optional backends solnix has no library for yet off (gstreamer, ffmpeg, avahi/raop, roc, x11, vulkan, sndfile,
# libpulse's tunnel, webrtc, mysofa, opus, lv2, jack). The PipeWire version is the x86 queue job's (1.6.9), not nixpkgs' 1.6.11.
# Cameras (NixOS: v4l2 and udev on): given libudev (x86: libudev-solnix, which lists /dev/video<N> as video4linux),
# pipewire builds spa-v4l2 and its udev monitor, and WirePlumber's stock monitors/v4l2 makes a node per usbvc camera.
# spa-videoconvert comes with it (nixpkgs builds it by default): every video node, a camera's or a client's stream,
# runs in its video adapter.  Without FFmpeg it converts nothing and passes the negotiated format through.
# spa-v4l2 includes <linux/videodev2.h>; a compat header gives it Linux's __u32-style types, then <sys/videodev2.h>,
# which has the frame enumeration ioctls from kernel patch 0033 in the gate proto.
{ mkSrcPkg, world, hostTools, pkgconf, dbus, samurai, meson, python3, gnupatch, gtkTools, glib, lua5_4, pcPriv, gnum4, gettext
, libudev ? null, gst ? null }:
let
  mesonTools = [ meson samurai python3 pkgconf gnupatch gtkTools ] ++ hostTools;
  v4l2 = if libudev == null then "disabled" else "enabled";
  # pipewire's GStreamer elements (pipewiresrc/sink) and device provider, which Snapshot finds cameras with (NixOS: both on).
  # gst = { deps (gstreamer, -base and glib: RUNPATH); linkDeps (their .pc Requires.private) }, or null (aarch64: no
  # GStreamer, so its drv is unchanged).
  gstOpt = if gst == null then "disabled" else "enabled";
  gstCheck = if gst == null then "" else "\n" + ''
      [ -f "$out/lib/amd64/gstreamer-1.0/libgstpipewire.so" ] || { echo "FATAL: no libgstpipewire" >&2; exit 1; }'';
  # pipewiresrc stops when its consumer holds every pool buffer (upstream #5363): master's fixes, until a release has them
  gstPatch = if gst == null then "" else "\n" + ''
      patch -p1 < ${./patches/pipewire-1.6.9-gst-src-stall.patch}'';
  # spliced onto the end of an existing line, so the aarch64 (libudev == null) text is unchanged
  v4l2Compat = if libudev == null then "" else "\n" + ''
      # no /dev/inotify without the inotify driver: the v4l2 monitor then enumerates without watching permissions
      patch -p1 < ${./patches/pipewire-1.6.9-v4l2-no-inotify.patch}
      mkdir -p _compat/linux
      printf '%s\n' '#include <sys/types.h>' 'typedef uint8_t __u8; typedef uint16_t __u16; typedef uint32_t __u32;' \
        'typedef uint64_t __u64; typedef int32_t __s32; typedef int64_t __s64;' '#include <sys/videodev2.h>' \
        > _compat/linux/videodev2.h'';
  # c_args: absolute include dir (meson probes headers from its private dirs); aarch64's line is unchanged
  cArgs = if libudev == null then "'-Dc_args=-D__EXTENSIONS__ -D_XOPEN_SOURCE=700'"
    else "\"-Dc_args=-D__EXTENSIONS__ -D_XOPEN_SOURCE=700 -I$PWD/_compat\"";
  v4l2Check = if libudev == null then "" else "\n" + ''
      grep -q 'api.v4l2.enum.udev' "$out/lib/amd64/spa-0.2/v4l2/libspa-v4l2.so" \
        || { echo "FATAL: spa-v4l2 without its udev monitor" >&2; exit 1; }'';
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
    deps = [ world dbus ] ++ (if libudev == null then [ ] else [ libudev ]) ++ (if gst == null then [ ] else gst.deps);
    linkDeps = if gst == null then [ ] else gst.linkDeps; nativeTools = mesonTools;
    build = ''
      # memfd (tmpfile in /tmp), getpeerucred, getexecname, _lwp_self, BSWAP_*, alloca.h, no cpu affinity or d_type, the Linux-only
      # rlimits; the Linux-multicast network modules (netjack2-manager, rtp-source/-sap, vban-recv) are not built: ./patches/
      # _XOPEN_SOURCE=700: msghdr's msg_control (SCM_RIGHTS fd passing), POSIX getpw*_r; _GNU_SOURCE means nothing on illumos.
      patch -p1 < ${./patches/pipewire-1.6.9-illumos.patch}
      export PYTHONDONTWRITEBYTECODE=1${v4l2Compat}${gstPatch}
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        -Dsysconfdir=/etc -Dsession-managers='[]' -Ddocs=disabled -Dman=disabled -Dtests=disabled -Dexamples=disabled \
        -Dinstalled_tests=disabled -Dalsa=disabled -Dpipewire-alsa=disabled -Dudev=${v4l2} -Dlogind=disabled -Dlibsystemd=disabled \
        -Dsystemd-system-service=disabled -Dsystemd-user-service=disabled -Dselinux=disabled -Davb=disabled -Dv4l2=${v4l2} \
        -Dpipewire-v4l2=disabled -Dlibcamera=disabled -Dbluez5=disabled -Dlibffado=disabled -Droc=disabled -Davahi=disabled \
        -Draop=disabled -Dsnap=disabled -Dcompress-offload=disabled -Dvulkan=disabled -Dx11=disabled -Dx11-xfixes=disabled \
        -Dlibcanberra=disabled -Dgstreamer=${gstOpt} -Dgstreamer-device-provider=${gstOpt} -Dffmpeg=disabled -Dpw-cat-ffmpeg=disabled \
        -Decho-cancel-webrtc=disabled -Dlibmysofa=disabled -Donnxruntime=disabled -Dsdl2=disabled -Dlibpulse=disabled \
        -Djack=disabled -Dpipewire-jack=disabled -Dlv2=disabled -Dsndfile=disabled -Dopus=disabled -Dlibusb=disabled \
        -Dreadline=disabled -Dflatpak=disabled -Dgsettings=disabled -Dgsettings-pulse-schema=disabled -Debur128=disabled \
        -Dfftw=disabled -Drlimits-install=false -Dlegacy-rtkit=false -Dvideoconvert=${v4l2} -Dvideotestsrc=disabled \
        ${cArgs} '-Dc_link_args=-lsocket -lnsl'
      samu -C _b -k 0 -j''${NIX_BUILD_CORES}
      samu -C _b install
      ${chk ''"$out/bin/pipewire" --version'' "Compiled with libpipewire 1\\.6\\.9"}${v4l2Check}${gstCheck}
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

  # libsndfile 1.2.2 (LGPL-2.1+): libpulse's sound-file reader (its meson needs sndfile unconditionally). nixpkgs builds it with
  # flac/ogg/vorbis/opus/lame/mpg123; libpulse only links it, so here it is the plain WAV/AIFF/AU core: external codecs, MPEG, ALSA,
  # sqlite and the sndfile-* programs off.
  libsndfile = mkSrcPkg {
    pname = "libsndfile"; version = "1.2.2";
    src = { url = "https://github.com/libsndfile/libsndfile/releases/download/1.2.2/libsndfile-1.2.2.tar.xz";
            sha256 = "3799ca9924d3125038880367bf1468e53a1b7e3686a934f098b7e1d286cdb80e"; };
    deps = [ world ]; nativeTools = [ pkgconf python3 ] ++ hostTools;
    build = ''
      export PYTHONDONTWRITEBYTECODE=1
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-external-libs --disable-mpeg \
        --disable-alsa --disable-sqlite --disable-full-suite
      gmake -j''${NIX_BUILD_CORES}; gmake install
      cat > "$W/t.c" <<'TPROG'
#include <sndfile.h>
#include <stdio.h>
int main(void){char v[64]; sf_command(NULL, SFC_GET_LIB_VERSION, v, sizeof v); puts(v); return 0;}
TPROG
      "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" -lsndfile -Wl,-R,"$out/lib/amd64" -o "$W/t"
      ${chk ''"$W/t"'' "^libsndfile-1\\.2\\.2$"}
    '';
  };

  # libpulse 17.0 (LGPL-2.1+), nixpkgs' libpulseaudio (pulseaudio libOnly): the PulseAudio client library only, no daemon. Firefox's
  # cubeb pulse backend dlopen()s libpulse.so.0 and talks to pipewire-pulse (services.pipewire.pulse), as on NixOS. The client
  # tools (pactl, pacat/paplay) come with it, as nixpkgs' libpulseaudio. -version-script dropped: illumos ld takes -M mapfiles
  # (OI's 17-no-version-script.patch does the same). database=simple and the other off switches are nixpkgs' (orc, gsettings,
  # tcpwrap, x11, avahi, systemd, udev, asyncns, webrtc off for libOnly); glib and dbus stay on (nixpkgs: on everywhere but Darwin).
  libpulseaudio = mkSrcPkg {
    pname = "libpulseaudio"; version = "17.0";
    src = { url = "https://freedesktop.org/software/pulseaudio/releases/pulseaudio-17.0.tar.xz";
            sha256 = "053794d6671a3e397d849e478a80b82a63cb9d8ca296bd35b73317bb5ceb87b5"; };
    deps = [ world libsndfile glib dbus ]; linkDeps = pcPriv; nativeTools = mesonTools ++ [ gnum4 gettext ];
    build = ''
      # nixpkgs' add-option-for-installation-sysconfdir.patch: client.conf goes to $out/etc while the library still reads /etc/pulse
      patch -p1 < ${./patches/pulseaudio-17.0-sysconfdir-install.patch}
      sed -i "s@versioning_link_args = \['-Wl,-version-script=.*@versioning_link_args = []@" src/pulse/meson.build
      grep -q "versioning_link_args = \[\]$" src/pulse/meson.build || { echo "FATAL: version-script edit" >&2; exit 1; }
      export PYTHONDONTWRITEBYTECODE=1
      meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
        -Dsysconfdir=/etc -Dsysconfdir_install="$out/etc" -Dlocalstatedir=/var -Ddaemon=false -Dclient=true -Ddoxygen=false -Dman=false -Dtests=false \
        -Ddatabase=simple -Dalsa=disabled -Dasyncns=disabled -Davahi=disabled -Dbluez5=disabled -Dbluez5-gstreamer=disabled \
        -Dconsolekit=disabled -Delogind=disabled -Dfftw=disabled -Dgsettings=disabled -Dgstreamer=disabled -Dgtk=disabled \
        -Djack=disabled -Dlirc=disabled -Dopenssl=disabled -Dorc=disabled -Doss-output=disabled -Dsamplerate=disabled \
        -Dsoxr=disabled -Dspeex=disabled -Dsystemd=disabled -Dtcpwrap=disabled -Dudev=disabled -Dvalgrind=disabled \
        -Dx11=disabled -Dwebrtc-aec=disabled -Dbashcompletiondir=no -Dzshcompletiondir=no \
        '-Dc_args=-D__EXTENSIONS__ -D_XOPEN_SOURCE=700' '-Dc_link_args=-lsocket -lnsl'
      samu -C _b -k 0 -j''${NIX_BUILD_CORES}
      samu -C _b install
      ${chk ''"$out/bin/pactl" --version'' "^pactl 17\\.0"}
      ${chk ''elfdump -d "$out/lib/amd64/libpulse.so.0"'' "SONAME.*libpulse\\.so\\.0"}
    '';
  };
}
