# nix234-deps.nix -- the libraries Nix 2.34 needs at versions solnix does not carry yet, as NEW attrs beside the old ones
# (nixpkgs carries several boost versions the same way). Nothing else links them, so the boost 1.86, libgit2 1.8.6 and
# toml11 3.8.1 users (evince, poppler, mdds, libtorrent-rasterbar, nix 2.24 ...) keep their drvs. Moving everyone to these
# versions is a separate, later change. x86 only (aarch64 gets them with its own nix 2.34 build).
#
# Versions, sources and flags are nixpkgs 7f81d69's (nixComponents_2_34's inputs), pinned by sha256 of the same tarballs.
{ mkSrcPkg, zlib, openssl, cmake, bzip2Bin, hostTools }:
let
  withTools = extra: { nativeTools = extra ++ hostTools; };
  # cmake projects: store-only cmake (mk-src-pkg's toolchain file finds deps under lib/amd64), libs into lib/amd64.
  cmakeB = extra: ''
    cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" \
      -DCMAKE_CXX_COMPILER="$CXX" -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON ${extra} >&2
    cmake --build _b -j''${NIX_BUILD_CORES:-8} >&2; cmake --install _b >&2
  '';
  # a C/C++ program against the just-installed library, run: the recipe's self-check
  selfCheck = { src, ext, cc, flags, want }: ''
    cat > "$W/t.${ext}" <<'EOF'
${src}
EOF
    ${cc} -o "$W/t" "$W/t.${ext}" -I"$out/include" -L"$out/lib/amd64" -Wl,-R,"$out/lib/amd64" ${flags}
    "$W/t" > "$W/t.out" 2>&1 || { echo "FATAL: self-check program failed" >&2; cat "$W/t.out" >&2; exit 1; }
    grep -Eq '${want}' "$W/t.out" || { echo "FATAL: self-check want /${want}/, got:" >&2; head -5 "$W/t.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/t.out")" >&2
  '';
