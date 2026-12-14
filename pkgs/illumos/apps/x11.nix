# apps/x11.nix -- Xwayland (COSMIC's X11 support: cosmic-comp spawns `Xwayland` from PATH, as NixOS's cosmic module
# xwayland.enable puts it there), the X11 client libraries it and the X utilities need (libSM, libXt, libXmu, libXpm, libXaw),
# xkbcomp, Xvfb for the clients' in-build checks, and the utilities from the maintainer's nix-config: xhost, xterm (+ luit),
# xclip, xdotool, wmctrl, wl-clipboard, libnotify. Versions are the x86 queue's targets; sources pinned by sha256, equal to
# nixpkgs 7f81d69's flat hash where it fetches the same tarball (xclip and wmctrl differ by name only: see each).
{ base, world, graphics, cli, gtk, mkSrcPkg, hostTools, pkgconf, chk, anchor, tprog, autoreconfTools, autoreconf, mesonTools
, mesonBuild, ... }:
let
  inherit (base) zlib xorgproto;
  inherit (cli) libx11 libxext libxcb libxau libxdmcp xtrans libice libxi libxtst libxinerama libxfixes libxrender libxft
    libxkbfile libxfont_2 libfontenc libxcvt libxshmfence font-util libmd gnupatch;
  inherit (base) ncurses;
  inherit (graphics) wayland wayland-protocols pixman libdrm xkeyboard-config libxkbcommon libffi expat;
  inherit (gtk) glib gdk-pixbuf freetype fontconfig;
  fetch = url: sha256: { inherit url sha256; };
  xorg = path: fetch "https://xorg.freedesktop.org/releases/individual/${path}";
  # nixpkgs 7f81d69's own patch for a package, by its sha256
  npPatch = p: sha256: import <nix/fetchurl.nix> {
    url = "https://raw.githubusercontent.com/NixOS/nixpkgs/7f81d69cbd67048635c5d30cd2649e4d018976bc/pkgs/by-name/${p}"; inherit sha256; };
  # X.Org's XORG_MANPAGE_SECTIONS reads the build host (cli/c-recipes4.nix's manSections says why): pin the traditional answer
  manSections = "ac_cv_file__usr_share_man_man7_attributes_7=yes";
  xlibCfg = ''--prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-specs --without-xmlto --without-fop --without-xsltproc ${manSections}'';
  # Linux evdev's input-event-codes.h (button and key numbers), the BSD-2 copy solnix ships for the touchpad stack and vulkan-tools
  evdev = builtins.path { path = ../../../src/ports/touchpad/evdev; name = "solnix-evdev-headers"; };
  # The X server common half (xorg-server 21.1.24 for Xvfb, xwayland 24.1.14): no GLX/DRI (Mesa here is EGL/GBM only, -Dglx=disabled),
  # no glamor, SHA1 from illumos libmd, no Sun secure RPC (needs libtirpc or libc RPC headers solnix lacks), no dtrace probes.
  # xkb_output_dir is the keymap cache: the store path does not exist and is not writable, so the server falls back to
  # $XDG_RUNTIME_DIR (xwayland upstream; ./patches gives Xvfb the same), never /tmp.
  xsrvDeps = [ world pixman libxfont_2 libxkbfile libxcvt libmd libx11 libxau libxdmcp libfontenc freetype zlib ];
  # + freetype's .pc Requires.private chain (libxfont_2's freetype2 lookup), as cli/c-recipes4.nix's ftPriv
  ftPriv = [ zlib gtk.libpng base.nixChain.brotli base.nixChain.bzip2 ];
  xsrvLink = [ xorgproto xtrans libxcb libxshmfence font-util libxext libxfixes ] ++ ftPriv;
  xsrvFlags = xkbcomp: "-Dglx=false -Dsecure-rpc=false -Dsha1=libmd -Ddtrace=false -Dxselinux=false -Dxcsecurity=true -Dlibunwind=false"
    + " -Dxkb_bin_dir=${xkbcomp}/bin -Dxkb_dir=${xkeyboard-config}/share/X11/xkb -Dxkb_output_dir=$out/share/X11/xkb/compiled"
    + " -Ddefault_font_path=built-ins -Dxdmcp=false -Dxdm-auth-1=false"
    # illumos <sys/socket.h> gives struct msghdr its msg_control/msg_controllen (xtrans' fd passing) only under _XPG4_2;
    # __EXTENSIONS__ keeps the rest of the system API visible next to it; POSIX getpwnam_r/ctime_r as OI's XSERVERCFLAGS
    + " '-Dc_args=-D_XPG4_2 -D__EXTENSIONS__ -D_POSIX_PTHREAD_SEMANTICS'"
    # the sockets (the _XPG4_2 __xnet_* names) and gethostbyname live in libsocket and libnsl on illumos, as cairo's c_link_args
    + " '-Dc_link_args=-lsocket -lnsl'";
  # Start the just-built Xvfb over TCP on 127.0.0.1 only (no unix socket, so nothing in the build host's /tmp/.X11-unix) with no
  # display number: -displayfd makes it take the first free one (parallel builds each get their own) and write it to fd 9, and
  # turns its lock file off. DISPLAY is then that number. $1 names the Xvfb.
  # NB: the caller stops it with xvfbStop before its build ends; the EXIT trap does too.
  xvfbStart = xvfb: ''
    mkdir -p "$W/xdg" && chmod 700 "$W/xdg"
    exec 9> "$W/xvfb.fd"
    XDG_RUNTIME_DIR="$W/xdg" ${xvfb}/bin/Xvfb -nolisten unix -listen tcp -displayfd 9 -screen 0 640x480x24 -noreset \
      > "$W/xvfb.log" 2>&1 &
    # (mk-src-pkg's EXIT trap removes $W; this one first stops the server, and keeps the build's exit status)
    echo $! > "$W/xvfb.pid"; trap '_rc=$?; kill $(cat "$W/xvfb.pid") 2>/dev/null || true; cd /; rm -rf "$W"; exit $_rc' EXIT
    exec 9>&-
    for _i in $(seq 1 100); do [ -s "$W/xvfb.fd" ] && break; sleep 0.2; done
    _d=$(tr -d '\n' < "$W/xvfb.fd"); case "$_d" in ""|*[!0-9]*) echo "FATAL: Xvfb did not start" >&2; cat "$W/xvfb.log" >&2; exit 1;; esac
    export DISPLAY=127.0.0.1:$_d
  '';
  xvfbStop = ''kill $(cat "$W/xvfb.pid") 2>/dev/null || true; wait $(cat "$W/xvfb.pid") 2>/dev/null || true; unset DISPLAY'';
  # the desktop-entry check firefox.nix runs (desktop-file-validate's checks a launcher depends on)
  entryCheck = desktop: bindir: theme: ''
    python3 ${../desktop/gtk/desktop-entry-check.py} ${desktop} ${bindir} ${theme}
  '';
