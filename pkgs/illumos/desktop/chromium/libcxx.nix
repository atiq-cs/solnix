# desktop/chromium/libcxx.nix -- LLVM's C++ runtime (libc++ and libc++abi) for illumos, the chromium port's S0.
#
# Chromium builds against its own copy of libc++ (use_custom_libcxx), and upstream libc++ has no illumos arm.  This
# recipe proves the arm on a released LLVM (the 23.1.4 the served clang is) before the same patch goes into Chromium's
# copy.  The arm (./patches/libcxx-23-illumos.patch, which says why at each hunk) is small, because illumos libc has the
# POSIX 2008 locale API (newlocale, uselocale and every *_l function libc++'s Linux arm calls):
#   - __sun__ takes the pthread thread API, the default rune table, and the Linux locale-base header;
#   - illumos's own C++ overloads in <stdlib.h>/<math.h> (std::div, std::abs for floating types) are not redeclared,
#     and <math.h> moves iso/math_iso.h's float and long double inlines out of std (they made std::ldexp(float)
#     and the like ambiguous with libc++'s);
#   - std::filesystem copies with fstreams, not sendfile() (illumos's lives in libsendfile and has other semantics).
#
# Unwinder: libgcc_s, which every solnix C++ program already loads (clang-wrapper's -rtlib=libgcc).  LLVM's libunwind
# builds on illumos, but a program then carries two unwinders, and an exception thrown through libgcc_s's frames is not
# caught (measured: std::terminate on a throw across a .so).
{ mkSrcPkg, cmake, ninja, python3, gnupatch, clang-wrapper, version, src }:
mkSrcPkg {
  pname = "libcxx"; inherit version src;
  nativeTools = [ cmake ninja python3 gnupatch clang-wrapper ];
  build = ''
    export PYTHONDONTWRITEBYTECODE=1
    patch -p1 < ${./patches/libcxx-23-illumos.patch}
    # RUNPATH at link time: $out/lib (libc++ NEEDs libc++abi), then mk-src-pkg's store dirs (rp_for: the libc
    # slice, gcc's lib for libgcc_s).  clang-wrapper's own -R names only gcc's lib, which is store-only, so
    # mk-src-pkg's RUNPATH pass would leave it alone and libc would resolve on the host.  -D_TS_ERRNO: the
    # per-thread errno, as mk-src-pkg's gcc wrappers add (clang-wrapper does not).
    R="$out/lib:$(rp_for 64)"; F="-D__EXTENSIONS__ -D_TS_ERRNO -ffile-prefix-map=$W=/build"
    cmake -S runtimes -B _b -G Ninja -DCMAKE_MAKE_PROGRAM=${ninja}/bin/ninja -DCMAKE_BUILD_TYPE=Release \
      -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_SKIP_RPATH=ON \
      -DCMAKE_C_COMPILER=clang -DCMAKE_CXX_COMPILER=clang++ -DCMAKE_ASM_COMPILER=clang \
      -DCMAKE_C_FLAGS="$F" -DCMAKE_CXX_FLAGS="$F" "-DCMAKE_SHARED_LINKER_FLAGS=-Wl,-R,$R" \
      -DPython3_EXECUTABLE=${python3}/bin/python3 \
      -DLLVM_ENABLE_RUNTIMES="libcxx;libcxxabi" -DLLVM_DEFAULT_TARGET_TRIPLE=x86_64-pc-solaris2.11 \
      -DLIBCXX_CXX_ABI=libcxxabi -DLIBCXXABI_USE_LLVM_UNWINDER=OFF -DLIBCXX_ENABLE_ABI_LINKER_SCRIPT=OFF \
      -DLIBCXX_INCLUDE_BENCHMARKS=OFF -DLIBCXX_INCLUDE_TESTS=OFF -DLIBCXXABI_INCLUDE_TESTS=OFF >&2
    ninja -C _b -j''${NIX_BUILD_CORES:-8} install >&2
    if grep -rl "$W" "$out" > "$W/bd"; then echo "FATAL: build dir $W named in:" >&2; head "$W/bd" >&2; exit 1; fi

    # The gate (PLAN.md S0): a C++23 program and a .so it links, both on this libc++ and linked by ld.lld, throw and
    # catch across the .so boundary, on another thread, and use locales, threads, std::filesystem and std::format.
    # Named locales are checked when the host has their data (the classic locale is checked always).
    g="$W/gate"; mkdir -p "$g"; cp ${./libcxx-gate/main.cc} "$g/main.cc"; cp ${./libcxx-gate/thrower.cc} "$g/thrower.cc"
    X="clang++ -std=c++23 -stdlib=libc++ -nostdinc++ -isystem $out/include/c++/v1 -fuse-ld=lld -O2 -D_TS_ERRNO"
    X="$X -L$out/lib -Wl,-R,$R"
    $X -fPIC -shared -o "$g/libthrower.so" "$g/thrower.cc"
    $X -o "$g/gate" "$g/main.cc" -L"$g" -lthrower -Wl,-R,"$g" -lc++abi
    u=-; [ -d /usr/lib/locale/en_US.UTF-8 ] && u=en_US.UTF-8
    d=-; [ -d /usr/lib/locale/de_DE.UTF-8 ] && d=de_DE.UTF-8
    "$g/gate" "$u" "$d" >&2 || { echo "FATAL: the libc++ gate failed" >&2; exit 1; }
  '';
}
