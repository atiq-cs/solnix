# pkgs.solnix.drm_info: drm_info (emersion/drm_info v2.6.0), a read-only DRM
# topology dumper.  Given a DRM node path it prints the driver, its
# capabilities, the connectors and their status and EDID, the encoders, the
# CRTCs and the planes, without ever setting a mode.  It complements modetest
# (pkgs.solnix.libdrm-tests) for reading the dGPU's HDMI connector state
# without touching the display (docs/lixi-dgpu-hdmi-probe.md):
# `drm_info /dev/dri/card1`.
#
# v2.6.0, not the current v2.7.0: v2.7.0 requires libdrm >= 2.4.122 (it uses
# drm_fourcc.h #defines newer than the system libdrm and, with
# --wrap-mode=nodownload, cannot fetch the subproject that would supply them),
# and solnix's libdrm is 2.4.120.  v2.6.0 requires only >= 2.4.115, so it
# builds against the system libdrm with no subproject.
#
# Portability: with a path argument drm_info opens the node with open(2)
# directly (json.c node_info), not through drmOpenByName, so it needs no sysfs
# or a fixed DRM major (unlike modetest's -M form, which does not work on
# illumos).  Run WITHOUT a path it falls back to drmGetDevices enumeration,
# which is not reliable on illumos; always pass a node path.  The one Linux-only
# read (/proc/sys/kernel/tainted) fails gracefully.  The KMS ioctls it issues
# (drmModeGetResources, drmModeGetConnector, GETPROPBLOB for EDID) are the ones
# the nouveau port forwards to the drm core; they return the display engine's
# state only when nouveau ran full KMS (nouveau.conf modeset=1), not headless
# (modeset=2, the default).
#
# NB: not yet built on an illumos host; ORCH builds the slice on lixi.  modetest
# already reads the connectors and EDID read-only (-D /dev/dri/card1 -c), so if
# this build fights illumos it can be dropped without losing the probe.
{ mkSrcPkg, pkgconf, meson, samurai, libdrm, json_c, python3 }:
mkSrcPkg {
  pname = "drm_info"; version = "2.6.0";
  src = { url = "https://gitlab.freedesktop.org/emersion/drm_info/-/archive/v2.6.0/drm_info-v2.6.0.tar.gz";
          sha256 = "34130d63b8ec7c75f437a1ac0d444195d8510333e80721d7e0e10e751c298970"; };
  deps = [ libdrm json_c ];
  build = ''
    export PATH="${pkgconf}/bin:${meson}/bin:${samurai}/bin:${python3}/bin:$PATH" PYTHONDONTWRITEBYTECODE=1
    export PKG_CONFIG_PATH="${libdrm}/lib/amd64/pkgconfig:${json_c}/lib/amd64/pkgconfig"
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload \
      -Dman-pages=disabled -Dc_args=-D__EXTENSIONS__
    samu -C _b -j16
    samu -C _b install
    [ -x "$out/bin/drm_info" ] || { echo "FATAL: no drm_info binary" >&2; exit 1; }
    /usr/bin/elfdump -d "$out/bin/drm_info" | grep -q 'NEEDED.*libdrm.so.2' || { echo "FATAL: drm_info does not link libdrm.so.2" >&2; exit 1; }
    /usr/bin/elfdump -d "$out/bin/drm_info" | grep -q 'NEEDED.*libjson-c.so' || { echo "FATAL: drm_info does not link json-c" >&2; exit 1; }
  '';
}