in
rec {
  # libSM (MIT): the X session management client library (libXt's, xterm's). Plain configure, as nixpkgs. illumos has no
  # uuid_create and no libuuid .pc, so client ids are the built-in host+time+pid form, as nixpkgs without util-linux would.
  # The check opens a session without SESSION_MANAGER and gets libSM's own error.
  libsm = mkSrcPkg {
    pname = "libsm"; version = "1.2.6";
    src = xorg "lib/libSM-1.2.6.tar.xz" "be7c0abdb15cbfd29ac62573c1c82e877f9d4047ad15321e7ea97d1e43d835be";
    deps = [ world libice ]; linkDeps = [ xorgproto xtrans ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure ${xlibCfg} --without-libuuid
      gmake -j8; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      ${tprog ''#include <X11/SM/SMlib.h>
#include <stdio.h>
#include <stdlib.h>
int main(void){ char e[128] = ""; char *id = NULL; SmcCallbacks cb = { 0 }; unsetenv("SESSION_MANAGER");
SmcConn c = SmcOpenConnection(NULL, NULL, 1, 0, 0, &cb, NULL, &id, sizeof e, e); char *g = SmsGenerateClientID(NULL);
printf("ok %d %s %d\n", c == NULL, e, g != NULL && g[0] == '1'); return 0; }'' "-lSM -lICE"}
      ${chk ''"$W/t"'' "^ok 1 SESSION_MANAGER environment variable not defined 1$"}
    '';
  };

  # libXt (MIT): the X Toolkit Intrinsics (libXmu, libXaw, xterm). nixpkgs sets CPP for its makestrs: here the compiler's own cpp,
  # as libx11 (XORG_PROG_RAWCPP). The check names an application class and fails to open a display the Xt way.
  libxt = mkSrcPkg {
    pname = "libxt"; version = "1.3.1";
    src = xorg "lib/libXt-1.3.1.tar.xz" "e0a774b33324f4d4c05b199ea45050f87206586d81655f8bef4dba434d931288";
    deps = [ world libx11 libsm libice ]; linkDeps = [ xorgproto libxcb libxau libxdmcp ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure ${xlibCfg} ac_cv_path_RAWCPP="$gcc/bin/cpp"
      gmake -j8; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      ${tprog ''#include <X11/Intrinsic.h>
#include <stdio.h>
int main(void){ XtToolkitInitialize(); XtAppContext a = XtCreateApplicationContext();
Display *d = XtOpenDisplay(a, ":solnix-none", "t", "Solnix", NULL, 0, &(int){0}, NULL); printf("ok %d %d\n", a != NULL, d == NULL); return 0; }'' "-lXt -lX11"}
      ${chk ''"$W/t"'' "^ok 1 1$"}
    '';
  };

  # libXmu (MIT): the X miscellaneous utilities (xclip, xhost, wmctrl, libXaw), and libXmuu. nixpkgs' BITMAP_DEFINES: no host
  # /usr/include/X11/bitmaps search dir baked in. The check converts a string to a quark-backed atom name lookup.
  libxmu = mkSrcPkg {
    pname = "libxmu"; version = "1.3.1";
    src = xorg "lib/libXmu-1.3.1.tar.xz" "81a99e94c4501e81c427cbaa4a11748b584933e94b7a156830c3621256857bc4";
    deps = [ world libx11 libxext libxt ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libsm libice ];
    nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure ${xlibCfg}
      gmake -j8 BITMAP_DEFINES='-DBITMAPDIR=\"/no-such-path\"'; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      ${tprog ''#include <X11/Xmu/CharSet.h>
#include <stdio.h>
int main(void){ char s[16]; XmuCopyISOLatin1Lowered(s, "SoLnIx"); printf("ok %s %d\n", s, XmuCompareISOLatin1("abc", "ABC")); return 0; }'' "-lXmu -lXt -lX11"}
      ${chk ''"$W/t"'' "^ok solnix 0$"}
    '';
  };

  # libXpm (MIT): the X PixMap library and its cxpm/sxpm tools (libXaw, xterm's icons). The queue's 3.5.20 (nixpkgs has 3.5.19).
  # Compressed .xpm.gz/.xpm.Z reading pipes through gzip/uncompress: the store gzip and the world's uncompress by path, as
  # nixpkgs sets XPM_PATH_GZIP/XPM_PATH_UNCOMPRESS (compress itself: the world's too). The check reads a gzipped pixmap.
  libxpm = mkSrcPkg {
    pname = "libxpm"; version = "3.5.20";
    src = xorg "lib/libXpm-3.5.20.tar.xz" "c064ead03e4dde78afdeb121fe0b644d25c550444cf903fbdc537f1a78f3ef74";
    deps = [ world libx11 libxext libxt base.gzip ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libsm libice ];
    nativeTools = [ pkgconf base.gettext ] ++ hostTools;
    build = ''
      ./configure ${xlibCfg} XPM_PATH_GZIP=${base.gzip}/bin/gzip XPM_PATH_COMPRESS=${world}/usr/bin/compress \
        XPM_PATH_UNCOMPRESS=${world}/usr/bin/uncompress
      gmake -j8; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      printf '/* XPM */\nstatic char *s[] = {\n"2 1 2 1",\n"a c #FF0000",\n"b c None",\n"ab"\n};\n' > "$W/s.xpm"
      ${base.gzip}/bin/gzip -n "$W/s.xpm"
      ${tprog ''#include <X11/xpm.h>
#include <stdio.h>
int main(int c, char **v){ XpmImage i; int r = XpmReadFileToXpmImage(v[1], &i, NULL); printf("ok %d %u %u %u\n", r, i.width, i.height, i.ncolors); return 0; }'' "-lXpm -lX11"}
      ${chk ''"$W/t" "$W/s.xpm"'' "^ok 0 2 1 2$"}
    '';
  };

  # libXaw (MIT): the Athena widgets (xterm's menus and scrollbar), libXaw7 only (no -6). The check creates its class records.
  libxaw = mkSrcPkg {
    pname = "libxaw"; version = "1.0.16";
    src = xorg "lib/libXaw-1.0.16.tar.xz" "731d572b54c708f81e197a6afa8016918e2e06dfd3025e066ca642a5b8c39c8f";
    deps = [ world libx11 libxext libxmu libxpm libxt ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libsm libice ];
    nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure ${xlibCfg}
      gmake -j8; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      ${tprog ''#include <X11/IntrinsicP.h>
#include <X11/CoreP.h>
#include <X11/Xaw/Label.h>
#include <stdio.h>
int main(void){ printf("ok %s\n", labelWidgetClass->core_class.class_name); return 0; }'' "-lXaw7 -lXt -lX11"}
      ${chk ''"$W/t"'' "^ok Label$"}
    '';
  };

  # xkbcomp (HPND): the XKB keymap compiler the X servers run to load a keymap. Its config root is the served xkeyboard-config
  # (nixpkgs' --with-xkb-config-root). The check compiles the evdev/pc105/us keymap to an .xkm, whose header is the CARD32
  # 'x' 'k' 'm' XkmFileVersion (15) in host byte order: 0f 6d 6b 78 on x86.
  xkbcomp = mkSrcPkg {
    pname = "xkbcomp"; version = "1.5.0";
    src = xorg "app/xkbcomp-1.5.0.tar.xz" "2ac31f26600776db6d9cd79b3fcd272263faebac7eb85fb2f33c7141b8486060";
    deps = [ world libx11 libxkbfile ]; linkDeps = [ xorgproto libxcb libxau libxdmcp ];
    nativeTools = [ pkgconf cli.bison ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --with-xkb-config-root=${xkeyboard-config}/share/X11/xkb ${manSections}
      gmake -j8; gmake install
      printf 'xkb_keymap { xkb_keycodes { include "evdev" }; xkb_types { include "complete" }; xkb_compat { include "complete" }; xkb_symbols { include "pc+us" }; };\n' > "$W/k.xkb"
      "$out/bin/xkbcomp" -w 0 -I${xkeyboard-config}/share/X11/xkb -xkm "$W/k.xkb" "$W/k.xkm" > "$W/xkbcomp.log" 2>&1 || { echo "FATAL: xkbcomp failed:" >&2; head -20 "$W/xkbcomp.log" >&2; exit 1; }
      [ "$(od -An -tx1 -N4 "$W/k.xkm" | tr -d ' \n')" = 0f6d6b78 ] || { echo "FATAL: xkbcomp wrote no xkm" >&2; exit 1; }
      ${chk ''"$out/bin/xkbcomp" -version'' "^xkbcomp 1\\.5\\.0$"}
    '';
  };

  # Xvfb (MIT; the queue's xvfb is xorg-server 21.1.24's, as nixpkgs' xvfb): the virtual-framebuffer X server, for X client
  # tests. Only the Xvfb DDX (no Xorg, Xnest, Xephyr). ./patches: the keymap cache falls back to $XDG_RUNTIME_DIR, as Xwayland's
  # ddxLoad.c does (with no writable xkb_output_dir, 21.1 used /tmp). The check starts it and reads its root window size.
  xvfb = mkSrcPkg {
    pname = "xvfb"; version = "21.1.24";
    src = xorg "xserver/xorg-server-21.1.24.tar.xz" "1a4eb36ca65cc3b1b936566d677a9786e13c11cd5806e951ac55f3f5ce3984af";
    deps = xsrvDeps; linkDeps = xsrvLink ++ [ libxkbcommon ]; nativeTools = [ gnupatch ] ++ mesonTools;
    build = ''
      patch -p1 < ${./patches/xorg-server-21.1.24-xkm-xdg-runtime-dir.patch}
      ${anchor "os/utils.c" 2 ''execl("/bin/sh", "sh", "-c", command, (char *) NULL);''}
      ${mesonBuild "-Dxorg=false -Dxephyr=false -Dxnest=false -Dxvfb=true -Dxwin=false -Dxquartz=false -Dglamor=false -Ddri1=false -Ddri2=false -Ddri3=false -Dudev=false -Dudev_kms=false -Dhal=false -Dsystemd_logind=false -Dpciaccess=false -Dint10=false -Dlinux_apm=false -Dlinux_acpi=false -Ddocs=false -Ddevel-docs=false -Dlog_dir=/var/log ${xsrvFlags xkbcomp}"}
      rm -rf "$out/share/X11/xkb/compiled"
      ${xvfbStart "$out"}
      ${tprog ''#include <X11/Xlib.h>
#include <stdio.h>
int main(void){ Display *d = XOpenDisplay(NULL); if (!d) return 1; printf("ok %d %d %s\n", DisplayWidth(d, 0), DisplayHeight(d, 0), ServerVendor(d)); return 0; }'' "-L${libx11}/lib/amd64 -lX11 -Wl,-R,${libx11}/lib/amd64"}
      ${chk ''"$W/t"'' "^ok 640 480 The X.Org Foundation$"}
      ${xvfbStop}
    '';
  };

  # Xwayland (MIT): the X server cosmic-comp starts (smithay's XWayland::spawn: `Xwayland :N -rootless -terminate -wm FD
  # -displayfd FD -listenfd FD -enable-ei-portal`, PATH and XDG_RUNTIME_DIR only), the queue's 24.1.14. Departures from nixpkgs:
  # glamor/DRI3 off (they need GBM dmabuf over linux/dma-buf.h; X clients render through shm), no libei/libdecor (not on solnix;
  # -enable-ei-portal is still accepted), and xwayland-input.c's linux/input.h is the evdev codes header. The check runs it with
  # no compositor and expects its "could not connect to wayland server" give-up, and -version.
  # ./patches/xwayland-24.1.14-ospoll-port-block.patch: the os/ospoll.c illumos event-port backend built a timespec from the
  # server's -1 "block forever" timeout, giving tv_nsec = -1000000, which illumos port_getn() rejects with EINVAL; the failed
  # call left Xwayland busy-looping a CPU core (starving cosmic-comp and freezing COSMIC). The patch passes NULL (block forever)
  # for a negative timeout and drains events delivered on ETIME.
  xwayland = mkSrcPkg {
    pname = "xwayland"; version = "24.1.14";
    src = xorg "xserver/xwayland-24.1.14.tar.xz" "4eb6b98d678299a4b96138d886345b294130695760345ef84596225a8224078a";
    deps = xsrvDeps ++ [ wayland ]; linkDeps = xsrvLink ++ [ wayland-protocols libffi libdrm ]; nativeTools = [ wayland gnupatch ] ++ mesonTools;
    build = ''
      ${anchor "hw/xwayland/xwayland-input.c" 1 "#include <linux/input.h>"}
      sed -i 's|^#include <linux/input.h>$|#include "input-event-codes.h"|' hw/xwayland/xwayland-input.c
      cp ${evdev}/input-event-codes.h hw/xwayland/
      ${anchor "os/ospoll.c" 1 "&port_timeout)"}
      patch -p1 < ${./patches/xwayland-24.1.14-ospoll-port-block.patch}
      ${mesonBuild "-Dxvfb=false -Dglamor=false -Ddri3=false -Dxwayland_ei=false -Dlibdecor=false -Ddocs=false -Ddevel-docs=false ${xsrvFlags xkbcomp}"}
      rm -rf "$out/share/X11/xkb/compiled"
      ${chk ''"$out/bin/Xwayland" -version'' "^The X\\.Org Foundation Xwayland Version 24\\.1\\.14 "}
      mkdir -p "$W/xdg" && chmod 700 "$W/xdg"
      ${chk ''env -i XDG_RUNTIME_DIR="$W/xdg" WAYLAND_DISPLAY=solnix-none "$out/bin/Xwayland" :9 -nolisten unix -listen tcp -rootless -enable-ei-portal'' "could not connect to wayland server"}
    '';
  };

  # xhost (MIT): the X server access control program. The check adds and lists a host grant on the test Xvfb (a TCP server, so
  # not si:localuser, which the server checks through a unix socket's peer credentials).
  xhost = mkSrcPkg {
    pname = "xhost"; version = "1.0.10";
    src = xorg "app/xhost-1.0.10.tar.xz" "a8afd70059479c712948b895e41c35a4a8bfcede3ba2d5a4b855c88bbb725be1";
    deps = [ world libx11 libxmu libxau ]; linkDeps = [ xorgproto libxcb libxdmcp libxt libxext libsm libice ];
    nativeTools = [ pkgconf base.gettext ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" ${manSections}
      gmake -j8; gmake install
      ${xvfbStart xvfb}
      "$out/bin/xhost" + > /dev/null
      ${chk ''"$out/bin/xhost" | head -1'' "^access control disabled, clients can connect from any host$"}
      "$out/bin/xhost" - > /dev/null
      ${chk ''"$out/bin/xhost" | head -1'' "^access control enabled, only authorized clients can connect$"}
      ${xvfbStop}
    '';
  };

  # luit (MIT): the locale and ISO 2022 converter xterm runs for non-UTF-8 locales (xterm's --enable-luit). iconv from the world's
  # libc. The check lists its built-in charsets.
  luit = mkSrcPkg {
    pname = "luit"; version = "20250912";
    src = fetch "https://invisible-mirror.net/archives/luit/luit-20250912.tgz" "46958060e66f35bcb8a51ba22da1c13d726d28a86c1cf520511bcf7914bef39e";
    deps = [ world ]; nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out"
      gmake -j8; gmake install
      ${chk ''"$out/bin/luit" -list-builtin'' "^iso8859-1$"}
    '';
  };

  # xterm (MIT): the X terminal emulator, the queue's 412 (nixpkgs has 410), nixpkgs' configure flags and its sixel-256 patch.
  # No setuid/setgid install and no utmp group (nixpkgs builds it so too). Its sources #include <menu.h> for their own menu.h; the
  # store ncurses ships a menu.h too, and mk-src-pkg's compiler wrapper puts every dep's include dir ahead of the command line's
  # -I.: the 13 includes become "menu.h" (quoted, so the source dir is searched first). The launcher entry and its icon, as nixpkgs: xterm.desktop
  # and the xterm-color icon under hicolor (the 48x48 PNG and the scalable SVG, so COSMIC's launcher finds it; nixpkgs installs
  # the .xpm, which the hicolor spec does not list). The check starts it on the test Xvfb with -e and reads what it ran.
  xterm = mkSrcPkg {
    pname = "xterm"; version = "412";
    src = fetch "https://invisible-mirror.net/archives/xterm/xterm-412.tgz" "b48bc780c1cbc14f6d89269f7e593712af6095876960d650be28b55e5dad65a6";
    deps = [ world libxaw libxt libxext libx11 libsm libice libxmu libxpm libxft libxinerama ncurses freetype fontconfig luit ];
    linkDeps = [ xorgproto libxcb libxau libxdmcp libxrender graphics.expat ] ++ ftPriv;
    nativeTools = [ pkgconf cli.python3 gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npPatch "xt/xterm/sixel-256.support.patch" "f4fe24ae1b28d8bcf15a826714614fdcfa5011c25d601d7a01bd09c7a05daede"}
      [ "$(grep -l '^#include <menu.h>$' *.c | wc -l)" -eq 13 ] || { echo "FATAL: anchor xterm <menu.h> includes" >&2; exit 1; }
      sed -i 's|^#include <menu.h>$|#include "menu.h"|' *.c
      ./configure --prefix="$out" --enable-wide-chars --enable-256-color --enable-sixel-graphics --enable-regis-graphics \
        --enable-load-vt-fonts --enable-i18n --enable-doublechars --enable-luit --enable-mini-luit --disable-setuid --disable-setgid \
        --with-app-defaults="$out/lib/X11/app-defaults" --with-icondir=no --with-pixmapdir=no --disable-desktop \
        LUIT=${luit}/bin/luit
      gmake -j8; gmake install
      grep -q '"${luit}/bin/luit"' xtermcfg.h || { echo "FATAL: xterm: not the store luit" >&2; exit 1; }
      mkdir -p "$out/share/applications" "$out/share/icons/hicolor/48x48/apps" "$out/share/icons/hicolor/scalable/apps"
      ${anchor "xterm.desktop" 1 "Icon=xterm-color_48x48"}
      sed -e 's/^Icon=xterm-color_48x48$/Icon=xterm-color/' -e '/^Encoding=/d' xterm.desktop > "$out/share/applications/xterm.desktop"
      cp icons/xterm-color.png "$out/share/icons/hicolor/48x48/apps/xterm-color.png"
      cp icons/xterm-color.svg "$out/share/icons/hicolor/scalable/apps/xterm-color.svg"
      ${entryCheck ''"$out/share/applications/xterm.desktop"'' ''"$out/bin"'' ''"$out/share/icons/hicolor"''}
      ${xvfbStart xvfb}
      XAPPLRESDIR="$out/lib/X11/app-defaults" "$out/bin/xterm" -e /usr/bin/bash -c 'tty > "$1"; echo "$TERM" >> "$1"' sh "$W/xt.out" \
        > "$W/xterm.log" 2>&1 || { echo "FATAL: xterm failed:" >&2; head -5 "$W/xterm.log" >&2; exit 1; }
      ${chk ''cat "$W/xt.out" | tr '\n' ' ' '' "^/dev/pts/[0-9]+ xterm "}
      ${xvfbStop}
      ${chk ''"$out/bin/xterm" -version'' "^XTerm\\(412\\)$"}
    '';
  };

  # xclip (GPL-2.0-or-later): X selections from the command line. nixpkgs fetches the GitHub tag through fetchFromGitHub (NAR hash
  # sha256-mn1GNsYz.. of this tarball's tree); the tag tarball here, by its flat hash. No configure in the tag: autoreconf, as
  # nixpkgs. illumos declares POSIX iconv(3C) (char ** input) only under XPG6, the const char ** one otherwise: XPG6 for it. The check copies to the test Xvfb's CLIPBOARD and pastes it back.
  xclip = mkSrcPkg {
    pname = "xclip"; version = "0.13";
    src = fetch "https://github.com/astrand/xclip/archive/0.13.tar.gz" "ca5b8804e3c910a66423a882d79bf3c9450b875ac8528791fb60ec9de667f758";
    deps = [ world libx11 libxmu ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libxt libxext libsm libice ];
    nativeTools = autoreconfTools ++ [ pkgconf ] ++ hostTools;
    build = ''
      ${autoreconf}
      ./configure --prefix="$out" CFLAGS="-g -O2 -D_XOPEN_SOURCE=600 -D__EXTENSIONS__"
      gmake -j8; gmake install
      ${xvfbStart xvfb}
      printf 'solnix-clip' | "$out/bin/xclip" -selection clipboard -i
      ${chk ''"$out/bin/xclip" -selection clipboard -o'' "^solnix-clip$"}
      ${xvfbStop}
      ${chk ''"$out/bin/xclip" -version'' "^xclip version 0\\.13$"}
    '';
  };

  # xdotool (BSD-3-Clause): fake X input, window search and control (xdotool + libxdo), plain make, as nixpkgs. On SunOS its
  # platform.sh gives the GNU -soname spelling, which illumos ld takes. Its -std=c99 hides strdup, strcasecmp and fdopen in the
  # illumos headers (glibc shows them for its _GNU_SOURCE): __EXTENSIONS__. The man page needs pod2man: the store perl. The check
  # moves the test Xvfb's pointer and reads it back.
  xdotool = mkSrcPkg {
    pname = "xdotool"; version = "4.20260303.1";
    src = fetch "https://github.com/jordansissel/xdotool/archive/v4.20260303.1.tar.gz" "c1f971a384da588eb99ca0755fc4300316d49c1e612537e3f1de52215e104fa3";
    deps = [ world libx11 libxtst libxinerama libxkbcommon libxext libxi ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libxfixes ];
    nativeTools = [ pkgconf cli.perl ] ++ hostTools;
    build = ''
      gmake -j8 PREFIX="$out" INSTALLLIB="$out/lib/amd64" CC="$CC" WITHOUT_RPATH_FIX=1 CPPFLAGS=-D__EXTENSIONS__
      gmake install PREFIX="$out" INSTALLLIB="$out/lib/amd64" INSTALLMAN="$out/share/man" LDCONFIG=true
      ${xvfbStart xvfb}
      "$out/bin/xdotool" mousemove 123 45
      ${chk ''"$out/bin/xdotool" getmouselocation'' "^x:123 y:45 screen:0 "}
      ${xvfbStop}
      ${chk ''"$out/bin/xdotool" version'' "^xdotool version 4\\.20260303\\.1$"}
    '';
  };

  # wmctrl (GPL-2.0-or-later): EWMH window manager control. nixpkgs' URL (sites.google.com) now serves an HTML page; the same
  # tarball by its flat hash from Debian's archive (wmctrl_1.07.orig.tar.gz, sha256 = nixpkgs' hash). nixpkgs' 64-bit-data patch
  # (format-32 properties are longs). The check asks the test Xvfb, which runs no window manager, and gets wmctrl's refusal.
  wmctrl = mkSrcPkg {
    pname = "wmctrl"; version = "1.07";
    src = fetch "https://deb.debian.org/debian/pool/main/w/wmctrl/wmctrl_1.07.orig.tar.gz" "d78a1efdb62f18674298ad039c5cbdb1edb6e8e149bb3a8e3a01a4750aa3cca9";
    deps = [ world libx11 libxmu libxt libsm libice glib ]; linkDeps = [ xorgproto libxcb libxau libxdmcp libxext gtk.pcre2 ];
    nativeTools = [ pkgconf glib gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npPatch "wm/wmctrl/64-bit-data.patch" "7668990287712c72e91d431e844c62dd64045f34c079245c83bcc6c290252815"}
      ./configure --prefix="$out"
      gmake -j8; gmake install
      ${xvfbStart xvfb}
      ${chk ''"$out/bin/wmctrl" -m'' "Cannot get window manager info properties"}
      ${chk ''"$out/bin/wmctrl" -V'' "^1\\.07$"}
      ${xvfbStop}
    '';
  };

  # wl-clipboard (GPL-3.0-or-later): wl-copy/wl-paste, the Wayland clipboard from the command line (meson, as nixpkgs). No
  # memfd_create on illumos: its files.c falls back to tmpfile(). The check runs with no compositor and gets its connect refusal.
  wl-clipboard = mkSrcPkg {
    pname = "wl-clipboard"; version = "2.3.0";
    src = fetch "https://github.com/bugaevc/wl-clipboard/archive/v2.3.0.tar.gz" "b4dc560973f0cd74e02f817ffa2fd44ba645a4f1ea94b7b9614dacc9f895f402";
    deps = [ world wayland ]; linkDeps = [ wayland-protocols libffi ]; nativeTools = [ wayland ] ++ mesonTools;
    build = ''
      ${mesonBuild "-Dfishcompletiondir=share/fish/vendor_completions.d"}
      ${chk ''"$out/bin/wl-copy" --version'' "^wl-clipboard 2\\.3\\.0$"}
      mkdir -p "$W/xdg" && chmod 700 "$W/xdg"
      ${chk ''env -i XDG_RUNTIME_DIR="$W/xdg" WAYLAND_DISPLAY=solnix-none "$out/bin/wl-paste"'' "Failed to connect to a Wayland server"}
    '';
  };

  # libnotify (LGPL-2.1): desktop notifications over D-Bus (notify-send and libnotify), meson, as nixpkgs; no introspection, docs
  # or tests (they need GTK 4). The check runs notify-send with no session bus and gets GLib's D-Bus error.
  libnotify = mkSrcPkg {
    pname = "libnotify"; version = "0.8.8";
    src = fetch "https://download.gnome.org/sources/libnotify/0.8/libnotify-0.8.8.tar.xz" "23420ef619dc2cb5aebad613f4823a2fa41c07e5a1d05628d40f6ec4b35bfddd";
    deps = [ world glib gdk-pixbuf ]; linkDeps = [ gtk.pcre2 libffi zlib gtk.libpng gtk.libjpeg-turbo ];
    nativeTools = [ glib ] ++ mesonTools;
    build = ''
      export CHARSET=UTF-8
      ${mesonBuild "-Dtests=false -Dintrospection=disabled -Dman=false -Dgtk_doc=false -Ddocbook_docs=disabled"}
      ${chk ''"$out/bin/notify-send" --version'' "notify-send 0\\.8\\.8$"}
      ${chk ''env -i CHARSET=UTF-8 DBUS_SESSION_BUS_ADDRESS=unix:path=$W/no-bus "$out/bin/notify-send" solnix'' "(Failed to connect|Could not connect|Cannot connect)"}
    '';
  };
}
