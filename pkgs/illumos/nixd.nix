# nixd.nix -- nixd 2.9.2, the Nix language server, against Nix 2.34.9 (./nix234.nix), split as nixpkgs' nixd package is:
# nixf (the parser and semantic analysis, with nixf-tidy), nixt (a library over nix's evaluator) and nixd (the server and
# nixd-attrset-eval). Each is a meson build of one subdirectory of the same source, as nixpkgs' sourceRoot does.
#
# LLVM: nixd uses only LLVM's Support library (JSON, command line, error handling; no clang), and nixpkgs links it statically
# (-Dllvm_static=true, with disallowedRequisites on libLLVM) at llvmPackages 21, which nixd's own flake pins too. Here that is
# llvm/default.nix's llvmSupportRtti_21: LLVM 21.1.8's Support built with RTTI, since nixd compiles with RTTI and subclasses
# LLVM classes, and solnix's llvm part has none (nixpkgs' llvm is built with RTTI on). So nixd's runtime closure holds no LLVM.
#
# The unit tests run in each build, as nixpkgs' checkPhase: nixf's Basic/Parse/Sema and nixt's, against a private test store;
# nixd's lit regression tests need lit and a working nix store, and nixpkgs leaves them off too (nix-community/nixd#519).
{ mkSrcPkg, nix, deps234, nixChain, openssl, zlib, nlohmann_json, meson, samurai, cmake, pkgconf, python3, gtkTools, gtest, llvm, hostTools }:
let
  version = "2.9.2";
  src = { url = "https://github.com/nix-community/nixd/archive/refs/tags/${version}.tar.gz";
          sha256 = "2b46cc1e91fcf76e7b939905fa696217ea96639af9e9444cfe8afa18088cccbd"; };
  inherit (deps234) boost189 libgit2_19 libblake3;
  # the libraries nix's nix-*.pc files name (Requires and Requires.private), and theirs (libcurl's and libgit2's zlib):
  # pkg-config wants every .pc file in that closure even for --cflags (measured: "Package 'libarchive', required by
  # 'nix-util', not found"; then "Package 'zlib', required by 'libcurl', not found"). Build-only, as linkDeps.
  nixPcDeps = with nixChain; [ sqlite curl libsodium libarchive brotli editline libgit2_19 libblake3 openssl zlib ];
  nativeTools = [ meson samurai cmake pkgconf python3 gtkTools ] ++ hostTools;
  # boost headers, nlohmann_json, gtest and llvm (static) are build-only: -isystem, mapped out of __FILE__ and DWARF, and
  # guarded by buildOnlyRefs. Not linkDeps (../nix234.nix says why: meson would strip their -isystem); meson finds them by
  # PKG_CONFIG_LIBDIR, BOOST_INCLUDEDIR and llvm-config on PATH. nix's headers and .pc files are in nix.dev.
  headerOnly = [ boost189.dev nlohmann_json gtest llvm ];
  pcDirs = "${nix.dev}/lib/amd64/pkgconfig:${nlohmann_json}/share/pkgconfig:${gtest}/lib/amd64/pkgconfig";
  prefixMap = d: let n = "/" + builtins.substring 44 100 (toString d); in "-fmacro-prefix-map=${d}=${n} -fdebug-prefix-map=${d}=${n}";
  sysFlags = builtins.concatStringsSep " " (map (d: "-isystem ${d}/include ${prefixMap d}") headerOnly);
  # meson's pkg-config path: mk-src-pkg lists each dep's lib/amd64/pkgconfig (nixf's and nixt's, from their dev outputs below)
  # devFlags: the dev outputs' prefix maps too. Their headers' inline code asserts, so __FILE__ named nix.dev and nixf.dev in
  # libnixd.so (measured), and a dev output with its headers became a runtime reference of nixd.
  mesonPart = { dir, devs, flags ? "", tests ? [ ] }: let devFlags = builtins.concatStringsSep " " (map prefixMap devs); in ''
    cd ${dir}
    # the gcc macro map: meson's _GLIBCXX_ASSERTIONS names libstdc++'s headers (../nix234.nix says why)
    export PYTHONDONTWRITEBYTECODE=1 TMPDIR="$SRC/.tmp" HOME="$SRC/.home" CXXFLAGS="${sysFlags} ${devFlags} -fmacro-prefix-map=$gcc=/build/gcc"
    export PKG_CONFIG_LIBDIR="$PKG_CONFIG_LIBDIR:${pcDirs}"
    export BOOST_INCLUDEDIR=${boost189.dev}/include BOOST_LIBRARYDIR=${boost189}/lib/amd64 PATH="${llvm}/bin:$PATH"
    mkdir -p "$TMPDIR" "$HOME"
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload ${flags} >&2
    samu -C _b -j''${NIX_BUILD_CORES:-8} >&2
    ${if tests == [ ] then "" else ''
    # nixpkgs' checkPhase: a private store for the tests that evaluate
    for d in store var/nix var/log/nix etc; do mkdir -p "$TMPDIR/$d"; done
    mrc=0; NIX_STORE_DIR=$TMPDIR/store NIX_STATE_DIR=$TMPDIR/var/nix NIX_LOG_DIR=$TMPDIR/var/log/nix NIX_CONF_DIR=$TMPDIR/etc \
      LD_LIBRARY_PATH_64=${gtest}/lib/amd64 meson test -C _b --print-errorlogs ${toString tests} > "$W/mt.log" 2>&1 || mrc=$?
    grep -E '^ *[0-9]+/[0-9]+ ' "$W/mt.log" >&2 || true
    [ $mrc = 0 ] || { echo "FATAL: meson test rc=$mrc" >&2; tail -60 "$W/mt.log" >&2; exit 1; }''}
    samu -C _b install >&2
  '';
  # devs: the dev outputs whose headers and .pc files the part builds against (on -I and PKG_CONFIG_LIBDIR), build-only:
  # buildOnlyRefs fails the build if a shipped file names one
  part = { pname, dir, deps, devs ? [ nix.dev ], flags ? "", tests ? [ ], check ? "", outputs ? [ "dev" ] }: mkSrcPkg {
    inherit pname version src nativeTools deps;
    docOutputs = outputs;
    linkDeps = devs ++ nixPcDeps;
    buildOnlyRefs = headerOnly ++ devs;
    build = mesonPart { inherit dir devs flags tests; } + check;
  };
