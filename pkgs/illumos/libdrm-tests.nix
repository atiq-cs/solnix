# pkgs.solnix.libdrm-tests: libdrm's modetest (tests/modetest), the KMS test-pattern tool, so the
# first picture on an NVIDIA port needs no compositor. Same source and illumos patches as
# graphics/libs.nix's libdrm, plus ../patches/libdrm-2.4.120-illumos-modetest.patch, linked
# against its own static libdrm: the shared libdrm everyone links is not touched.
#
# It lives outside ./graphics on purpose: every COSMIC build takes ./graphics as a source
# (graphics/cosmic.nix `fixups = ./.`), so a new file there rebuilds all of COSMIC.
#
# The modetest patch: upstream 2.4.120's -D is a PCI bus id to drmOpen, not a path, and drmOpen's
# search (card0..63) mknods each name with Linux's DRM major 226 when run as root. With it, -D
# /dev/dri/cardN opens that node, and no drmOpen path creates a node on illumos.
{ mkSrcPkg, pkgconf, gnupatch ? null, meson, samurai }:
mkSrcPkg {
  pname = "libdrm-tests"; version = "2.4.120";
  src = { url = "https://dri.freedesktop.org/libdrm/libdrm-2.4.120.tar.xz";
          sha256 = "3bf55363f76c7250946441ab51d3a6cc0ae518055c0ff017324ab76cdefb327a"; };
  build = ''
    ${if gnupatch == null then "" else "export PATH=${gnupatch}/bin:$PATH"}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-ioctl.patch}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-device.patch}
    patch -p1 < ${./graphics/patches/libdrm-2.4.120-illumos-fd-pciinfo.patch}
    patch -p1 < ${./patches/libdrm-2.4.120-illumos-modetest.patch}
    export PATH="${pkgconf}/bin:${meson}/bin:${samurai}/bin:$PATH" PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true \
      -Ddefault_library=static -Dintel=disabled -Dradeon=disabled -Damdgpu=disabled -Dnouveau=disabled -Dvmwgfx=disabled \
      -Dfreedreno=disabled -Dvc4=disabled -Detnaviv=disabled -Dcairo-tests=disabled -Dman-pages=disabled -Dvalgrind=disabled \
      -Dtests=true -Dudev=false -Dc_args=-D__EXTENSIONS__
    samu -C _b -j16 tests/modetest/modetest
    mkdir -p "$out/bin" && cp _b/tests/modetest/modetest "$out/bin/modetest" && chmod 0555 "$out/bin/modetest"
    "$out/bin/modetest" -h 2>&1 | grep -q 'use the given device' || { echo "FATAL: modetest -h" >&2; exit 1; }
    # the patch is in: -D <path> opens exactly that path (here a missing one), no bus-id search
    if "$out/bin/modetest" -D /nonexistent/card9 -c > mt.out 2>&1; then echo "FATAL: modetest opened a missing node" >&2; exit 1; fi
    grep -q "failed to open '/nonexistent/card9'" mt.out || { cat mt.out >&2; echo "FATAL: modetest -D <path> did not open the path" >&2; exit 1; }
  '';
}
