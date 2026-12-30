# apps/weston.nix -- Weston 15.0.1 (MIT), the reference Wayland compositor, as a headless test compositor: the headless
# backend with the pixman renderer, the kiosk and desktop shells, and weston-screenshooter (weston_capture_v1, served with
# --debug). It gives an EC2 host with no GPU a real Wayland display to run clients against and screenshot, which cosmic-comp
# cannot (its backends are kms, x11 and winit). No DRM, RDP, VNC, PipeWire or Wayland backend, no GL or Vulkan renderer, no
# Xwayland (cosmic-comp spawns its own), no libseat. The deps are nixpkgs' weston buildInputs minus those features.
# Departures from Linux: illumos has one monotonic clock, so CLOCK_MONOTONIC_RAW and _COARSE name it (and CLOCK_REALTIME_COARSE CLOCK_REALTIME); <linux/sync_file.h> is weston's own uapi copy (meson finds no system header), and the client
# dma-buf helper (shared/client-buffer-util.c, udmabuf) gets the two Linux uapi headers and a failing memfd_create() as a
# stub so weston-screenshooter builds; that path needs /dev/udmabuf, which illumos lacks, and the screenshooter uses wl_shm.
# The check starts the built weston headless with the kiosk shell on a socket in the build dir, then screenshots it.
{ base, world, graphics, gtk, inputStack, mkSrcPkg, hostTools, pkgconf, chk, mesonTools, mesonBuild, ... }:
let
  inherit (graphics) wayland wayland-protocols pixman libdrm libxkbcommon xkeyboard-config libffi libdisplay-info expat;
  inherit (gtk) cairo libpng libjpeg-turbo pango glib fontconfig freetype harfbuzz fribidi pcre2;
  inherit (base.nixChain) bzip2 brotli;
  inherit (inputStack) libinput libevdev mtdev libudev-solnix;
