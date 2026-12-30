# cli/c-dd1-emacs.nix -- the TLS stack GNU Emacs needs, for the maintainer's nix-config (lane dd1, 2026-11-18): nettle here; GnuTLS
# and emacs follow (GnuTLS waits on a B18 allowlist review of two upstream test keys). drv pnames and versions are the x86 queue jobs'. Sources and flags are nixpkgs
# f4a03c0's, pinned by sha256 (equal to nixpkgs' flat hashes, measured). A new file, so no served drv moves; x86 only, as ./c-dd1.nix.
{ mkSrcPkg, world, chk, hostTools, gnum4, gmp6, ncurses, zlib, ... }:
{
  # nettle (LGPL-3.0-or-later or GPL-2.0-or-later): the low-level crypto library GnuTLS uses, as nixpkgs (--enable-fat). Its
  # solaris arm sets libdir lib/64; the store layout is lib/amd64. Check: sha256 of "abc" through nettle-hash, and a hogweed link.
  nettle = mkSrcPkg {
    pname = "nettle"; version = "3.10.2";
    src = { url = "https://ftpmirror.gnu.org/gnu/nettle/nettle-3.10.2.tar.gz"; sha256 = "fe9ff51cb1f2abb5e65a6b8c10a92da0ab5ab6eaf26e7fc2b675c45f1fb519b5"; };
    deps = [ world gmp6 ]; nativeTools = [ gnum4 ] ++ hostTools;
    # configure's LSH_RPATH_INIT tests a fixed list of candidate run-path dirs (it adds none that do not exist): config.log names them
    hostPathAllow = "^[0-9]+:configure:[0-9]+: checking (/usr/local/lib|/usr/gnu/lib|/opt/gnu/lib)$";
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-fat --disable-documentation \
        CPPFLAGS="-I${gmp6}/include" LDFLAGS="-L${gmp6}/lib/amd64"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      ${chk ''printf abc | "$out/bin/nettle-hash" -a sha256'' "ba7816bf ?8f01cfea ?414140de ?5dae2223 ?b00361a3 ?96177a9c ?b410ff61 ?f20015ad"}
      ls "$out/lib/amd64/libhogweed.so.6" "$out/lib/amd64/pkgconfig/nettle.pc" > /dev/null
    '';
  };

  # emacs-nox (GPL-3.0-or-later): terminal GNU Emacs (no X/GTK), the maintainer's editor.  emacs
  # 30.2 names illumos through its `solaris` opsys (configure.ac), which sets the right
  # LIBS_SYSTEM=-lsocket -lnsl.  Built nox: --with-x-toolkit=no --without-x and every image/
  # sound/IPC/TLS option off, so the heavy GTK/cairo/image/gnutls closure never enters.  The
  # portable dumper (--with-dumping=pdumper, the default since emacs 27) runs temacs on the
  # builder to write emacs.pdmp; no unexec, which illumos never supported.  native-compilation
  # off (it needs libgccjit, a later want); bignums use the bundled mini-gmp (--without-libgmp,
  # so no gmp in the runtime closure).  MAKEINFO=no skips the texinfo manuals.  -D__EXTENSIONS__:
  # emacs' process and terminal code uses the XPG/__EXTENSIONS__-gated struct members on illumos.
  emacs-nox = mkSrcPkg {
    pname = "emacs-nox"; version = "30.2";
    src = { url = "https://ftpmirror.gnu.org/gnu/emacs/emacs-30.2.tar.xz";
            sha256 = "b3f36f18a6dd2715713370166257de2fae01f9d38cfe878ced9b1e6ded5befd9"; };
    deps = [ world ncurses zlib ];
    nativeTools = hostTools;
    build = ''
      # emacs' configure finds illumos' inotify (sys/inotify.h + inotify_init are present), so it
      # compiles src/inotify.c, whose inotify_callback() calls ioctl(fd, FIONREAD, ...).  On illumos
      # FIONREAD lives in <sys/filio.h>, which inotify.c does not include (it includes only
      # <sys/ioctl.h>, where Linux declares it); add the header so the file-notification backend builds.
      grep -q '<sys/filio.h>' src/inotify.c \
        || sed -i 's|#include <sys/ioctl.h>|#include <sys/ioctl.h>\n#include <sys/filio.h> /* FIONREAD on illumos */|' src/inotify.c
      CFLAGS="-O2 -D__EXTENSIONS__" ./configure --prefix="$out" \
        --with-x-toolkit=no --without-x --without-ns --with-dumping=pdumper \
        --without-sound --without-dbus --without-gsettings --without-gconf --without-selinux \
        --without-gnutls --without-xml2 --without-libgmp --without-native-compilation \
        --without-harfbuzz --without-cairo --without-gpm --without-xpm --without-png \
        --without-jpeg --without-gif --without-tiff --without-lcms2 --without-rsvg \
        --without-webp --without-imagemagick --without-mailutils --disable-build-details \
        MAKEINFO=no
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      # emacs records its source directory itself, where no compiler flag reaches: as a C string in
      # the binary (PATH_DUMPLOADSEARCH; temacs loads lisp/ from it to dump, so it must be the real
      # directory until then) and as dump-time state in the pdmp (source-directory, the directories
      # temacs ran in).  Map the build dir to /build there too, as the prefix map does for compiler
      # output (gate B8); nixpkgs' emacs says /build/source/ the same way.  The replacement is as
      # long as the original because the pdmp holds each string by offset and size.  The checks
      # below then run the rewritten pair.
      LC_ALL=C sed -i 's|/var/tmp/srcpkg-|/build/./srcpkg-|g' \
        "$out/bin/emacs-30.2" "$out"/libexec/emacs/30.2/*/emacs-*.pdmp
      if grep -rlaF "$W" "$out"; then echo "FATAL: the files above still name $W" >&2; exit 1; fi
      # the TTY emacs loads its own pdmp and runs a trivial batch form to prove the dump is good
      ${chk ''"$out/bin/emacs" --version'' "^GNU Emacs 30\\.2"}
      ${chk ''"$out/bin/emacs" -Q --batch --eval '(princ (+ 40 2))' '' "^42$"}
      ls "$out/libexec/emacs/30.2/"*"/emacs-"*".pdmp" > /dev/null || { echo "FATAL: no emacs pdmp (dump failed)" >&2; exit 1; }
    '';
  };
}
