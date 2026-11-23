# media/ -- the audio and video stack (med1, 2026-11-22): orc, FFmpeg and GStreamer 1.26 (core, -base, -good, -bad and gst-libav),
# the libraries cosmic-player plays through. A new dir, so no served drv moves: graphics/ is every COSMIC app's fixups input, and
# cli/, desktop/gtk/, apps/ and audio/ are other lanes' files. x86 only. Store-only builds (mk-src-pkg nativeTools), each with an
# in-build check that runs it on real input.
#
# Versions and features are nixpkgs 26.05's (ffmpeg = ffmpeg_8 "small", gst_all_1 1.26.11, orc 0.4.41) minus what solnix lacks or
# what is Linux-only. Licences: FFmpeg is built LGPL-2.1-or-later (no --enable-gpl, no --enable-version3), so nothing here links a
# GPL codec (x264/x265/xvid/vidstab are GPL-only in FFmpeg, and gmp/opencore-amr/vo-amrwbenc need version3); nixpkgs' default is
# GPL. gst-plugins-bad is built with its gpl option off (upstream's default; nixpkgs turns it on for faad/mpeg2enc/x265).
{ base, world, graphics, cli, gtk, apps, audio, web, solnix-sandbox }:
let
  inherit (base) mkSrcPkg hostTools pkgconf zlib gettext libxml2 openssl;
  inherit (base.nixChain) xz bzip2 zstd;
  inherit (graphics) wayland wayland-protocols libdrm mesa libffi expat dbus;
  inherit (gtk) glib pcre2 libpng libjpeg-turbo freetype fontconfig fribidi harfbuzz cairo pango gdk-pixbuf gobject-introspection;
  fetch = url: sha256: { inherit url sha256; };
  gst = n: sha256: fetch "https://gstreamer.freedesktop.org/src/${n}/${n}-1.26.11.tar.xz" sha256;
  # a patch file, fetched once by Nix (a builtin:fetchurl FOD), by sha256
  fetchPatch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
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
  # GObject introspection, as desktop/gtk and apps/ build glib, pango and gtk4: the GIRs of every dep on XDG_DATA_DIRS
  giSh = ''export XDG_DATA_DIRS="$(for d in $depsArg $linkDepsArg; do printf '%s/share:' "$d"; done)"'';
  # .pc Requires.private chains (glib -> pcre2/libffi, freetype -> png/bz2/brotli): link-time lookups only
  pcPriv = [ pcre2 libffi zlib libpng libjpeg-turbo bzip2 base.nixChain.brotli expat graphics.pixman ];
  # gst-launch/gst-inspect over this build's plugins only: GST_PLUGIN_SYSTEM_PATH_1_0 is the deps' plugin dirs and ours, the
  # registry is a file in the build dir, and GST_PLUGIN_SCANNER is core's (an installed one, by store path).
  gstEnv = core: ''
    export GST_REGISTRY_1_0="$W/registry.bin" GST_PLUGIN_SCANNER_1_0=${core}/libexec/gstreamer-1.0/gst-plugin-scanner
    export GST_PLUGIN_SYSTEM_PATH_1_0="$(for d in $out $depsArg; do [ -d "$d/lib/amd64/gstreamer-1.0" ] && printf '%s/lib/amd64/gstreamer-1.0:' "$d"; done)"
  '';
  # the plugins a build must have produced (gst-inspect-1.0 lists each by name)
  hasPlugins = core: ps: builtins.concatStringsSep "\n" (map (p:
    ''${core}/bin/gst-inspect-1.0 ${p} > /dev/null 2>&1 || { echo "FATAL: gst-inspect-1.0 has no ${p}" >&2; exit 1; }'') ps);
