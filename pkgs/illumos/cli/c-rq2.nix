# cli/c-rq2.nix -- the next batch of x86 queue leaves that are pure data or a self-contained install (recipes2 lane, 2026-12-10):
# cosmic-sound-theme (the COSMIC desktop sound theme, user-request) and man-pages-posix (the POSIX section man pages,
# user-request).  Both are a file install with no compiler step, so the in-build check reads the installed tree back.
# Versions are the queue's targets, from nixpkgs f4a03c0 (the pinned tranche).  A new file, so no served drv moves; x86
# only (null gtkMeson on aarch64 drops cosmic-sound-theme, which needs meson), as c-qnew7.nix.
{ base, mkSrcPkg, world, chk, hostTools, dropDocs, pkgconf, python3, gtkMeson, ... }:
let
  # the store meson/ninja farm the desktop recipes use (c-qnew7.nix's mesonTools); python3 is meson's interpreter
  mesonTools = [ gtkMeson.meson gtkMeson.samurai python3 pkgconf gtkMeson.gtkTools ] ++ hostTools;
in {
  # cosmic-sound-theme (CC-BY-SA-4.0): .oga sound files plus an index.theme, installed under share/sounds/COSMIC.  nixpkgs
  # builds it with meson+ninja; the project only runs configure_file + install_subdir, so there is nothing to compile.
  # The tag is epoch-<version>; the package version is 1.11.0 (the meson.build's internal version is the unrelated 1.2.0).
  cosmic-sound-theme = mkSrcPkg {
    pname = "cosmic-sound-theme"; version = "1.11.0";
    src = { url = "https://codeload.github.com/pop-os/cosmic-sound-theme/tar.gz/refs/tags/epoch-1.11.0";
            sha256 = "b523afe23c4b5bb58261156564b7527a1f719bc9b9917f9c6bd3c763d823291c"; };
    deps = [ world ]; nativeTools = mesonTools;
    build = ''
      meson setup _b --prefix="$out" --buildtype=release --wrap-mode=nodownload
      samu -C _b install
      ${dropDocs}
      # the theme descriptor and at least one sound file must land under share/sounds/COSMIC
      ${chk ''cat "$out/share/sounds/COSMIC/index.theme"'' "^Name=COSMIC$"}
      ${chk ''ls "$out/share/sounds/COSMIC/stereo/action/bell.oga"'' "bell\\.oga$"}
      # the .oga files are Ogg containers: the magic is "OggS" at byte 0 (a real file, not a stub the install left behind)
      ${chk ''od -An -c -N4 "$out/share/sounds/COSMIC/stereo/action/bell.oga"'' "O   g   g   S"}
    '';
  };
  # man-pages-posix (a permissive IEEE/The Open Group redistribution licence): the POSIX.1-2017 manual pages (sections
  # 0p, 1p, 3p).  The tarball ships a Makefile whose `install` target copies each manN/ dir under $prefix/share/man; no
  # compiler, so nativeTools is just the host tools (GNU make, install, tar).
  man-pages-posix = mkSrcPkg {
    pname = "man-pages-posix"; version = "2017a";
    src = { url = "https://mirrors.edge.kernel.org/pub/linux/docs/man-pages/man-pages-posix/man-pages-posix-2017-a.tar.xz";
            sha256 = "ce67bb25b5048b20dad772e405a83f4bc70faf051afa289361c81f9660318bc3"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      gmake install prefix="$out"
      ${dropDocs}
      # the three POSIX sections must be present, and a known page must be a real nroff source (a .TH line)
      ${chk ''ls -d "$out"/share/man/man0p "$out"/share/man/man1p "$out"/share/man/man3p'' "man3p$"}
      ${chk ''head -40 "$out/share/man/man1p/sed.1p"'' "^\\.TH "}
      ${chk ''ls "$out"/share/man/man3p/printf.3p 2>/dev/null || ls "$out"/share/man/man3p/fprintf.3p'' "printf\\.3p$"}
    '';
  };
}
