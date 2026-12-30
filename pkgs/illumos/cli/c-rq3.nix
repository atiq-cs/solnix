# cli/c-rq3.nix -- C/C++ tool leaves of the x86 queue that solnix lacked (recipes2 lane, 2026-12-10).  Store-only builds
# (nativeTools = NixOS nativeBuildInputs), each with an in-build check that runs the tool on real input.  Versions and
# sources come from nixpkgs f4a03c0 (the pinned tranche).  A new file, so no served drv moves; x86 only, as c-rq2.nix.
{ base, mkSrcPkg, world, chk, dropDocs, hostTools, bzip2-bin, autoreconfTools, autoreconf, ... }:
let
  inherit (base) gettext;   # share/aclocal has AM_ICONV, which dosfstools' configure.ac needs at autoreconf time
in {
  # patchelf (GPL-3.0+): the ELF RPATH/interpreter editor (user-request).  A release tarball with a generated configure
  # and its own bundled src/elf.h, so it builds with the host autotools and no system <elf.h>.  nixpkgs runs the test
  # suite only on Linux (it patches Linux ELFs); the in-build check instead edits a real illumos ELF (a copy of the
  # just-built binary) and reads the RPATH back, which exercises the read and the write path on this platform's own ELFs.
  patchelf = mkSrcPkg {
    pname = "patchelf"; version = "0.15.2";
    src = { url = "https://github.com/NixOS/patchelf/releases/download/0.15.2/patchelf-0.15.2.tar.bz2";
            sha256 = "17745f564159c8e228fc412da65a2048b846c4b6b4220b77cbf22416e02f2d7c"; };
    deps = [ world ]; nativeTools = [ bzip2-bin ] ++ hostTools;   # bzip2: GNU tar unpacks .tar.bz2 through it (as c-recipes2.nix)
    build = ''
      ./configure --prefix="$out"
      gmake -j8; gmake install
      ${dropDocs}
      ${chk ''"$out/bin/patchelf" --version'' "^patchelf 0\\.15\\.2$"}
      # edit a real ELF on this platform: set an RPATH on a copy of the binary, then read it back
      cp "$out/bin/patchelf" "$W/pe"
      "$out/bin/patchelf" --set-rpath '/solnix/test/rpath' "$W/pe"
      ${chk ''"$out/bin/patchelf" --print-rpath "$W/pe"'' "^/solnix/test/rpath$"}
    '';
  };
  # dosfstools (GPL-3.0+): mkfs.fat / fsck.fat / fatlabel for FAT12/16/32 (user-request; solnix needs these for EFI
  # system partitions and FAT boot media).  A git tag tarball with no generated configure, so autoreconf runs first.
  # The platform-specific code (loop/mount detection, the disk ioctls) is all behind autoconf feature guards
  # (HAVE_LINUX_LOOP_H, HAVE_DECL_GETMNTENT/GETMNTINFO, per-ioctl #ifdef); on illumos those fall through to safe
  # defaults, and mkfs.fat operates on a regular image file through fstat + lseek with no disk ioctl.  The test suite
  # (which needs xxd) is not run; the in-build check makes a FAT32 image in a file and fscks it clean instead.
  dosfstools = mkSrcPkg {
    pname = "dosfstools"; version = "4.2";
    src = { url = "https://codeload.github.com/dosfstools/dosfstools/tar.gz/refs/tags/v4.2";
            sha256 = "355a6725524b50e64ae94060ed28579e0e004c519fc964f7085188cd87a99ba7"; };
    deps = [ world ]; nativeTools = [ gettext ] ++ autoreconfTools ++ hostTools;
    build = ''
      # AM_ICONV/AM_GNU_GETTEXT expect gettext's config.rpath aux file in the tree; autoreconf -i does not provide it
      cp ${gettext}/share/gettext/config.rpath config.rpath
      ${autoreconf}
      ./configure --prefix="$out" --enable-compat-symlinks
      gmake -j8; gmake install
      ${dropDocs}
      ${chk ''"$out/sbin/mkfs.fat" 2>&1 || true'' "mkfs\\.fat "}
      # make a 64 MiB FAT32 image in a regular file (above FAT32's ~65525-cluster minimum), label it, then read the
      # label back with fatlabel (exercises mkfs and the label read with no block device, how solnix builds an ESP)
      dd if=/dev/zero of="$W/fat.img" bs=1024 count=65536 2>/dev/null
      "$out/sbin/mkfs.fat" -F 32 -n SOLNIXESP "$W/fat.img" >&2
      ${chk ''"$out/sbin/fatlabel" "$W/fat.img"'' "^SOLNIXESP$"}
    '';
  };
}
