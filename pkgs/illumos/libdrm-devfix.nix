# pkgs.solnix.libdrm-devfix: graphics/libs.nix's libdrm 2.4.120 (the same source, its three illumos patches and its
# meson flags) plus ./patches/libdrm-2.4.120-illumos-devnum.patch, and only its libdrm.so.2, for nvrun to put first on
# LD_LIBRARY_PATH_64.  The shared libdrm reads every solnix DRM minor's instance field as 0 (sys/sysmacros.h's
# SVR3 major() and minor() replace sys/mkdev.h's), so drmGetDevices2 lists only card0 and renderD128, and NVK finds
# no GPU at card1 (a hybrid laptop's dGPU, i915 being card0).  The fix belongs in libdrm itself, which moves every
# package that links it (a world wave, floki HOLD-next-wave.md nvbe1); this leaf carries it to nvrun's programs
# before then.  Delete this file, its default.nix line and nvrun's LD_LIBRARY_PATH_64 when that libdrm is served.
#
# NB: the .so stands in for the shared libdrm inside Mesa and NVK, so it must be the same ABI: one source, the same
# patches in the same order, the same meson flags; the only change is the devnum patch, which touches no struct or
# signature.  It lives outside ./graphics because every COSMIC build takes ./graphics as a source.
{ mkSrcPkg, pkgconf, meson, samurai, gnupatch ? null }:
mkSrcPkg {
  pname = "libdrm-devfix"; version = "2.4.120";
  src = { url = "https://dri.freedesktop.org/libdrm/libdrm-2.4.120.tar.xz";
          sha256 = "3bf55363f76c7250946441ab51d3a6cc0ae518055c0ff017324ab76cdefb327a"; };
  build = ''
    ${if gnupatch == null then "" else "export PATH=${gnupatch}/bin:$PATH"}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-ioctl.patch}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-device.patch}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-fd-pciinfo.patch}
    patch -p1 < ${./patches/libdrm-2.4.120-illumos-devnum.patch}
    # the fix, checked against this xf86drm.c, with the negative control (./libdrm-devnum-test.c)
    sed -n '/^#undef major$/,/^#define makedev(a, b)/p' xf86drm.c > devnum.h
    [ "$(grep -c . devnum.h)" = 6 ] || { echo "FATAL: the devnum patch's block is not in xf86drm.c" >&2; exit 1; }
    $CC -D__EXTENSIONS__ -I. -o devnum-test ${./libdrm-devnum-test.c} && ./devnum-test \
      || { echo "FATAL: libdrm-devnum-test: a solnix DRM minor does not decode" >&2; exit 1; }
    $CC -D__EXTENSIONS__ -DDEVNUM_NEG -o devnum-neg ${./libdrm-devnum-test.c} && ./devnum-neg \
      || { echo "FATAL: libdrm-devnum-test's negative control passed: the test cannot see the bug" >&2; exit 1; }
    # graphics/tools.nix mesonBuild's setup, installed to a staging prefix: only the library goes in $out, so
    # nothing builds against it (no headers, no .pc)
    export PATH="${pkgconf}/bin:${meson}/bin:${samurai}/bin:$PATH" PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$PWD/_inst" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
      -Dintel=disabled -Dradeon=disabled -Damdgpu=disabled -Dnouveau=disabled -Dvmwgfx=disabled -Dfreedreno=disabled \
      -Dvc4=disabled -Detnaviv=disabled -Dcairo-tests=disabled -Dman-pages=disabled -Dvalgrind=disabled -Dtests=false \
      -Dudev=false -Dc_args=-D__EXTENSIONS__
    samu -C _b -j16
    samu -C _b install
    mkdir -p "$out/lib/amd64"
    cp "$(readlink -f _inst/lib/amd64/libdrm.so.2)" "$out/lib/amd64/libdrm.so.2"
    chmod 0555 "$out/lib/amd64/libdrm.so.2"
  '';
}
