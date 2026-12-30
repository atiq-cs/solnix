# nix234.nix -- Nix 2.34.9 (packages.x86_64-solaris.nix_2_34), the meson build, BESIDE nix-src.nix's 2.24.15: nix.package's
# default stays nixSrc, so no system moves to it. nixpkgs' nixComponents_2_34 builds the same tree as ~20 component
# derivations; here it is one, with nixpkgs' split of the outputs that matter: out (the programs and shared libraries), dev
# (headers and the nix-*.pc files, what nixd links against) and debug. Dependencies: nix-src.nix's chain where its versions
# suffice, ./nix234-deps.nix where 2.34 needs newer ones.
#
# Flags as nixpkgs where illumos allows: --sysconfdir=/etc, --localstatedir=/nix/var. Off, as for 2.24: Boehm GC
# (libexpr:gc), lowdown (libcmd:markdown), libcpuid, docs, the Perl bindings, the JSON schema checks (they need jv);
# seccomp is Linux-only; S3 AWS auth needs aws-crt-cpp. The illumos source fixes are ./nix-illumos-patches/234 (its README).
#
# The unit tests run in the build (nixpkgs runs them as checks of each component), as the build user, so unprivileged:
# that is how 0014 and 0015 were found. Two are skipped, for test-side reasons:
#   ReadLine.TreatsEioAsEof: it expects a pty master read to fail with EIO once the slave closes. An illumos (STREAMS) pty
#     master returns 0 once and then blocks (measured on a solnix build host), so the test hangs. nix's own pty reader is not affected:
#     every build reads its log through it.
#   HttpsBinaryCacheStore*Test: network tests, which upstream enables only with Linux user namespaces; on other systems
#     the fixture's SetUp runs on past its skip, and its TearDown then aborts on a server it never started.
# The functional suite (tests/functional) runs against the installed nix, outside the build (it needs a store and a daemon).
{ mkSrcPkg, nixChain, zlib, openssl, deps234, meson, samurai, cmake, pkgconf, bison, flex, gnupatch, gtkTools, gtest, hostTools }:
let
  inherit (nixChain) sqlite curl libsodium libarchive brotli editline xz nlohmann_json;
  inherit (deps234) boost189 libblake3 libgit2_19 toml11_4 rapidcheck;
  # Header-only (or test-only) inputs: -isystem, as meson's include_type 'system' does for boost (their own warnings would
  # trip nix's -Werror=suggest-override), and mapped out of __FILE__ and DWARF so that no shipped file names them (nix-src.nix
  # says why); buildOnlyRefs makes mk-src-pkg fail the build if one is named anyway. They are NOT linkDeps: mk-src-pkg's g++
  # wrapper puts each linkDep's include/ on every command as -I, meson then takes those dirs for compiler defaults (from
  # `g++ -v`) and strips the -isystem for them, and boost's warnings fail the build (measured: alt_sstream_impl.hpp). meson
  # finds them through PKG_CONFIG_LIBDIR below, toml11 through cmake_prefix_path, boost through BOOST_INCLUDEDIR.
  headerOnly = [ boost189.dev nlohmann_json toml11_4 gtest rapidcheck ];
  pcDirs = "${nlohmann_json}/share/pkgconfig:${gtest}/lib/amd64/pkgconfig:${rapidcheck}/lib/amd64/pkgconfig";
  sysFlags = builtins.concatStringsSep " " (map (d: let n = "/" + builtins.substring 44 100 (toString d); in
    "-isystem ${d}/include -fmacro-prefix-map=${d}=${n} -fdebug-prefix-map=${d}=${n}") headerOnly);
  unitTests = [ "libutil-tests:nix-util-tests" "libstore-tests:nix-store-tests" "libfetchers-tests:nix-fetchers-tests"
    "libexpr-tests:nix-expr-tests" "libflake-tests:nix-flake-tests" ];
  gtestSkips = "-ReadLine.TreatsEioAsEof:HttpsBinaryCacheStoreTest.*:HttpsBinaryCacheStoreMtlsTest.*";