in
{
  weston = mkSrcPkg {
    pname = "weston"; version = "15.0.1";
    src = { url = "https://gitlab.freedesktop.org/wayland/weston/-/releases/15.0.1/downloads/weston-15.0.1.tar.xz";
            sha256 = "551d039bfb0c837ba5a4d027cdb8ee16bded0eedb789821f8025d8a64b791f6d"; };
    deps = [ world wayland pixman libxkbcommon libinput libevdev libdisplay-info cairo libpng pango glib fontconfig freetype ];
    linkDeps = [ wayland-protocols libffi libdrm mtdev libudev-solnix harfbuzz fribidi pcre2 expat base.zlib libjpeg-turbo bzip2 brotli ];
    nativeTools = [ wayland ] ++ mesonTools;
    build = ''
      # the client dma-buf helper's Linux uapi headers: types only, its /dev/udmabuf open fails at run time
      mkdir -p "$W/inc/linux"
      printf '#include <stdint.h>\n#include <sys/ioccom.h>\nstruct dma_buf_sync { uint64_t flags; };\n#define DMA_BUF_SYNC_READ 1\n#define DMA_BUF_SYNC_WRITE 2\n#define DMA_BUF_SYNC_START 0\n#define DMA_BUF_SYNC_END 4\n#define DMA_BUF_IOCTL_SYNC _IOW(0x62, 0, struct dma_buf_sync)\n' > "$W/inc/linux/dma-buf.h"
      printf '#include <stdint.h>\n#include <sys/ioccom.h>\nstruct udmabuf_create { uint32_t memfd; uint32_t flags; uint64_t offset; uint64_t size; };\n#define UDMABUF_FLAGS_CLOEXEC 1\n#define UDMABUF_CREATE _IOW(0x75, 0x42, struct udmabuf_create)\n' > "$W/inc/linux/udmabuf.h"
      # its udmabuf path also makes a sealed memfd: a stub that fails with ENOSYS, so that path gives up at once
      printf '#include <errno.h>\n#define MFD_CLOEXEC 1\n#define MFD_ALLOW_SEALING 2\n#define F_ADD_SEALS 1033\n#define F_SEAL_SHRINK 2\nstatic inline int memfd_create(const char *n, unsigned f) { (void)n; (void)f; errno = ENOSYS; return -1; }\n' >> "$W/inc/linux/udmabuf.h"
      printf '#include <limits.h>\n' > "$W/inc/linux/limits.h"
      # weston's own sync_file uapi copy includes these two
      printf '#include <sys/ioccom.h>\n' > "$W/inc/linux/ioctl.h"
      printf '#include <stdint.h>\ntypedef uint8_t __u8; typedef uint32_t __u32; typedef int32_t __s32; typedef uint64_t __u64;\n' > "$W/inc/linux/types.h"
      # forkpty(3C) is in illumos libc; there is no libutil
      grep -q "find_library('util')" clients/meson.build || { echo "FATAL: anchor clients/meson.build libutil" >&2; exit 1; }
      sed -i "/find_library('util')/d" clients/meson.build
      # posix_fallocate(3C) on the runtime dir's tmpfs fails with EINVAL, so shm pools use ftruncate (libwayland does the same)
      grep -q "'initgroups', 'posix_fallocate'," meson.build || { echo "FATAL: anchor meson.build posix_fallocate" >&2; exit 1; }
      sed -i "s/'initgroups', 'posix_fallocate',/'initgroups',/" meson.build
      # the shells find libexec_weston through install_rpath $ORIGIN, which would make mk-src-pkg rewrite their RUNPATH (and
      # .dynstr has no room for that): name the module dir by its store path instead
      for f in kiosk-shell/meson.build desktop-shell/meson.build; do
        grep -q "install_rpath: '\$ORIGIN'" $f || { echo "FATAL: anchor $f install_rpath" >&2; exit 1; }
        sed -i "s|install_rpath: '\$ORIGIN'|install_rpath: '$out/lib/amd64/weston'|" $f
      done
      ${mesonBuild ("-Dbackend-drm=false -Dbackend-headless=true -Dbackend-pipewire=false -Dbackend-rdp=false -Dbackend-vnc=false"
        + " -Dbackend-wayland=false -Dbackend-x11=false -Dbackend-default=headless -Drenderer-gl=false -Drenderer-vulkan=false"
        + " -Dxwayland=false -Dsystemd=false -Dremoting=false -Dpipewire=false -Dshell-desktop=true -Dshell-kiosk=true"
        + " -Dshell-ivi=false -Dshell-lua=false -Ddeprecated-shell-fullscreen=false -Dcolor-management-lcms=false"
        + " -Dimage-jpeg=false -Dimage-webp=false -Dtools=[] -Ddemo-clients=false -Dsimple-clients=shm -Dtests=false -Ddoc=false"
        + " -Ddeprecated-screenshare=false -Dperfetto=false -Dwcap-decode=false"
        + " \"-Dc_args=-D__EXTENSIONS__ -D_XPG4_2 -Dprogram_invocation_short_name=getprogname() -DCLOCK_MONOTONIC_RAW=CLOCK_MONOTONIC -DCLOCK_MONOTONIC_COARSE=CLOCK_MONOTONIC -DCLOCK_REALTIME_COARSE=CLOCK_REALTIME -include alloca.h -Wno-override-init -I$W/inc\" '-Dc_link_args=-lsocket -lnsl'")}
      ${chk ''"$out/bin/weston" --version'' "^weston 15\\.0\\.1$"}
      # a headless session: kiosk shell, a socket under $W/xdg, then one screenshot through weston_capture_v1
      mkdir -p "$W/xdg" && chmod 700 "$W/xdg"
      env -i XDG_RUNTIME_DIR="$W/xdg" XKB_CONFIG_ROOT=${xkeyboard-config}/share/X11/xkb "$out/bin/weston" --backend=headless \
        --renderer=pixman --shell=kiosk --socket=wl-chk --idle-time=0 --debug --width=320 --height=240 > "$W/weston.log" 2>&1 &
      _wp=$!
      for _i in $(seq 1 100); do [ -S "$W/xdg/wl-chk" ] && break; sleep 0.2; done
      [ -S "$W/xdg/wl-chk" ] || { echo "FATAL: weston did not start" >&2; cat "$W/weston.log" >&2; exit 1; }
      (cd "$W" && env -i XDG_RUNTIME_DIR="$W/xdg" WAYLAND_DISPLAY=wl-chk "$out/bin/weston-screenshooter") > "$W/shot.log" 2>&1 || true
      kill $_wp 2>/dev/null || true; wait $_wp 2>/dev/null || true
      ls "$W"/wayland-screenshot-*.png > /dev/null 2>&1 || { echo "FATAL: no screenshot" >&2; cat "$W/shot.log" "$W/weston.log" >&2; exit 1; }
      echo "CHECK-OK: headless screenshot $(ls "$W"/wayland-screenshot-*.png)" >&2
    '';
  };
}
