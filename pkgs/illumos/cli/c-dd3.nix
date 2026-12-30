# cli/c-dd3.nix -- the VA-API and VDPAU userland the maintainer's nix-config installs (dd3, 2026-11-18): libva, libva-utils (vainfo)
# and vdpauinfo. Each drv's pname and version are the x86 queue job's (pname, target). A new file, so no served drv moves; x86 only (null
# gtkMeson on aarch64 drops it), as c-qnew7.nix. Store-only builds (nativeTools), each with an in-build check that runs it. Sources pinned
# by sha256 (equal to nixpkgs' hash where nixpkgs has the same version: libva-utils, vdpauinfo).
# No VA-API driver exists for illumos (intel-media-driver needs the i915 media-engine uapi the solnix port lacks; dd3 MAPPING.tsv), so
# vainfo finds no backend and vdpauinfo none either: the checks prove the tools load and report that, not that video decodes.
{ base, mkSrcPkg, world, chk, hostTools, gnupatch, python3, bzip2-bin, gtkMeson, graphics, libx11, libxext, libxfixes, libxcb, libxau,
  libxdmcp, libvdpau, autoreconfTools, autoreconf, ... }:
let
  inherit (base) pkgconf;
  inherit (graphics) libdrm wayland wayland-protocols libffi;
  # meson projects: desktop/gtk's served meson 1.10.2 and samurai (c-qnew7.nix's mesonBuild, without meson test: neither has a suite
  # that runs without a display or driver)
  mesonTools = [ gtkMeson.meson gtkMeson.samurai python3 pkgconf gtkMeson.gtkTools ] ++ hostTools;
  mesonBuild = flags: ''
    export PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true ${flags}
    samu -C _b -j''${NIX_BUILD_CORES:-4}
    samu -C _b install
  '';
  xDeps = [ libx11 libxext libxfixes libxcb ];
  xLink = [ base.xorgproto libxau libxdmcp ];
in rec {
  # libva (MIT): the VA-API library and its DRM, X11 and Wayland back ends, as nixpkgs (no GLX: solnix Mesa has none, -Dwith_glx=no;
  # nixpkgs builds libva-glx against libGL). Drivers from /run/opengl-driver/lib/dri, nixpkgs' mesa.driverLink. libva.syms only
  # hides vaCreateSurfaces_0_32_0, which a gas .symver line aliases to vaCreateSurfaces@VA_API_0.32.0 for binaries linked against
  # libva 0.32 (2011). illumos ld cannot version a .symver alias (version-script-mapfile.sh refuses them) and no such binary exists
  # here, so the alias takes the _WIN32 path (none) and meson's version-script probe fails as it does on illumos: plain exports.
  libva = mkSrcPkg {
    pname = "libva"; version = "2.24.1";
    src = { url = "https://codeload.github.com/intel/libva/tar.gz/refs/tags/2.24.1";
            sha256 = "0b4a3649ee8d683b9cce2ef094df4fb039d276c0cef7e49337c43d3b297b9f42"; };
    deps = [ world libdrm wayland ] ++ xDeps; linkDeps = [ wayland-protocols libffi ] ++ xLink;
    nativeTools = [ wayland ] ++ mesonTools;   # wayland: its wayland-scanner, which the pc file names
    build = ''
      grep -q '^#if !defined(_WIN32)$' va/va_compat.c || { echo "FATAL: libva: va_compat.c .symver guard anchor" >&2; exit 1; }
      sed -i 's/^#if !defined(_WIN32)$/#if !defined(_WIN32) \&\& !defined(__sun)/' va/va_compat.c
      ${mesonBuild "-Ddriverdir=/run/opengl-driver/lib/dri -Dwith_x11=yes -Dwith_glx=no -Dwith_wayland=yes -Ddisable_drm=false -Denable_docs=false"}
      for l in libva libva-drm libva-x11 libva-wayland; do [ -f "$out/lib/amd64/$l.so.2" ] || { echo "FATAL: libva: no $l.so.2" >&2; exit 1; }; done
      /usr/bin/elfdump -s -N .dynsym "$out/lib/amd64/libva.so.2" | grep -qE ' vaInitialize$' || { echo "FATAL: libva exports no vaInitialize" >&2; exit 1; }
      # no driver exists: vaInitialize on a render-node-less DRM fd fails cleanly, and the version query needs no device
      cat > "$W/t.c" <<'TPROG'
#include <va/va.h>
#include <va/va_drm.h>
#include <stdio.h>
#include <fcntl.h>
int main(void){ int fd = open("/dev/null", O_RDWR); VADisplay d = vaGetDisplayDRM(fd); int ma = 0, mi = 0;
VAStatus s = d ? vaInitialize(d, &ma, &mi) : VA_STATUS_ERROR_INVALID_DISPLAY;
printf("va %d.%d init-fails %d\n", VA_MAJOR_VERSION, VA_MINOR_VERSION, s != VA_STATUS_SUCCESS); return 0; }
TPROG
      "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" -lva -lva-drm -Wl,-R,"$out/lib/amd64" -o "$W/t"
      ${chk ''LIBVA_DRIVERS_PATH="$W" "$W/t"'' "^va 1\\.[0-9]+ init-fails 1$"}
    '';
  };

  # libva-utils (MIT): vainfo and the decode/encode/putsurface samples, as nixpkgs. The check runs vainfo on a device that is no DRM
  # node (/dev/null): it loads libva-drm and reports that it cannot open a display there.
  libva-utils = mkSrcPkg {
    pname = "libva-utils"; version = "2.24.0";
    src = { url = "https://codeload.github.com/intel/libva-utils/tar.gz/refs/tags/2.24.0";
            sha256 = "bf959a1ced3cde8176a7ff50ad358ee98e93301ac068581a8b2617c5b83afcb3"; };
    deps = [ world libva libdrm wayland ] ++ xDeps; linkDeps = [ wayland-protocols libffi ] ++ xLink;
    nativeTools = mesonTools;
    build = ''
      ${mesonBuild "-Ddrm=true -Dx11=true -Dwayland=true -Dtests=false"}
      [ -x "$out/bin/vainfo" ] || { echo "FATAL: libva-utils: no vainfo" >&2; exit 1; }
      ${chk ''LIBVA_DRIVERS_PATH="$W" "$out/bin/vainfo" --display drm --device /dev/null'' "^Failed to a DRM display for the given device$"}
    '';
  };

  # vdpauinfo (MIT): VDPAU's capability query. Autotools tag tarball (autoreconf), C++ over libvdpau + libX11, as nixpkgs.
  vdpauinfo = mkSrcPkg {
    pname = "vdpauinfo"; version = "1.5";
    src = { url = "https://gitlab.freedesktop.org/vdpau/vdpauinfo/-/archive/1.5/vdpauinfo-1.5.tar.bz2";
            sha256 = "b8eb3fafc3b0ecabd2a58d4d843d80f83e10b3a89625ee1f6467d58fa9c8882c"; };
    deps = [ world libvdpau libx11 ]; linkDeps = [ libxext libxcb ] ++ xLink;
    nativeTools = [ bzip2-bin pkgconf ] ++ autoreconfTools ++ hostTools;
    build = ''
      ${autoreconf}
      ./configure --prefix="$out"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      # no X server: it loads libvdpau and libX11, says so and exits non-zero
      ${chk ''DISPLAY=:solnix-none "$out/bin/vdpauinfo"'' "cannot connect to X server :solnix-none"}
    '';
  };
}
