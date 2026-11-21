# audio/speech.nix -- speech synthesis for the desktop, as NixOS's services.speechd (graphical-desktop.nix turns it on):
# speech-dispatcher with the SVOX Pico synthesizer, talking to PipeWire through libpulse (pipewire-pulse). A new file, so no
# served drv moves. Firefox's Web Speech API dlopen()s libspeechd.so.2 (SpeechDispatcherService.cpp), which is what NixOS's
# firefox wrapper (speechSynthesisSupport) puts on LD_LIBRARY_PATH.
#
# Licences: picotts is Apache-2.0. speech-dispatcher's client library libspeechd is LGPL-2.1+ and its daemon and modules are
# GPL-2.0+: a separately packaged program (docs/x1-gpu-route.md 2.1 rule 3), installed only by the desktop's opt-in, never in
# the base. espeak-ng (GPL-3.0+), flite and libao are not built: Pico is permissive and needs only popt.
{ mkSrcPkg, world, hostTools, pkgconf, python3, gettext, gnupatch, glib, dotconf, libsndfile, libpulseaudio, popt, autoconf, automake, libtool,
  gnum4, perl, pcPriv }:
let
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
rec {
  # picotts (Apache-2.0): nixpkgs' source (the ihuguet fork of Android's SVOX Pico), autoreconf as nixpkgs' autoreconfHook.
  # illumos <endian.h> has __LITTLE_ENDIAN/__BIG_ENDIAN but no __BYTE_ORDER, so picopltf.h's test is made from the
  # compiler's own __BYTE_ORDER__. The check: pico2wave speaks a sentence to a WAV file.
  picotts = mkSrcPkg {
    pname = "picotts"; version = "0-unstable-2021-05-06";
    src = { url = "https://codeload.github.com/ihuguet/picotts/tar.gz/21089d223e177ba3cb7e385db8613a093dff74b5";
            sha256 = "f9556495fd56b96160cdae873ca2dbb0f0a578259c74f4ca939effa3fa1cb101"; };
    deps = [ world popt ]; nativeTools = [ autoconf automake libtool gnum4 perl pkgconf ] ++ hostTools;
    build = ''
      cd pico
      sed -i 's/^#if __BYTE_ORDER == __BIG_ENDIAN$/#if __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__/' lib/picopltf.h
      grep -q '^#if __BYTE_ORDER__ == __ORDER_BIG_ENDIAN__$' lib/picopltf.h || { echo "FATAL: picopltf.h endian edit" >&2; exit 1; }
      ACLOCAL_PATH="${libtool}/share/aclocal" LIBTOOLIZE="$BASH ${libtool}/bin/libtoolize" autoreconf -fi >&2
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/bin/pico2wave" -l en-US -w "$W/t.wav" "solnix speaks" && od -An -c -N4 "$W/t.wav"'' "R +I +F +F"}
    '';
  };

  # speech-dispatcher 0.12.1, nixpkgs' speechd with only the pico module and the pulse audio output (pipewire-pulse); the
  # release tarball's configure, no autoreconf. sysconfdir /etc as nixpkgs (installed to $out/etc, which services.speechd
  # links to /etc/speech-dispatcher). No systemd units. The check: spd-say --version, and libspeechd.so.2's SONAME.
  speechd = mkSrcPkg {
    pname = "speech-dispatcher"; version = "0.12.1";
    src = { url = "https://github.com/brailcom/speechd/releases/download/0.12.1/speech-dispatcher-0.12.1.tar.gz";
            sha256 = "b14a5238d287d2dcce4dd42bbd66ca65fa228e7e683708267f7b34036f7ba4b4"; };
    deps = [ world glib dotconf libsndfile libpulseaudio picotts ]; linkDeps = pcPriv; nativeTools = [ pkgconf python3 gettext gnupatch ] ++ hostTools;   # gettext: configure requires msgfmt
    build = ''
      # SIGPIPE is ignored only after the output modules start (speechd.c main), and the server always also starts the
      # hardcoded espeak-ng-fallback module. Its sd_espeak-ng is not built here, so the exec fails, and the INIT the
      # server then writes to the dead pipe raised SIGPIPE: the daemon died (exit 128+13, measured) before it made its
      # socket. Ignore it from the start (upstream-able; on NixOS espeak-ng is present, so the module never fails).
      patch -p1 < ${./patches/speech-dispatcher-0.12.1-sigpipe.patch}
      sed -i 's|"/usr/share/pico/lang/"|"${picotts}/share/pico/lang/"|' src/modules/pico.c
      grep -qF '"${picotts}/share/pico/lang/"' src/modules/pico.c || { echo "FATAL: pico lang path edit" >&2; exit 1; }
      export PYTHONDONTWRITEBYTECODE=1
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --sysconfdir=/etc --disable-python --disable-doc \
        --with-default-audio-method=pulse --with-pulse --with-pico --without-espeak --without-espeak-ng --without-flite \
        --without-libao --without-alsa --without-oss --without-nas --without-pipewire --without-baratinoo --without-kali \
        --without-ibmtts --without-voxin --without-ivona CFLAGS="-O2 -D__EXTENSIONS__" LIBS="-lsocket -lnsl"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install sysconfdir="$out/etc"
      ${chk ''"$out/bin/spd-say" --version'' "^spd-say 0\\.12\\.1$"}
      ${chk ''elfdump -d "$out/lib/amd64/libspeechd.so.2"'' "SONAME.*libspeechd\\.so\\.2"}
      [ -x "$out/libexec/speech-dispatcher-modules/sd_pico" ] && [ -f "$out/etc/speech-dispatcher/modules/pico.conf" ] \
        || { echo "FATAL: no sd_pico module or pico.conf" >&2; exit 1; }
    '';
  };
}