in mkSrcPkg {
  pname = "nix"; version = "2.34.9";
  src = { url = "https://github.com/NixOS/nix/archive/refs/tags/2.34.9.tar.gz";
          sha256 = "927a50824a2aee3868c00ea641b6022b349fe6e5bb7240d67117e169a48205b4"; };
  docOutputs = [ "dev" ];
  # openssl: libmain includes openssl/crypto.h with no meson dependency on it (nixpkgs passes openssl to libmain too)
  deps = [ boost189 sqlite curl openssl libsodium libarchive brotli editline libgit2_19 libblake3 zlib xz ];
  buildOnlyRefs = headerOnly;
  # except rapidcheck: the test-support libraries link it by a bare -lrapidcheck (upstream's workaround until rapidcheck PR
  # 326; its .pc has no Libs), so its lib dir must be the wrapper's -L, which linkDeps gives (its headers raise no warning)
  linkDeps = [ rapidcheck ];
  # cmake: meson finds toml11 by its cmake package, and its cmake probe does not look under lib/amd64 (the illumos layout),
  # so cmake_prefix_path names toml11's package dir (measured: "Dependency toml11 not found, tried cmake" without it)
  nativeTools = [ meson samurai cmake pkgconf bison flex gnupatch gtkTools ] ++ hostTools;
  build = ''
    for p in ${./nix-illumos-patches/234}/0*.patch; do patch -p1 < "$p" >&2; done
    export PYTHONDONTWRITEBYTECODE=1 TMPDIR="$SRC/.tmp" HOME="$SRC/.home"; mkdir -p "$TMPDIR" "$HOME"
    # meson defines _GLIBCXX_ASSERTIONS=1, whose messages carry the libstdc++ headers' __FILE__: every library and bin/nix
    # named the gcc store path (closure gate, measured). Mapped as webkitgtk.nix does; mk-src-pkg's DBGMAP maps the DWARF.
    export PKG_CONFIG_LIBDIR="$PKG_CONFIG_LIBDIR:${pcDirs}" CXXFLAGS="${sysFlags} -fmacro-prefix-map=$gcc=/build/gcc" BOOST_INCLUDEDIR=${boost189.dev}/include BOOST_LIBRARYDIR=${boost189}/lib/amd64
    meson setup _b --prefix="$out" --libdir=lib/amd64 --includedir="$dev/include" --sysconfdir=/etc --localstatedir=/nix/var \
      --buildtype=release --wrap-mode=nodownload -Dcmake_prefix_path=${toml11_4}/lib/amd64/cmake/toml11 -Dunit-tests=true -Dbindings=false -Ddoc-gen=false -Djson-schema-checks=false \
      -Dbenchmarks=false -Dlibexpr:gc=disabled -Dlibutil:cpuid=disabled -Dlibcmd:markdown=disabled \
      -Dlibcmd:readline-flavor=editline -Dlibstore:seccomp-sandboxing=disabled -Dlibstore:s3-aws-auth=disabled >&2
    samu -C _b -j''${NIX_BUILD_CORES:-8} >&2
    # the unit tests link the shared gtest and rapidcheck, which are build-only (no RUNPATH names them): found for this run only
    mrc=0; LD_LIBRARY_PATH_64=${gtest}/lib/amd64:${rapidcheck}/lib/amd64 GTEST_FILTER='${gtestSkips}' \
      meson test -C _b --print-errorlogs ${toString unitTests} > "$W/unit.log" 2>&1 || mrc=$?
    grep -E '^ *[0-9]+/[0-9]+ ' "$W/unit.log" >&2 || true
    [ $mrc = 0 ] || { echo "FATAL: unit tests rc=$mrc" >&2; tail -60 "$W/unit.log" >&2; exit 1; }
    samu -C _b install >&2
    # what -Dunit-tests installs is for the tests only (nixpkgs ships it as separate components): not shipped
    find "$out/bin" -name 'nix-*-tests' -delete
    find "$out/lib/amd64" -name 'libnix-*-test-support.so*' -delete
    find "$out/lib/amd64/pkgconfig" -name 'nix-*-test-support.pc' -delete
    find "$dev/include/nix" -depth -path '*/tests*' -delete
    unset LD_LIBRARY_PATH LD_LIBRARY_PATH_64 || true
    "$out/bin/nix" --version | grep -qx 'nix (Nix) 2.34.9' || { echo "FATAL: nix --version" >&2; exit 1; }
    s=$("$out/bin/nix" --extra-experimental-features nix-command config show system)
    [ "$s" = x86_64-solaris ] || { echo "FATAL: nix's system is '$s', not x86_64-solaris (0013)" >&2; exit 1; }
  '';
}