in
rec {
  # orc (BSD-2-Clause, BSD-3-Clause): the Oil Runtime Compiler, the SIMD JIT GStreamer's audio and video converters run their inner
  # loops through (nixpkgs' flags: no gtk-doc, examples or benchmarks). The check runs orc's exec_opcodes_sys (every opcode, JIT against the C backup).
  orc = mkSrcPkg {
    pname = "orc"; version = "0.4.41";
    src = fetch "https://gstreamer.freedesktop.org/src/orc/orc-0.4.41.tar.xz" "cb1bfd4f655289cd39bc04642d597be9de5427623f0861c1fc19c08d98467fa2";
    deps = [ world ]; nativeTools = mesonTools;
    build = ''
      ${mesonBuild "-Dgtk_doc=disabled -Dexamples=disabled -Dbenchmarks=disabled -Dtests=enabled"}
      # exec_opcodes_sys runs every opcode through the SSE JIT and the C backup and compares them
      ${chk ''ORC_TARGET=sse _b/testsuite/exec_opcodes_sys 2>&1; echo; echo rc=$?'' "tests passed, 100\\.0+%"}
      ${chk ''"$out/bin/orcc" --version'' "^Orc Compiler 0\\.4\\.41"}
    '';
  };

  # FFmpeg 8.1.3 (LGPL-2.1-or-later): nixpkgs' `ffmpeg` (ffmpeg_8, variant "small") with what solnix lacks or what is Linux-only
  # left out, and built LGPL (see the header). In: dav1d, libvpx, opus, vorbis, lame, theora, soxr, svt-av1 (encode), zimg, libass
  # (+ freetype, fontconfig, fribidi, harfbuzz), webp, openjpeg, srt, libssh, libxml2, openssl (https), lzma, bzlib, zlib,
  # iconv. Out, and why: the OSS in/out devices (ffmpeg's needs OSS3's audio_buf_info, which illumos' OSS4 audio_oss.h lacks;
  # playback goes through GStreamer's oss4sink/pulsesink and PipeWire), aom, bluray, gnutls (openssl instead: ffmpeg refuses
  # both), gmp/opencore-amr (version3), speex, rist, openmpt, sdl2 (so no ffplay), vulkan (no illumos ICD), opencl, vaapi/vdpau
  # (no driver), drm (kmsgrab is Linux), the NVIDIA/AMD encoders (Linux), alsa/pulse/v4l2/xcb, x264/x265/xvid/vidstab (GPL),
  # and liboapv (the APV encoder): FFmpeg 8.1 is written against openapv 0.2 (nixpkgs pins 0.2.1.3), and main's openapv is
  # 1.1.3.0, whose oapvm_create() takes two arguments.
  # Outputs as nixpkgs: bin (ffmpeg, ffprobe), lib, dev, data; here bin, lib, dev and data stay in $out (mk-src-pkg's out/debug
  # split), which is what the consumers link. illumos: configure's sunos branch makes the version script a mapfile through
  # make_sunver.pl (elfdump from the world), -mimpure-text for the x86 asm; config.h is scrubbed of the configure line (nixpkgs'
  # remove-references-to). The check decodes a VP9 + Opus WebM that ffmpeg itself encoded from its test sources, and hashes the
  # decoded frames, so encode, mux, demux and decode all run.
  ffmpeg = mkSrcPkg {
    pname = "ffmpeg"; version = "8.1.3";
    src = fetch "https://ffmpeg.org/releases/ffmpeg-8.1.3.tar.xz" "7138d28c96d9d3e3af4ee3d8cad72741f8ffb40da90c1112235dea3ecd3178a3";
    deps = with cli; [ world dav1d libvpx libopus libvorbis libogg lame libtheora soxr svt-av1 zimg libass libwebp openjpeg
      srt libssh ] ++ [ libxml2 openssl xz bzip2 zlib freetype fontconfig fribidi harfbuzz ];
    linkDeps = pcPriv ++ [ glib cli.libtiff cli.lcms2 ];
    nativeTools = [ gtk.nasm cli.perl pkgconf base.diffutils cli.gnupatch gtk.gtkTools ] ++ hostTools;
    build = ''
      # nixpkgs' patch for ffmpeg >= 7.1.1: av_stream_get_first_dts() for Chromium / Qt WebEngine
      patch -p1 < ${fetchPatch "https://gitlab.archlinux.org/archlinux/packaging/packages/ffmpeg/-/raw/a02c1a15706ea832c0d52a4d66be8fb29499801a/add-av_stream_get_first_dts-for-chromium.patch" "57e26caced5a1382cb639235f9555fc50e45e7bf8333f7c9ae3d49b3241d3f77"}
      "$BASH" ./configure --prefix="$out" --libdir="$out/lib/amd64" --shlibdir="$out/lib/amd64" --incdir="$out/include" \
        --datadir="$out/share/ffmpeg" --target-os=sunos --arch=x86_64 --cc=gcc --cxx=g++ --pkg-config=pkg-config \
        --disable-gpl --disable-version3 --disable-nonfree --enable-shared --disable-static --enable-pic --disable-debug \
        --disable-stripping --enable-optimizations --enable-runtime-cpudetect --enable-hardcoded-tables --enable-safe-bitstream-reader \
        --enable-pthreads --enable-network --enable-pixelutils --enable-swscale-alpha --disable-doc --disable-htmlpages \
        --disable-manpages --disable-podpages --disable-txtpages --enable-ffmpeg --enable-ffprobe --disable-ffplay \
        --disable-autodetect --enable-iconv --enable-zlib --enable-bzlib --enable-lzma --enable-openssl --enable-libxml2 \
        --enable-libdav1d --enable-libvpx --enable-libopus --enable-libvorbis --enable-libmp3lame --enable-libtheora --enable-libsoxr \
        --enable-libsvtav1 --enable-libzimg --enable-libass --enable-libfreetype --enable-libfontconfig --enable-libfribidi \
        --enable-libharfbuzz --enable-libwebp --enable-libopenjpeg --enable-libsrt --enable-libssh \
        --disable-sdl2 --disable-vulkan --disable-opencl --disable-vaapi --disable-vdpau \
        --disable-libdrm --disable-ffnvcodec --disable-amf --disable-xlib --disable-libxcb >&2 \
        || { tail -40 ffbuild/config.log >&2; exit 1; }
      # config.log lists the configure environment, bash's compiled-in BASH_LOADABLES_PATH (/usr/local/lib/bash...) among it,
      # which host-path-scan.sh reads as a configured host path; it is not installed, and nothing else reads it
      rm ffbuild/config.log
      grep -q '^#define CONFIG_GPL 0$' config.h && grep -q '^#define CONFIG_VERSION3 0$' config.h \
        || { echo "FATAL: ffmpeg is not LGPL-2.1" >&2; exit 1; }
      for c in LIBDAV1D LIBVPX LIBOPUS LIBVORBIS LIBMP3LAME LIBTHEORA LIBSOXR LIBSVTAV1 LIBZIMG LIBASS LIBWEBP LIBOPENJPEG OPENSSL \
               LIBXML2 LZMA; do
        grep -q "^#define CONFIG_$c 1$" config.h || { echo "FATAL: ffmpeg built without $c" >&2; exit 1; }
      done
      # FFMPEG_CONFIGURATION records the configure line (every dep's store path): nixpkgs strips its own outputs' paths;
      # here the whole line goes, since every one of them would be a runtime reference of libavutil
      sed -i 's|^#define FFMPEG_CONFIGURATION .*|#define FFMPEG_CONFIGURATION "solnix"|' config.h
      gmake -j''${NIX_BUILD_CORES:-8} V=1 >&2; gmake install >&2
      # encode 2 s of testsrc2 + a 440 Hz sine to VP9 + Opus WebM, then decode it back to raw frames and hash them
      T="$W/ff"; mkdir -p "$T"
      "$out/bin/ffmpeg" -nostdin -v error -f lavfi -i testsrc2=size=320x240:rate=25:duration=2 -f lavfi -i sine=f=440:d=2 \
        -c:v libvpx-vp9 -b:v 300k -deadline realtime -cpu-used 8 -c:a libopus -b:a 64k "$T/t.webm" >&2
      ${chk ''"$out/bin/ffprobe" -v error -show_entries stream=codec_name -of csv=p=0 "$T/t.webm" | tr '\n' ' ' '' "^vp9 opus $"}
      ${chk ''"$out/bin/ffmpeg" -nostdin -v error -c:v libdav1d -h decoder=libdav1d | head -1'' "libdav1d"}
      ${chk ''"$out/bin/ffmpeg" -nostdin -v error -i "$T/t.webm" -map 0:v -f framemd5 - | grep -c "^0,"'' "^50$"}
      ${chk ''"$out/bin/ffmpeg" -nostdin -v error -i "$T/t.webm" -map 0:a -f s16le - | wc -c'' "^[1-9][0-9]{4,}$"}
    '';
  };

  # ---- GStreamer 1.26.11 (LGPL-2.1-or-later), nixpkgs' gst_all_1 ---------------------------------------------------------------
  # Core: the library, the tools (gst-launch-1.0, gst-inspect-1.0) and the plugin scanner, with introspection (nixpkgs' flags: no
  # examples, no glib debug checks, no ptp-helper: it needs rust). No libdw (elfutils is Linux) and, unlike nixpkgs, no libunwind
  # (GST_DEBUG backtraces only): main's cli libunwind pins a GitHub archive whose bytes GitHub has since regenerated (sha256
  # mismatch, 2026-11-22), so it does not build; turn it on when that recipe is re-pinned.
  # nixpkgs wraps each tool to add every profile's lib/gstreamer-1.0 to GST_PLUGIN_SYSTEM_PATH_1_0; on solnix the session sets
  # that variable instead (shortcut: no wrapper, upgrade to one when a system without the module needs the tools). The check runs
  # a pipeline through core's own elements and confirms the scanner registers them.
  gstreamer = mkSrcPkg {
    pname = "gstreamer"; version = "1.26.11";
    src = gst "gstreamer" "2e0bd192d0438ea606a6f76a95c8e16542167656ffec2c2bc3aaf6ee0837fbf6";
    deps = [ world glib ]; linkDeps = [ pcre2 libffi zlib xz gobject-introspection ];
    nativeTools = [ glib gettext cli.bison cli.flex gobject-introspection ] ++ mesonTools;
    build = ''${giSh}
      export CHARSET=UTF-8
      ${mesonBuild "--libexecdir=libexec -Dglib_debug=disabled -Ddbghelp=disabled -Dexamples=disabled -Dptp-helper=disabled -Dintrospection=enabled -Ddoc=disabled -Dlibunwind=disabled -Dlibdw=disabled -Dbash-completion=disabled -Dtests=disabled -Dbenchmarks=disabled"}
      ${gstEnv "$out"}
      ${hasPlugins "$out" [ "fakesrc" "identity" "queue" "filesink" "capsfilter" ]}
      ${chk ''"$out/bin/gst-launch-1.0" -q fakesrc num-buffers=16 sizetype=2 sizemax=4096 ! identity ! queue ! fakesink sync=false && echo pipeline-ok'' "^pipeline-ok$"}
      ${chk ''"$out/bin/gst-inspect-1.0" --version'' "GStreamer 1\\.26\\.11"}
    '';
  };

  # -base: the always-needed plugins (playbin, decodebin, videoconvertscale, audioconvert/-resample, videotestsrc, audiotestsrc,
  # app, typefind, tcp...), the gst-libs (video, audio, pbutils, tag, app, allocators, gl) and the ogg, opus, theora, vorbis and
  # pango plugins, as nixpkgs. GL: the EGL platform with the Wayland and surfaceless winsyses on Mesa's EGL/GLESv2 (gles2 only:
  # solnix Mesa ships no desktop libGL); no x11/xvideo/xshm/xi (nixpkgs without enableX11), no alsa, cdparanoia, libvisual or
  # tremor. OI's two patches: -lsocket -lnsl for the tcp plugin and libgstrtsp (OI 1.28's meson patch applies to 1.26), and
  # <sys/types.h> before <netinet/tcp.h>. The check transcodes a test pattern to Theora + Vorbis Ogg and back.
  gst-plugins-base = mkSrcPkg {
    pname = "gst-plugins-base"; version = "1.26.11";
    src = gst "gst-plugins-base" "fc50f885d41f5d0407ce0876ec7235d9e7b82d48db2f4bc72c5f244a4ac79263";
    deps = [ world gstreamer glib orc cli.libogg cli.libopus cli.libtheora cli.libvorbis apps.graphene pango cairo libpng libjpeg-turbo
      libdrm mesa wayland harfbuzz fribidi fontconfig freetype ];
    linkDeps = pcPriv ++ [ wayland-protocols gobject-introspection xz ];
    nativeTools = [ glib gettext orc wayland gobject-introspection cli.gnupatch ] ++ mesonTools;
    build = ''${giSh}
      export CHARSET=UTF-8
      patch -p1 < ${fetchPatch "https://raw.githubusercontent.com/OpenIndiana/oi-userland/1fba7752c910ac8cd5ccc993c4607ff6a956c61a/components/multimedia/gst-plugins-base/patches/01-meson.build-socket.patch" "65370f41f32a7bb58491b5f3823ad0fe697a512bf3bc12921a4aba0a13965744"}
      patch -p1 < ${fetchPatch "https://raw.githubusercontent.com/OpenIndiana/oi-userland/1fba7752c910ac8cd5ccc993c4607ff6a956c61a/components/multimedia/gst-plugins-base/patches/02-uint_t.patch" "923fa6381fbfcc2c8f71dfdb5aad7c8e7260b2cbca982bf0864e98542526ec05"}
      ${mesonBuild "--libexecdir=libexec -Dglib_debug=disabled -Dexamples=disabled -Dtests=disabled -Ddoc=disabled -Dintrospection=enabled -Dnls=enabled -Dorc=enabled -Dgl=enabled -Dgl_api=gles2 -Dgl_platform=egl -Dgl_winsys=wayland,egl,surfaceless -Dgl-graphene=enabled -Dgl-png=enabled -Dgl-jpeg=enabled -Dx11=disabled -Dxi=disabled -Dxshm=disabled -Dxvideo=disabled -Dalsa=disabled -Dcdparanoia=disabled -Dlibvisual=disabled -Dtremor=disabled -Diso-codes=disabled -Dogg=enabled -Dopus=enabled -Dtheora=enabled -Dvorbis=enabled -Dpango=enabled -Ddrm=enabled"}
      ${gstEnv gstreamer}
      ${hasPlugins gstreamer [ "playbin" "decodebin" "uridecodebin3" "videoconvert" "videoscale" "audioconvert" "audioresample"
        "videotestsrc" "audiotestsrc" "appsink" "appsrc" "typefind" "oggmux" "oggdemux" "theoraenc" "theoradec" "vorbisenc"
        "vorbisdec" "opusenc" "opusdec" "textoverlay" "glimagesink" "gldownload" "tcpserversink" ]}
      T="$W/gb"; mkdir -p "$T"
      ${gstreamer}/bin/gst-launch-1.0 -q videotestsrc num-buffers=30 ! video/x-raw,width=160,height=120 ! theoraenc ! oggmux name=m \
        ! filesink location="$T/t.ogg" audiotestsrc num-buffers=20 ! vorbisenc ! m. >&2
      ${chk ''${gstreamer}/bin/gst-launch-1.0 -q filesrc location="$T/t.ogg" ! decodebin ! videoconvert ! video/x-raw,format=I420 ! fakesink signal-handoffs=false sync=false && echo decode-ok'' "^decode-ok$"}
    '';
  };

  # -good: nixpkgs' set on what solnix has: vpx, lame, mpg123, taglib, png, jpeg, cairo, gdk-pixbuf, bz2, matroska, isomp4,
  # audiofx (scaletempo, which cosmic-player inserts), rtp, rtsp, udp, flv, wavparse, autodetect..., plus the OSS and OSSv4
  # sinks (illumos audio(4I) is OSS; OI enables both) and pulsesink (pipewire-pulse speaks it; nixpkgs has it on Linux only).
  # soup (souphttpsrc: http and https playback) dlopens libsoup 3 by its store path, as nixpkgs' souploader.diff does; https
  # also needs glib-networking on GIO_EXTRA_MODULES at run time. Off: adaptivedemux2 (DASH/HLS), speex, flac, wavpack,
  # dv, shout2, twolame, caca, aalib, amr (version3), jack, gtk3/qt (no toolkit sinks), v4l2/dv1394/ximagesrc (Linux, X11).
  # nixpkgs' three GStreamer-SA-2026 fixes (wavparse x2, matroska) apply. The check transcodes a test pattern + tone to VP9 +
  # Vorbis in Matroska and back.
  gst-plugins-good = mkSrcPkg {
    pname = "gst-plugins-good"; version = "1.26.11";
    src = gst "gst-plugins-good" "001deb0876d5d743cd3448abf74a27adec3fd850012fcb1b00994861bd6c1145";
    deps = [ world gstreamer gst-plugins-base glib orc cli.libvpx cli.lame cli.libmpg123 cli.taglib libpng libjpeg-turbo cairo
      gdk-pixbuf bzip2 zlib audio.libpulseaudio cli.libvorbis cli.libogg libdrm mesa wayland openssl web.libsoup_3 ];
    linkDeps = pcPriv ++ [ wayland-protocols xz pango harfbuzz fribidi fontconfig freetype ];
    nativeTools = [ glib gettext orc gtk.nasm cli.gnupatch ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      for c in ${fetchPatch "https://gitlab.freedesktop.org/gstreamer/gstreamer/-/commit/35a905a92f4cfc85941c6c820009ac9219f755b2.patch" "2dee507643c3183f758fe5940163f4e9bf4109b28f56f27432e87af475153d68"} \
               ${fetchPatch "https://gitlab.freedesktop.org/gstreamer/gstreamer/-/commit/0d819ceb654b06bbdd54381da5363c16751758a2.patch" "a03ef68779387a30008c51b0e3955f545441184f1f7e99783f746e4bd50d353c"} \
               ${fetchPatch "https://gitlab.freedesktop.org/gstreamer/gstreamer/-/commit/6db6dd058ebc3607452311b7dc47b0359b40b293.patch" "e698d57396b5701bb9abe4f4ea7a1b7793c8fb69d516f9c65a85d20a5a607e27"}; do
        patch -p3 < "$c"
      done
      sed -i 's|libsoup_sonames\[0\] = LIBSOUP_3_SONAME;|libsoup_sonames[0] = "${web.libsoup_3}/lib/amd64/" LIBSOUP_3_SONAME;|' ext/soup/gstsouploader.c
      [ "$(grep -c '${web.libsoup_3}/lib/amd64/" LIBSOUP_3_SONAME' ext/soup/gstsouploader.c)" = 3 ] || { echo "FATAL: souploader path" >&2; exit 1; }
      ${mesonBuild "-Dglib_debug=disabled -Dexamples=disabled -Dtests=disabled -Ddoc=disabled -Dnls=enabled -Dorc=enabled -Dasm=enabled -Dvpx=enabled -Dlame=enabled -Dmpg123=enabled -Dtaglib=enabled -Dpng=enabled -Djpeg=enabled -Dcairo=enabled -Dgdk-pixbuf=enabled -Dbz2=enabled -Doss=enabled -Doss4=enabled -Dpulse=enabled -Dsoup=enabled -Dsoup-version=3 -Dadaptivedemux2=disabled -Dspeex=disabled -Dflac=disabled -Dwavpack=disabled -Ddv=disabled -Dshout2=disabled -Dtwolame=disabled -Dlibcaca=disabled -Daalib=disabled -Damrnb=disabled -Damrwbdec=disabled -Djack=disabled -Dgtk3=disabled -Dqt5=disabled -Dqt6=disabled -Dv4l2=disabled -Ddv1394=disabled -Dximagesrc=disabled -Drpicamsrc=disabled -Dosxaudio=disabled -Dosxvideo=disabled -Ddirectsound=disabled -Dwaveform=disabled -Dhls-crypto=openssl"}
      ${gstEnv gstreamer}
      ${hasPlugins gstreamer [ "vp9enc" "vp9dec" "vp8enc" "vp8dec" "matroskamux" "matroskademux" "webmmux" "qtdemux" "mp4mux"
        "lamemp3enc" "mpg123audiodec" "scaletempo" "pulsesink" "osssink" "oss4sink" "autoaudiosink" "autovideosink" "rtpbin"
        "udpsrc" "wavparse" "pngenc" "jpegdec" "id3demux" "cairooverlay" "gdkpixbufdec" "deinterlace" "souphttpsrc" ]}
      T="$W/gg"; mkdir -p "$T"
      ${gstreamer}/bin/gst-launch-1.0 -q videotestsrc num-buffers=30 ! video/x-raw,width=160,height=120 ! vp9enc deadline=1 ! webmmux name=m \
        ! filesink location="$T/t.webm" audiotestsrc num-buffers=20 ! vorbisenc ! m. >&2
      ${chk ''${gstreamer}/bin/gst-launch-1.0 -q filesrc location="$T/t.webm" ! matroskademux ! vp9dec ! videoconvert ! fakesink sync=false && echo decode-ok'' "^decode-ok$"}
    '';
  };

  # -bad, the subset cosmic-player and the desktop need: waylandsink and libgstwayland (on libdrm), the video parsers, codec
  # alpha/timestamper, mpegts, mxf, dash/hls demuxers' common libs, shm/unixfd, plus the plugins on libraries solnix has: opus
  # parse, dav1d-free AV1 via -libav, openjpeg, webp, svtav1, srt, soundtouch, sndfile, modplug, gsm, assrender, curl. gpl off
  # (upstream's default). Off: the Linux/Windows/Apple/NVIDIA/Intel backends (va, v4l2codecs, kms, fbdev, dvb, uvch264, msdk,
  # qsv, nvcodec...), vulkan (no ICD), x11, gtk3, webrtc/sctp/srtp/dtls (no libnice/srtp; screen sharing goes over PipeWire), and
  # every plugin whose library solnix lacks. udev off (gudev is Linux). The check plays the VP9 WebM through waylandsink's
  # factory (no compositor: it must load and fail at state change for want of a display) and runs h264parse on a stream.
  gst-plugins-bad = mkSrcPkg {
    pname = "gst-plugins-bad"; version = "1.26.11";
    src = gst "gst-plugins-bad" "110fb82795f0e569b1e27b12ab9699d35c7762e1ff4db95335d6ac8d1442af3d";
    deps = [ world gstreamer gst-plugins-base glib orc libdrm wayland mesa cli.openjpeg cli.libwebp cli.svt-av1 cli.srt cli.soundtouch
      audio.libsndfile cli.libmodplug cli.gsm cli.libass cli.libopus base.nixChain.curl openssl bzip2 zlib ];
    linkDeps = pcPriv ++ [ wayland-protocols xz pango harfbuzz fribidi fontconfig freetype cli.libtiff cli.lcms2
      cli.libogg cli.libvorbis gobject-introspection ];
    nativeTools = [ glib gettext orc wayland gobject-introspection ] ++ mesonTools;
    build = ''${giSh}
      export CHARSET=UTF-8
      ${mesonBuild "--auto-features=disabled -Dglib_debug=disabled -Dexamples=disabled -Dtests=disabled -Ddoc=disabled -Dnls=enabled -Dorc=enabled -Dintrospection=enabled -Dgpl=disabled -Dtools=enabled -Dwayland=enabled -Ddrm=enabled -Dshm=enabled -Dunixfd=enabled -Dvideoparsers=enabled -Dcodecalpha=enabled -Dcodectimestamper=enabled -Dmpegtsdemux=enabled -Dmpegtsmux=enabled -Dmxf=enabled -Dmpegdemux=enabled -Dmpegpsmux=enabled -Djpegformat=enabled -Dvideofilters=enabled -Dautoconvert=enabled -Dbayer=enabled -Dcamerabin2=enabled -Dcoloreffects=enabled -Ddebugutils=enabled -Ddvbsuboverlay=enabled -Ddvdspu=enabled -Dfieldanalysis=enabled -Dfreeverb=enabled -Dgaudieffects=enabled -Dgeometrictransform=enabled -Did3tag=enabled -Dinsertbin=enabled -Dinter=enabled -Dinterlace=enabled -Divfparse=enabled -Divtc=enabled -Dlibrfb=disabled -Dmidi=enabled -Dnetsim=enabled -Donvif=enabled -Dpcapparse=enabled -Dpnm=enabled -Dproxy=enabled -Drawparse=enabled -Dremovesilence=enabled -Drtp=enabled -Dsdp=enabled -Dsegmentclip=enabled -Dsiren=enabled -Dsmooth=enabled -Dspeed=enabled -Dsubenc=enabled -Dswitchbin=enabled -Dtimecode=enabled -Dvideoframe_audiolevel=enabled -Dvideosignal=enabled -Dvmnc=enabled -Dy4m=enabled -Daiff=enabled -Dasfmux=enabled -Daudiobuffersplit=enabled -Daudiofxbad=enabled -Daudiolatency=enabled -Daudiomixmatrix=enabled -Daudiovisualizers=enabled -Dadpcmdec=enabled -Dadpcmenc=enabled -Daccurip=enabled -Dfaceoverlay=enabled -Dclosedcaption=disabled -Ddash=disabled -Dhls=disabled -Dopus=enabled -Dopenjpeg=enabled -Dwebp=enabled -Dsvtav1=enabled -Dsrt=enabled -Dsoundtouch=enabled -Dsndfile=enabled -Dmodplug=enabled -Dgsm=enabled -Dassrender=enabled -Dcurl=enabled -Dbz2=enabled"}
      ${gstEnv gstreamer}
      ${hasPlugins gstreamer [ "waylandsink" "h264parse" "h265parse" "vp9parse" "av1parse" "mpegtsmux" "tsdemux" "opusparse"
        "openjpegdec" "webpdec" "svtav1enc" "srtsrc" "pitch" "sfdec" "modplug" "gsmdec" "assrender" "curlhttpsink" "unixfdsink"
        "shmsink" "videoparsersbad" "codecalphademux" ]}
      # a runtime dir with no compositor socket in it: waylandsink loads and fails to connect
      mkdir -p -m 700 "$W/xdg"
      ${chk ''GST_DEBUG=2 GST_DEBUG_NO_COLOR=1 XDG_RUNTIME_DIR="$W/xdg" WAYLAND_DISPLAY=wayland-solnix-none ${gstreamer}/bin/gst-launch-1.0 -m videotestsrc num-buffers=5 ! videoconvert ! waylandsink 2>&1; echo rc=$?'' "(waylandsink|gstwldisplay).*([Ff]ailed to (create GstWlDisplay|connect)|Could not initialise Wayland output)"}
      ${chk ''ls "$out"/lib/amd64/libgstwayland-1.0.so.0'' "libgstwayland"}
    '';
  };

  # gst-libav: the FFmpeg codecs as GStreamer elements (avdec_*, avenc_*, avdemux_*, avmux_*), on the ffmpeg above (nixpkgs:
  # ffmpeg-headless, the same libraries without the GUI dependencies; here the one LGPL ffmpeg serves both). The check is the
  # brief's transcode: videotestsrc + audiotestsrc -> VP9 + Opus WebM (libvpx, libopus) -> decoded by libav (avdec_vp9,
  # avdec_opus), with a checksum of the decoded frames (identical runs give identical sums; the sum itself is printed).
  gst-libav = mkSrcPkg {
    pname = "gst-libav"; version = "1.26.11";
    src = gst "gst-libav" "9bb3d2681ef0de92d1b1a9d955186236ee22e64f372db9bfc0d22e2d0df19865";
    deps = [ world gstreamer gst-plugins-base glib ffmpeg orc ];
    linkDeps = pcPriv ++ [ xz gst-plugins-good gst-plugins-bad ];
    nativeTools = [ glib gettext ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      ${mesonBuild "-Ddoc=disabled -Dtests=disabled"}
      ${gstEnv gstreamer}
      export GST_PLUGIN_SYSTEM_PATH_1_0="$GST_PLUGIN_SYSTEM_PATH_1_0${gst-plugins-good}/lib/amd64/gstreamer-1.0:${gst-plugins-bad}/lib/amd64/gstreamer-1.0"
      ${hasPlugins gstreamer [ "avdec_vp9" "avdec_opus" "avdec_h264" "avdec_h265" "avdec_aac" "avenc_mpeg4" "avdemux_ape" ]}
      T="$W/gl"; mkdir -p "$T"; L=${gstreamer}/bin/gst-launch-1.0
      $L -q videotestsrc num-buffers=50 pattern=smpte ! video/x-raw,width=320,height=240,framerate=25/1 ! vp9enc deadline=1 ! webmmux name=m \
        ! filesink location="$T/t.webm" audiotestsrc num-buffers=50 wave=sine freq=440 ! audioconvert ! opusenc ! m. >&2
      for i in 1 2; do
        # a queue on each demuxer branch: without them one branch's sink waits to preroll while the other starves (a hang)
        $L -q filesrc location="$T/t.webm" ! matroskademux name=d d.video_0 ! queue ! vp9parse ! avdec_vp9 ! videoconvert ! video/x-raw,format=I420 \
          ! filesink location="$T/v$i.yuv" d.audio_0 ! queue ! opusparse ! avdec_opus ! audioconvert ! audio/x-raw,format=S16LE ! filesink location="$T/a$i.raw" >&2
      done
      ${chk ''cmp "$T/v1.yuv" "$T/v2.yuv" && cmp "$T/a1.raw" "$T/a2.raw" && echo "frames $(( $(wc -c < "$T/v1.yuv") / 115200 )) sha256 $(sha256sum < "$T/v1.yuv" | cut -c1-16)"'' "^frames 50 sha256 [0-9a-f]{16}$"}
    '';
  };

  # json-glib 1.10.8 (LGPL-2.1-or-later): GLib's JSON parser, xdg-desktop-portal's (the portal reads app info and permissions as
  # JSON). meson as nixpkgs, introspection on; no docs, man pages or installed tests. The check pretty-prints a document.
  json-glib = mkSrcPkg {
    pname = "json-glib"; version = "1.10.8";
    src = fetch "https://download.gnome.org/sources/json-glib/1.10/json-glib-1.10.8.tar.xz" "55c5c141a564245b8f8fbe7698663c87a45a7333c2a2c56f06f811ab73b212dd";
    deps = [ world glib ]; linkDeps = [ pcre2 libffi zlib gobject-introspection ];
    nativeTools = [ glib gettext gobject-introspection ] ++ mesonTools;
    build = ''${giSh}
      export CHARSET=UTF-8
      ${mesonBuild "-Dintrospection=enabled -Ddocumentation=disabled -Dgtk_doc=disabled -Dman=false -Dtests=false -Dinstalled_tests=false -Dconformance=false"}
      printf '{"a":[1,2],"b":"solnix"}' > "$W/t.json"
      ${chk ''"$out/bin/json-glib-format" --prettify "$W/t.json" | tr -d ' \n' '' "^\\{\"a\":\\[1,2\\],\"b\":\"solnix\"\\}$"}
    '';
  };

  # xdg-desktop-portal 1.20.4 (LGPL-2.1-or-later): the portal frontend apps call (org.freedesktop.portal.Desktop: file chooser,
  # screenshot, screencast, settings, open-uri, notifications...), which hands each call to a backend (xdg-desktop-portal-cosmic
  # here). nixpkgs' flags and its nix-pkgdatadir-env.patch (NIX_XDG_DESKTOP_PORTAL_DIR, which xdg.portal sets) without the
  # Linux-only parts: systemd and geoclue off, no bubblewrap, and no FUSE document portal: 1.20.4 always builds it, so
  # ./patches/xdg-desktop-portal-1.20.4-document-portal-option.patch adds a document-portal feature option (upstream-shaped;
  # the permission store in the same directory is still built), off here until libfuse-solnix lands. In bubblewrap's
  # place, sbx1's ../desktop/portal/xdg-desktop-portal-1.20.4-solnix.patch: the icon and sound validators run under
  # solnix-sandbox-exec (privileges(7)), and callers are identified by solnix-app-launch's process contract
  # (-Dsolnix-apps); docs/xdg-desktop-portal-illumos.md has the design and what is still missing against Linux. ./xdg-desktop-
  # portal-illumos.py ports the bundled libglnx (its Linux syscall numbers, statx, xattrs) and the statfs checks; libglnx is the
  # commit 1.20.4's subprojects/libglnx.wrap names, as nixpkgs pins it. The check starts the frontend on a private session
  # bus and reads its version property.
  xdg-desktop-portal = mkSrcPkg {
    pname = "xdg-desktop-portal"; version = "1.20.4";
    src = fetch "https://codeload.github.com/flatpak/xdg-desktop-portal/tar.gz/refs/tags/1.20.4" "c4e6eb52134cd87001eed333a9d4b1aa4334e5d7b32971a641068cd9b96bbdac";
    deps = [ world glib json-glib gdk-pixbuf gstreamer gst-plugins-base audio.pipewire ];
    linkDeps = pcPriv ++ [ apps.gsettings-desktop-schemas xz cli.libtiff orc libdrm ];   # -base .pc Requires.private
    nativeTools = [ glib gettext cli.gnupatch dbus ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      mkdir -p subprojects/libglnx; tar xf ${import <nix/fetchurl.nix> { url = "https://gitlab.gnome.org/GNOME/libglnx/-/archive/ccea836b799256420788c463a638ded0636b1632/libglnx-ccea836b799256420788c463a638ded0636b1632.tar.gz"; sha256 = "93c3faf43e1952b95a8e3fbd3228de6f8b690749e16e6bfb80410b39196cffe5"; }} --strip-components=1 -C subprojects/libglnx
      patch -p1 < ${../desktop/portal/xdg-desktop-portal-1.20.4-solnix.patch}
      patch -p1 < ${./patches/xdg-desktop-portal-1.20.4-document-portal-option.patch}
      patch -p1 < ${./patches/xdg-desktop-portal-nix-pkgdatadir-env.patch}
      python3 ${./xdg-desktop-portal-illumos.py} "$PWD" ${./xdp-sealed-fd-illumos.c} >&2
      ${mesonBuild "--sysconfdir=/etc --libexecdir=libexec -Dsystemd=disabled -Dgeoclue=disabled -Dgudev=disabled -Dflatpak-interfaces=disabled -Ddocument-portal=disabled -Ddocumentation=disabled -Dman-pages=disabled -Dtests=disabled -Dinstalled-tests=false -Dsandboxed-image-validation=enabled -Dsandboxed-sound-validation=enabled -Dsolnix-sandbox-exec=${solnix-sandbox}/bin/solnix-sandbox-exec -Dsolnix-apps=enabled"}
      grep -q '^#define HAVE_SOLNIX_APPS 1' _b/config.h || { echo "FATAL: built without the solnix app-info kind" >&2; exit 1; }
      [ ! -e "$out/libexec/xdg-document-portal" ] || { echo "FATAL: the FUSE document portal was built" >&2; exit 1; }
      grep -qxF "Exec=$out/libexec/xdg-desktop-portal" "$out/share/dbus-1/services/org.freedesktop.portal.Desktop.service" \
        || { echo "FATAL: portal service Exec" >&2; exit 1; }
      # the frontend on a private session bus, no backend: Trash is implemented in the frontend itself, so its version answers
      ${chk ''dbus-run-session -- sh -c "$out/libexec/xdg-desktop-portal --replace & sleep 3; gdbus call --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.Trash version; kill %1" 2>&1 | grep uint32'' "^\\(<uint32 [0-9]+>,\\)$"}
    '';
  };
}
