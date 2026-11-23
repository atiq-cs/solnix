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
}