in rec {
  nixf = part {
    pname = "nixf"; dir = "libnixf"; deps = [ nix ];
    tests = [ "unit/libnixf/Basic" "unit/libnixf/Parse" "unit/libnixf/Sema" ];
    # nixf-tidy prints a JSON list of diagnostics: `a` is undefined in a non-rec attrset, and defined under let
    check = ''
      printf '{ a = 1; b = a; }\n' > "$W/bad.nix"; printf 'let a = 1; in { b = a; }\n' > "$W/good.nix"
      "$out/bin/nixf-tidy" --variable-lookup < "$W/bad.nix" > "$W/bad.out" 2>&1 || true
      "$out/bin/nixf-tidy" --variable-lookup < "$W/good.nix" > "$W/good.out" 2>&1 || true
      grep -q '"sname":"sema-undefined-variable"' "$W/bad.out" || { echo "FATAL: nixf-tidy bad.nix" >&2; cat "$W/bad.out" >&2; exit 1; }
      ! grep -q 'sema-undefined-variable' "$W/good.out" || { echo "FATAL: nixf-tidy good.nix" >&2; cat "$W/good.out" >&2; exit 1; }
    '';
  };

  nixt = part { pname = "nixt"; dir = "libnixt"; deps = [ nix ]; tests = [ "unit/libnixt" ]; };

  nixd = part {
    pname = "nixd"; dir = "nixd"; deps = [ nix nixf nixt ]; devs = [ nix.dev nixf.dev nixt.dev ];
    flags = "-Dllvm_static=true"; outputs = [ ];
    check = ''
      unset LD_LIBRARY_PATH LD_LIBRARY_PATH_64 || true
      "$out/bin/nixd" --version > "$W/v.out" 2>&1 || true
      grep -q 'nixd, version ${version}\|${version}' "$W/v.out" || { echo "FATAL: nixd --version" >&2; cat "$W/v.out" >&2; exit 1; }
      ! "$IB/elfdump" -d "$out/bin/nixd" | grep -q 'libLLVM' || { echo "FATAL: nixd NEEDs libLLVM (want it static)" >&2; exit 1; }
    '';
  };
}