in rec {
  # boost 1.89.0 (Nix 2.34 needs >= 1.87): shared libs nix and nixd link (context coroutine container iostreams url, with
  # iostreams' random and regex), plus the headers. No compression codecs: nix uses iostreams' mapped_file only.
  # b2's gcc.jam gives every OS but solaris a -soname, so a boost library that links a sibling (coroutine -> context,
  # iostreams -> random, regex) records a build-tree relative NEEDED (bin.v2/libs/...): two toolset.flags lines give
  # solaris the same SONAME as Linux (illumos ld spells it -h). Solnix's boost 1.86 has the same gap; it only bites a
  # consumer of two boost libraries.
  # Two outputs, as nixpkgs' boost: out = the shared libraries (under 1 MB, what a linker's RUNPATH names) and dev = the
  # ~67 MB of headers, so a consumer's runtime closure holds only the libraries. No cmake package: meson finds boost
  # by BOOST_INCLUDEDIR/BOOST_LIBRARYDIR, and b2's cmake files would name dev and out by relative paths.
  boost189 = mkSrcPkg ({
    pname = "boost"; version = "1.89.0"; docOutputs = [ "dev" ];
    src = { url = "https://archives.boost.io/release/1.89.0/source/boost_1_89_0.tar.bz2";
            sha256 = "85a33fa22621b4f314f8e85e1a5e2a9363d22e4f4992925d4bb3bc631b5a0c7a"; };
    build = ''
      f=tools/build/src/tools/gcc.jam
      a='    toolset.flags gcc.link OPTIONS <target-os>solaris : -mimpure-text ;'
      [ "$(grep -cxF -- "$a" $f)" = 1 ] || { echo "FATAL: gcc.jam solaris anchor" >&2; exit 1; }
      sed -i "s|^$a\$|&\n    toolset.flags gcc.link HAVE_SONAME <target-os>solaris : \"\" ;\n    toolset.flags gcc.link SONAME_OPTION <target-os>solaris : -h ;|" $f
      [ "$(grep -c 'SONAME_OPTION <target-os>solaris : -h' $f)" = 1 ] || { echo "FATAL: gcc.jam SONAME edit" >&2; exit 1; }
      # b2's engine build runs `g++` by name (nix-src.nix's boost says why): the builder's wrappers, for this step only.
      mkdir -p "$W/b2bin"; ln -sf "$(command -v $CXX)" "$W/b2bin/g++"; ln -sf "$(command -v $CC)" "$W/b2bin/gcc"
      L=context,coroutine,container,iostreams,url,random,regex
      PATH="$W/b2bin:$PATH" ./bootstrap.sh --with-toolset=gcc --with-libraries=$L >&2
      echo "using gcc : solnix : $(command -v $CXX) ;" > user-config.jam
      ./b2 --user-config=user-config.jam toolset=gcc-solnix $(echo ,$L | sed 's/,/ --with-/g') \
        -sNO_BZIP2=1 -sNO_ZLIB=1 -sNO_LZMA=1 -sNO_ZSTD=1 variant=release link=shared threading=multi runtime-link=shared \
        address-model=64 architecture=x86 abi=sysv binary-format=elf target-os=solaris \
        --prefix="$out" --libdir="$out/lib/amd64" --includedir="$dev/include" --no-cmake-config -j''${NIX_BUILD_CORES:-8} install >&2
      # every library names itself, and no NEEDED is a path (the defect the gcc.jam edit fixes)
      for l in "$out"/lib/amd64/libboost_*.so.1.89.0; do
        n=$(basename "$l")
        "$IB/elfdump" -d "$l" | awk '$2 == "SONAME" {print $4}' | grep -qx "$n" || { echo "FATAL: $n has no SONAME $n" >&2; exit 1; }
        ! "$IB/elfdump" -d "$l" | awk '$2 == "NEEDED" {print $4}' | grep / || { echo "FATAL: $n NEEDs a path" >&2; exit 1; }
      done
      ${selfCheck { ext = "cc"; cc = ''"$CXX" -I"$dev/include"''; flags = "-lboost_coroutine -lboost_context";
        want = "^resumed 3$"; src = ''
#include <boost/coroutine2/all.hpp>
#include <cstdio>
int main(){ int n = 0; boost::coroutines2::coroutine<int>::pull_type s([](boost::coroutines2::coroutine<int>::push_type & y){ for (int i = 1; i <= 3; i++) y(i); });
  for (int v : s) n = v; std::printf("resumed %d\n", n); return 0; }''; }}
    '';
  } // withTools [ bzip2Bin ]);

  # BLAKE3's C library (Nix 2.34 hashes with it). TBB off, as nixpkgs' default.
  libblake3 = mkSrcPkg ({
    pname = "libblake3"; version = "1.8.5";
    src = { url = "https://github.com/BLAKE3-team/BLAKE3/archive/refs/tags/1.8.5.tar.gz";
            sha256 = "220bd81286e2a0585beac66d41ac3f4c2c33ae8a4e339fc88cf22d5e00514fe9"; };
    build = ''
      cd c
      ${cmakeB "-DBUILD_SHARED_LIBS=ON -DBLAKE3_USE_TBB=OFF"}
      ${selfCheck { ext = "c"; cc = ''"$CC"''; flags = "-lblake3";
        # BLAKE3 of the empty input (the spec's first test vector)
        want = "^af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262$"; src = ''
#include <blake3.h>
#include <stdio.h>
int main(void){ blake3_hasher h; uint8_t o[32]; blake3_hasher_init(&h); blake3_hasher_finalize(&h, o, 32);
  for (int i = 0; i < 32; i++) printf("%02x", o[i]); printf("\n"); return 0; }''; }}
    '';
  } // withTools [ cmake ]);

  # libgit2 1.9.7 (Nix 2.34 needs >= 1.9): nix-src.nix's 1.8.6 flags. 1.9.5 fixed CVE-2026-53587 (High), 53584-53586 and the bundled
  # PCRE overflow this REGEX_BACKEND=builtin build uses; 1.9.7 adds CVE-2026-5917 (libssh2 only: USE_SSH=OFF here).
  libgit2_19 = mkSrcPkg ({
    pname = "libgit2"; version = "1.9.7";
    src = { url = "https://github.com/libgit2/libgit2/archive/refs/tags/v1.9.7.tar.gz";
            sha256 = "1a4fbe7589e814777ae76b64734ad80f4ecad22cd33a22682a2aaea4ae5375e7"; };
    deps = [ zlib openssl ];
    build = ''
      ${cmakeB ''-DBUILD_TESTS=OFF -DBUILD_CLI=OFF -DUSE_SSH=OFF -DUSE_HTTPS=OpenSSL \
        -DOPENSSL_ROOT_DIR=${openssl} -DOPENSSL_INCLUDE_DIR=${openssl}/include \
        -DOPENSSL_CRYPTO_LIBRARY=${openssl}/lib/amd64/libcrypto.so -DOPENSSL_SSL_LIBRARY=${openssl}/lib/amd64/libssl.so \
        -DOPENSSL_USE_STATIC_LIBS=OFF -DUSE_BUNDLED_ZLIB=OFF -DREGEX_BACKEND=builtin -DUSE_HTTP_PARSER=builtin \
        -DUSE_NTLMCLIENT=OFF''}
      ${selfCheck { ext = "c"; cc = ''"$CC"''; flags = "-lgit2";
        want = "^libgit2 1\\.9\\.7 https=1$"; src = ''
#include <git2.h>
#include <stdio.h>
int main(void){ int a, b, c; git_libgit2_init(); git_libgit2_version(&a, &b, &c);
  printf("libgit2 %d.%d.%d https=%d\n", a, b, c, (git_libgit2_features() & GIT_FEATURE_HTTPS) != 0); return 0; }''; }}
    '';
  } // withTools [ cmake ]);

  # toml11 4.4.0, header-only. Nix 2.34 finds it through its cmake package (method : 'cmake'), so it is installed with
  # cmake, not copied. nixpkgs applies upstream PR 285 (a literal-operator spacing fix for a clang warning); gcc 15
  # compiles 4.4.0 as is (measured), so no patch.
  toml11_4 = mkSrcPkg ({
    pname = "toml11"; version = "4.4.0";
    src = { url = "https://github.com/ToruNiina/toml11/archive/refs/tags/v4.4.0.tar.gz";
            sha256 = "815bfe6792aa11a13a133b86e7f0f45edc5d71eb78f5fb6686c49c7f792b9049"; };
    build = ''
      ${cmakeB ""}
      [ -f "$out/lib/amd64/cmake/toml11/toml11Config.cmake" ] || { echo "FATAL: no toml11 cmake package" >&2; exit 1; }
      ${selfCheck { ext = "cc"; cc = ''"$CXX" -std=c++17''; flags = "";
        want = "^x=42$"; src = ''
#include <toml.hpp>
#include <cstdio>
#include <sstream>
int main(){ std::istringstream s("x = 42\n"); auto v = toml::parse(s); std::printf("x=%d\n", (int)toml::find<int>(v, "x")); return 0; }''; }}
    '';
  } // withTools [ cmake ]);

  # rapidcheck at nixpkgs' pin (ff6af6fc, 2023-12-14), shared, with the header-only gtest/gmock extras (Nix's unit tests
  # use them).
  rapidcheck = mkSrcPkg ({
    pname = "rapidcheck"; version = "0-unstable-2023-12-14";
    src = { url = "https://github.com/emil-e/rapidcheck/archive/ff6af6fc683159deb51c543b065eba14dfcf329b.tar.gz";
            sha256 = "7ae7a8d59560f94eb68ed09fda59abd9871fe3b0cfc5acc60506de506289aa24"; };
    build = ''
      ${cmakeB "-DBUILD_SHARED_LIBS=ON -DRC_INSTALL_ALL_EXTRAS=ON"}
      [ -f "$out/include/rapidcheck/gtest.h" ] || { echo "FATAL: no rapidcheck/gtest.h" >&2; exit 1; }
      ${selfCheck { ext = "cc"; cc = ''"$CXX"''; flags = "-lrapidcheck";
        want = "OK, passed 100 tests"; src = ''
#include <rapidcheck.h>
#include <algorithm>
#include <vector>
int main(){ return rc::check("reverse twice is identity", [](const std::vector<int> & v){
  auto r = v; std::reverse(r.begin(), r.end()); std::reverse(r.begin(), r.end()); RC_ASSERT(r == v); }) ? 0 : 1; }''; }}
    '';
  } // withTools [ cmake ]);
}
