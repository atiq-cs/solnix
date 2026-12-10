# cli/c-rq3.nix -- C/C++ tool leaves of the x86 queue that solnix lacked (recipes2 lane, 2026-12-10).  Store-only builds
# (nativeTools = NixOS nativeBuildInputs), each with an in-build check that runs the tool on real input.  Versions and
# sources come from nixpkgs f4a03c0 (the pinned tranche).  A new file, so no served drv moves; x86 only, as c-rq2.nix.
{ base, mkSrcPkg, world, chk, dropDocs, hostTools, bzip2-bin, ... }:
{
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
}
