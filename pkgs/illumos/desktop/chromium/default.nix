# desktop/chromium/ -- the start of the ungoogled-chromium port (chr1): gn, and the pinned sources.
# Its own directory, so no existing out moves: nothing outside this file reads it (desktop/gtk and graphics/ are
# hashed whole by some recipes; wave11 lesson). The plan, the stages and the decision points are in
# docs/chromium-illumos.md.
{ mkSrcPkg, ninja, python3, cmake, gnupatch, clang-wrapper, browserInputs ? null }:
let
  # The Chromium release, and the ungoogled-chromium tag built on it.  157.0.8103.78, not the queue's .38: FreeBSD's port
  # shipped .78 (freebsd-ports b4fabcfcf, 2026-11-13), and its tested patch set is the base of our illumos arm.
  chromiumVersion = "157.0.8103.78";
  ungoogledTag = "${chromiumVersion}-1";
in rec {
  # S0: libc++ and libc++abi from the llvm-project release the served clang-wrapper is (23.1.4), ./libcxx.nix.
  libcxx = import ./libcxx.nix {
    inherit mkSrcPkg cmake ninja python3 gnupatch clang-wrapper; version = "23.1.4";
    src = { url = "https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.4/llvm-project-23.1.4.src.tar.xz";
            sha256 = "819ecf7351f1a66f76b2d701d8942faaf5faeb324cb90c9d5b090de142434bb2"; };
  };

  # gn at the revision chromium 157.0.8103.38's DEPS pins (gn_version). gn.googlesource.com's +archive tarballs are
  # not byte-stable (two fetches, two sha256s, the same tree: measured), so the source is the codeload tarball of
  # the same commit from a GitHub mirror (byte-stable over two fetches; its tree is identical to gitiles').
  # gn's build/gen.py knows Solaris already (the Linux ninja template, --strip-all, no --gc-sections), so this
  # is nixpkgs' gn recipe: gen.py --no-last-commit-position, then the header nixpkgs writes from `git describe`.
  gn = mkSrcPkg {
    pname = "gn"; version = "0-unstable-2026-10-08";
    src = { url = "https://codeload.github.com/timniederhausen/gn/tar.gz/0035961837fbcfe875d855744b3eda4fd2eefb43";
            sha256 = "4f18d34fc82c90052a9c9bc419f16c73e36415422c236b3a240e52cc3b77c8c5"; };
    nativeTools = [ ninja python3 ];
    build = ''
      export PYTHONDONTWRITEBYTECODE=1
      # gn links libstdc++ statically by default; the from-source gcc's libstdc++.so is what every solnix C++ program
      # links, and mk-src-pkg's closure gate proves it resolves from the store.
      # --allow-warnings: gn's -Werror is tuned for clang; gcc 14 fails on -Wcomment in header_checker.h (measured). nixpkgs
      # builds gn with -Wno-error for the same reason.
      CXX="$CXX" AR=ar python3 build/gen.py --no-last-commit-position --no-static-libstdc++ --allow-warnings
      # nixpkgs' header: the commit count from `git describe --match initial-commit` (2595, measured) and the short rev.
      printf '%s\n' '#ifndef OUT_LAST_COMMIT_POSITION_H_' '#define OUT_LAST_COMMIT_POSITION_H_' \
        '#define LAST_COMMIT_POSITION_NUM 2595' '#define LAST_COMMIT_POSITION "2595 (0035961837fb)"' \
        '#endif  // OUT_LAST_COMMIT_POSITION_H_' > out/last_commit_position.h
      # gn's Linux template makes thin archives (ar rcsT); illumos ld can't read them ("unknown file type", measured).
      grep -q 'ar rcsT' out/build.ninja || { echo "FATAL: thin-archive anchor" >&2; exit 1; }
      sed -i 's/ar rcsT/ar rcs/' out/build.ninja
      ninja -C out -j''${NIX_BUILD_CORES:-8} gn gn_unittests
      out/gn_unittests > "$TMPDIR/ut.log" 2>&1 || { tail -40 "$TMPDIR/ut.log" >&2; echo "FATAL: gn_unittests" >&2; exit 1; }
      tail -1 "$TMPDIR/ut.log" >&2
      mkdir -p "$out/bin"; cp out/gn "$out/bin/gn"
      "$out/bin/gn" --version | grep -qx '2595 (0035961837fb)' || { echo "FATAL: gn --version" >&2; exit 1; }
    '';
  };

  # The sources, pinned, as fixed-output derivations: nothing builds them yet. The -lite tarball is what ungoogled's
  # downloads.ini and FreeBSD's port fetch (no test data: 2.08 GB instead of 4.51 GB). sha256s from Google's
  # published .hashes file and a fetch of the ungoogled tag tarball (measured 2026-11-20).
  chromium-src = import <nix/fetchurl.nix> {
    url = "https://commondatastorage.googleapis.com/chromium-browser-official/chromium-${chromiumVersion}-lite.tar.xz";
    sha256 = "9fdce9d3c866f97f14f7a4250915e8e5b729dc952fcfb3a35507b126233f0660";
  };
  ungoogled-chromium-src = import <nix/fetchurl.nix> {
    name = "ungoogled-chromium-${ungoogledTag}.tar.gz";
    url = "https://codeload.github.com/ungoogled-software/ungoogled-chromium/tar.gz/refs/tags/${ungoogledTag}";
    sha256 = "4028ace0113428dd9ffb0d27f27a54af1b3c1cec9431862ea130ec7f5a74cf9f";
  };

  # S6: the browsers (./package.nix), nixpkgs' `chromium` and `ungoogled-chromium` from one builder.  browserInputs: the
  # toolchain and desktop libraries, from ../../default.nix.
  chromium = import ./package.nix browserArgs;
  ungoogled-chromium = import ./package.nix (browserArgs // { ungoogled = true; });
  # its build tools, named so that a job can build and publish each (both browsers take the same four)
  esbuild_0_28 = ungoogled-chromium.esbuild;
  inherit (ungoogled-chromium) tsgo tsgoSrc dawnGoModule;
  browserArgs = browserInputs // {
    inherit mkSrcPkg python3 gnupatch ninja gn clang-wrapper chromium-src ungoogled-chromium-src;
    version = chromiumVersion; };
}
