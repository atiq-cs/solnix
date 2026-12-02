# cli/c-dev.nix -- python3, cmake, ccache, quilt, pkg-config (pkgconf), gdbm, expat, libffi.
{ base, mkSrcPkg, world, zlib, openssl, ncurses, readline, pkgconf, nixChain, graphics, chk, scrub,
  dropDocs, gnulibFix, perl, sqlite, hostTools, gnum4, libiconv, ... }:
rec {
  gdbm = mkSrcPkg {
    pname = "gdbm"; version = "1.24";
    src = { url = "https://mirrors.kernel.org/gnu/gdbm/gdbm-1.24.tar.gz";
            sha256 = "695e9827fdf763513f133910bc7e6cfdb9187943a4fec943e57449723d2b8dbf"; };
    deps = [ readline ncurses ];
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-libgdbm-compat --disable-nls
      gmake -j8 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/gdbmtool" --version'' "1\\.24"}
      ${chk ''echo "store k v" | "$out/bin/gdbmtool" -n "$W/t.db" && echo "fetch k" | "$out/bin/gdbmtool" "$W/t.db"'' "^v$"}
    '';
  };

  # python3: shared libpython, the stdlib C modules that need only libs in this set (ssl, zlib,
  # sqlite3, readline, ctypes/libffi, expat, dbm.gnu, curses, bz2, lzma). No tkinter, no uuid.
  python3 = mkSrcPkg {
    pname = "python3"; version = "3.13.18";
    src = { url = "https://www.python.org/ftp/python/3.13.18/Python-3.13.18.tar.xz";
            sha256 = "abb0102e6d4ae027509bcb82327d9dd85515b44a3ba8ad538cfc5e9847029f68"; };
    deps = [ world zlib openssl readline ncurses sqlite gdbm graphics.libffi graphics.expat nixChain.xz nixChain.bzip2 ];
    nativeTools = hostTools;   # store-only PATH + config.site (wave4: OI /usr/gnu + /usr/bin probes); the .pyc half is hash B's nopyc
    build = ''
      # libpython in lib/amd64 (the RUNPATH the wrapper bakes), stdlib in lib/python3.13: with
      # --libdir=lib/amd64 alone python installs lib-dynload under lib/amd64/python3.13 and then
      # looks in lib/python3.13 ("No module named _ssl", measured), so --with-platlibdir=lib.
      L="$out/lib/amd64"
      # No extra -Wl,-R: the wrapper already bakes $out/lib/amd64 + every dep; a second -R on
      # the line made the module RUNPATH lose the deps (_sqlite3: sqlite3_blob_close not found,
      # measured). -lresolv: hstrerror (socketmodule) is in illumos libresolv.
      ./configure --prefix="$out" --libdir="$L" --with-platlibdir=lib --enable-shared --with-openssl=${openssl} \
        --with-system-expat --with-ensurepip=no --without-static-libpython --disable-test-modules \
        LIBS="-lresolv" ac_cv_lib_uuid_uuid_generate_time=no ac_cv_header_uuid_h=no
      gmake -j16; gmake install
      ${scrub}
      find "$out" -type d -name '__pycache__' -prune -exec rm -r {} +   # timestamp pyc from install's failed compileall (wave3)
      # nixpkgs python postInstall: the recorded build configuration must not name the build dir (served 3.13.9: abs_builddir, RUNSHARED
      # = /var/tmp/srcpkg-...; recipes1 W5) -> /no-such-path
      for f in "$out"/lib/python3.13/_sysconfigdata*.py "$out"/lib/python3.13/config-3.13*/Makefile; do
        chmod u+w "$f"; LC_ALL=C sed -i -e "s|$W|/no-such-path|g" "$f"
      done
      ln -sf python3 "$out/bin/python"
      export PYTHONDONTWRITEBYTECODE=1   # the checks below must not write bytecode into $out
      ${chk ''"$out/bin/python3" --version'' "^Python 3\\.13\\.18"}
      for m in ssl zlib sqlite3 readline ctypes pyexpat dbm.gnu curses bz2 lzma hashlib json; do
        "$out/bin/python3" -c "import $m" || { echo "FATAL: python3 cannot import $m" >&2; exit 1; }
      done
      ${chk ''"$out/bin/python3" -c "import ssl,sqlite3; print(ssl.OPENSSL_VERSION, sqlite3.sqlite_version)"'' "^OpenSSL 3\\.5\\.10 .* 3\\.54\\.0$"}
      [ -f "$out/share/man/man1/python3.13.1" ] || { echo "FATAL: no python3 man page" >&2; exit 1; }
      # no host or build dir in the recorded configuration (recipes1 W5; gate2 B15)
      "$out/bin/python3" -c '
import re, sys, sysconfig
bad = {k: v for k, v in sysconfig.get_config_vars().items() if isinstance(v, str) and re.search(r"/usr/gnu|/opt/|/usr/local/|/var/tmp/", v)}
sys.exit("FATAL: sysconfig names a host or build dir: %r" % bad if bad else 0)'
      # deterministic bytecode: SOURCE_DATE_EPOCH is set, so compileall writes checked-hash pyc; -j1 = no multiprocessing
      unset PYTHONDONTWRITEBYTECODE
      "$out/bin/python3" -E -m compileall -q -f -j1 -o 0 -o 1 -o 2 -x 'bad_coding|badsyntax|site-packages|test' "$out/lib/python3.13" >/dev/null || true
      # a source that names $out (_sysconfigdata, python-config): its checked-hash pyc hashes the SCRATCH out's text under an
      # unsandboxed --check, and Nix rewrites only the path string (wave3: 6 pyc differed). Ship those as source only.
      grep -rlF --include='*.py' "$out" "$out/lib/python3.13" | while read -r s; do
        b=$(basename "$s" .py); rm -f "$(dirname "$s")/__pycache__/$b".cpython-313*.pyc; done
      bad=$(find "$out" -name '*.pyc' | while read -r f; do [ "$(od -An -tx1 -j4 -N1 "$f" | tr -d ' \n')" = 03 ] || echo "$f"; done | head -3)
      [ -z "$bad" ] || { echo "FATAL: python3 ships non-checked-hash pyc: $bad" >&2; exit 1; }
      [ "$(find "$out" -name '*.pyc' | wc -l)" -gt 1000 ] || { echo "FATAL: python3 compileall wrote too few pyc" >&2; exit 1; }
    '';
  };

  # cmake: its bootstrap builds a minimal cmake with the C++ compiler, then cmake builds itself.
  # Bundled third-party libs (curl, libarchive, zlib, ...) except OpenSSL off: no network module needed.
  cmake = mkSrcPkg {
    pname = "cmake"; version = "4.1.2";
    src = { url = "https://cmake.org/files/v4.1/cmake-4.1.2.tar.gz";
            sha256 = "643f04182b7ba323ab31f526f785134fb79cba3188a852206ef0473fee282a15"; };
    deps = [ world ];
    build = ''
      ./bootstrap --prefix="$out" --parallel=16 --no-qt-gui --no-debugger -- \
        -DCMAKE_USE_OPENSSL=OFF -DBUILD_TESTING=OFF -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON
      gmake -j16; gmake install
      ${scrub}
      find "$out/doc" -delete 2>/dev/null || true
      ${chk ''"$out/bin/cmake" --version'' "^cmake version 4\\.1\\.2"}
      T=$(mktemp -d /var/tmp/cm.XXXXXX); printf 'cmake_minimum_required(VERSION 3.10)\nproject(t C)\nadd_executable(t t.c)\n' > "$T/CMakeLists.txt"
      printf 'int main(void){return 0;}\n' > "$T/t.c"
      (cd "$T" && "$out/bin/cmake" -S . -B b -DCMAKE_C_COMPILER="$CC" >/dev/null && "$out/bin/cmake" --build b >/dev/null && ./b/t) \
        || { echo "FATAL: cmake functional" >&2; exit 1; }
    '';
  };

  # quilt: a bash/perl script set. Its tool paths are baked as absolute store paths (NixOS'
  # quilt does the same), so it runs the GNU tools it was written for, not the SVR4 ones.
  quilt = mkSrcPkg {
    pname = "quilt"; version = "0.69";
    src = { url = "https://download.savannah.gnu.org/releases/quilt/quilt-0.69.tar.gz";
            sha256 = "555ddffde22da3c86d1caf5a9c1fb8a152ac2b84730437bd39cc08849c9f4852"; };
    deps = [ perl base.bash base.coreutils base.gnused base.gnugrep base.diffutils base.findutilsFinal gnupatch getopt world ];
    nativeTools = hostTools;   # store-only PATH + config.site (recipes1); every tool quilt runs is baked by store path below
    build = ''
      C=${base.coreutils}/bin
      ./configure --prefix="$out" --with-perl=${perl}/bin/perl --with-bash=${base.bash}/bin/bash \
        --with-getopt=${getopt}/bin/getopt --with-sed=${base.gnused}/bin/sed --with-awk=${world}/usr/bin/nawk \
        --with-diff=${base.diffutils}/bin/diff --with-patch=${gnupatch}/bin/patch \
        --with-find=${base.findutilsFinal}/bin/find --with-xargs=${base.findutilsFinal}/bin/xargs \
        --with-date=$C/date --with-cp=$C/cp --with-stat=$C/stat --with-column=$C/true \
        --with-pod2man=${perl}/bin/pod2man --without-rpmbuild --without-7z --without-sendmail --disable-nls
      gmake -j8; gmake install BUILD_ROOT=
      ${chk ''"$out/bin/quilt" --version'' "^0\\.69$"}
      # functional: new patch, add a file, refresh, and the patch names the change
      T=$(mktemp -d /var/tmp/qu.XXXXXX); cd "$T"; echo a > f
      "$out/bin/quilt" new p.diff >/dev/null; "$out/bin/quilt" add f >/dev/null; echo b > f; "$out/bin/quilt" refresh >/dev/null
      ${chk ''cat "$T/patches/p.diff"'' "^\\+b$"}
    '';
  };

  # GNU patch (quilt needs it; illumos patch is not GNU patch).
  gnupatch = mkSrcPkg {
    pname = "gnupatch"; version = "2.8";
    src = { url = "https://mirrors.kernel.org/gnu/patch/patch-2.8.tar.xz";
            sha256 = "f87cee69eec2b4fcbf60a396b030ad6aa3415f192aa5f7ee84cad5e11f7f5ae3"; };
    deps = [ world ]; nativeTools = hostTools;   # store-only PATH + config.site: install/mkdir/locales/O_NOATIME differed by host (wave4 cfg/gnupatch-2.8.diff)
    build = ''
      ${gnulibFix}
      ./configure --prefix="$out" --disable-gcc-warnings
      gmake -j8; gmake install
      ${chk ''"$out/bin/patch" --version'' "^GNU patch 2\\.8"}
    '';
  };

  # util-linux's getopt, standalone (GNU getopt --long), for quilt and scripts that want it.
  getopt = mkSrcPkg {
    pname = "getopt"; version = "1.1.6";
    src = { url = "http://frodo.looijaard.name/system/files/software/getopt/getopt-1.1.6.tar.gz";
            sha256 = "d0bf1dc642a993e7388a1cddfb9409bed375c21d5278056ccca3a0acd09dc5fe"; };
    # GNU install from the store: the world's SysV /usr/sbin/install took `install -m 755 getopt $out/bin` as "copy to /bin/getopt",
    # which only root can write (it did on the build host, as root). Store-only PATH (wave4).
    nativeTools = hostTools;
    build = ''
      sed -i '1i #include <string.h>' gnu/getopt.c
      gmake CC="$CC" prefix="$out" WITHOUT_GETTEXT=1 LIBCGETOPT=0 mandir="$out/share/man"
      gmake install CC="$CC" prefix="$out" WITHOUT_GETTEXT=1 LIBCGETOPT=0 mandir="$out/share/man"
      ${chk ''"$out/bin/getopt" -o a --long all -- --all x'' "^ --all -- .x.$"}
    '';
  };

  xxhash = mkSrcPkg {
    pname = "xxhash"; version = "0.8.3";
    src = { url = "https://github.com/Cyan4973/xxHash/archive/refs/tags/v0.8.3.tar.gz";
            sha256 = "aae608dfe8213dfd05d909a57718ef82f30722c392344583d3f39050c7f29a80"; };
    build = ''
      gmake -j8 CC="$CC" PREFIX="$out" LIBDIR="$out/lib/amd64" lib xxhsum
      gmake install CC="$CC" PREFIX="$out" LIBDIR="$out/lib/amd64" INSTALL=install   # GNU install, the store coreutils (OI had ginstall)
      ${chk ''printf abc | "$out/bin/xxh64sum"'' "^44bc2cf5ad770999 "}
    '';
  };

  # ccache 4: cmake + C++17; zstd (nixChain) + xxhash from the store, no redis/http backends.
  # cmake's find_library searches the host /usr/lib/64 by default (it found the OI host's
  # libxxhash/libzstd, measured): the store prefixes go first and the host dirs are ignored.
  ccache = mkSrcPkg {
    pname = "ccache"; version = "4.11.3";
    src = { url = "https://github.com/ccache/ccache/releases/download/v4.11.3/ccache-4.11.3.tar.xz";
            sha256 = "d5a340e199977b7b1e89c0add794132c977fdc2ecc7ca5451e03d43627a1b1be"; };
    deps = [ world nixChain.zstd xxhash ];
    build = ''
      export PATH=${cmake}/bin:$PATH
      mkdir b; cd b
      cmake .. -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DREDIS_STORAGE_BACKEND=OFF -DHTTP_STORAGE_BACKEND=OFF \
        -DCMAKE_EXE_LINKER_FLAGS=-lsendfile \
        -DENABLE_TESTING=OFF -DENABLE_DOCUMENTATION=OFF -DDEPS=LOCAL \
        -DCMAKE_PREFIX_PATH="${nixChain.zstd};${xxhash}" -DCMAKE_LIBRARY_ARCHITECTURE=amd64 \
        -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" >&2
      grep -q "${xxhash}" CMakeCache.txt || { echo "FATAL: ccache did not take the store xxhash" >&2; grep -i xxhash CMakeCache.txt >&2; exit 1; }
      gmake -j16; gmake install
      ${chk ''"$out/bin/ccache" --version'' "^ccache version 4\\.11\\.3"}
      # functional: a miss then a hit through the store compiler
      export CCACHE_DIR=$W/ccd; printf 'int main(void){return 0;}\n' > t.c
      "$out/bin/ccache" "$CC" -c t.c -o t1.o; "$out/bin/ccache" "$CC" -c t.c -o t2.o
      ${chk ''"$out/bin/ccache" -s'' "[Hh]its: +1 "}
    '';
  };

  # pkg-config (GPL-2.0-or-later): freedesktop's pkg-config 0.29.2, as nixpkgs' pkg-config-unwrapped (pkgconf stays the build tool;
  # this attr was an alias to it until the queue asked for pkg-config itself). Its bundled glib (--with-internal-glib), nixpkgs' two
  # patches (glib's goption.c `bool` member, a keyword in gcc 15; Requires.private only for --static) and its isSunOS flags: GNU
  # libiconv, the system library/include paths it must not print. config.guess runs /usr/bin/uname by path: uname from PATH, as
  # nixpkgs' postPatch. The bundled glib passes gchar ** to iconv(), which GNU libiconv declares const char **: an error by default since
  # gcc 14, a warning here (the call is the same at run time; glibc's char ** prototype hides it on Linux). Tests: `gmake check` (the requires-private patch changes three of them, which nixpkgs deletes too).
  pkg-config = let fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
    np = "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/by-name/pk/pkg-config-unwrapped"; in mkSrcPkg {
    pname = "pkg-config"; version = "0.29.2";
    src = { url = "https://pkg-config.freedesktop.org/releases/pkg-config-0.29.2.tar.gz";
            sha256 = "6fc69c01688c9458a57eb9a1664c9aba372ccda420a02bf4429fe610e7e7d591"; };
    deps = [ world libiconv ]; nativeTools = [ gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${fetch "${np}/gcc-15.patch" "7690e0752571484a7cc33ad8ac2a96ad93c9150e60019e66994c09245358471d"}
      patch -p1 < ${fetch "${np}/requires-private.patch" "4a8899880e15c26aa14428e2599a45c1931f2a5b85e18707ee156287320a0dc5"}
      [ "$(grep -c /usr/bin/uname config.guess glib/config.guess | awk -F: '{s+=$2} END{print s}')" -ge 2 ] || { echo "FATAL: pkg-config uname anchor" >&2; exit 1; }
      sed -i 's|/usr/bin/uname|uname|g' config.guess glib/config.guess
      # the three tests requires-private.patch changes, as nixpkgs (its rm names check/missing, no such file: check-missing is the one
      # that tests --exists over a missing Requires.private); their TESTS entries go too, else gmake has no rule for them
      # and three that assume the default system paths are stripped (-I/usr/include): nixpkgs' bare isSunOS --with-system-include-path
      # is the path "yes", so nothing is stripped there (measured: check-cflags, -sysroot and -variable-override print -I/usr/include where they expect nothing)
      for t in check-requires-private check-gtk check-missing check-cflags check-sysroot check-variable-override; do
        grep -Eq "[[:space:]]$t[[:space:]]" check/Makefile.in || { echo "FATAL: pkg-config TESTS anchor $t" >&2; exit 1; }
        sed -Ei "s/([[:space:]])$t([[:space:]])/\1\2/" check/Makefile.in; rm -f check/$t
      done
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-internal-glib --with-libiconv=gnu \
        --with-system-library-path --with-system-include-path CPPFLAGS="-I${libiconv}/include" LDFLAGS="-L${libiconv}/lib/amd64" CFLAGS="-DENABLE_NLS -Wno-error=incompatible-pointer-types"
      gmake -j8; gmake -j8 check > "$W/pc-check.out" 2>&1 || { grep -B6 -E '^(FAIL|ERROR):' "$W/pc-check.out" >&2; echo "FATAL: pkg-config gmake check" >&2; exit 1; }
      # pkg-config's own suite (automake serial tests: PASS:/FAIL: lines; glib's bundled sub-suites have none): 24 of its 30 run
      n=$(grep -c '^PASS: check-' "$W/pc-check.out"); echo "pkg-config check: $n PASS, $(grep -c '^FAIL' "$W/pc-check.out") FAIL" >&2
      [ "$n" -eq 24 ] && ! grep -q '^FAIL' "$W/pc-check.out" || { echo "FATAL: pkg-config check count" >&2; exit 1; }
      gmake install; rm -f "$out"/bin/*-pkg-config
      ${dropDocs}
      ${chk ''"$out/bin/pkg-config" --version'' "^0\\.29\\.2$"}
      mkdir -p "$W/pc"; printf 'Name: t\nDescription: t\nVersion: 1.2\nRequires.private: u\nCflags: -I/t/include\nLibs: -L/t/lib -lt\n' > "$W/pc/t.pc"
      printf 'Name: u\nDescription: u\nVersion: 1\nLibs: -lu\n' > "$W/pc/u.pc"
      ${chk ''PKG_CONFIG_PATH="$W/pc" "$out/bin/pkg-config" --cflags --libs t'' "^-I/t/include -L/t/lib -lt *$"}
      ${chk ''PKG_CONFIG_PATH="$W/pc" "$out/bin/pkg-config" --static --libs t'' "^-L/t/lib -lt -lu *$"}
      # its default search path is its own store dirs only (chk's regex is single-quoted: no $out in it)
      p=$("$out/bin/pkg-config" --variable=pc_path pkg-config); [ "$p" = "$out/lib/amd64/pkgconfig:$out/share/pkgconfig" ] || { echo "FATAL: pkg-config pc_path $p" >&2; exit 1; }
    '';
  };

  # GNU GDB, from source, as nixpkgs builds it (pkgs/by-name/gd/gdb): out-of-tree, every bfd target, TUI, system
  # readline/zlib/expat, Python, static bfd/opcodes, no sim, system gdbinit in /etc/gdb, NIX_DEBUG_INFO_DIRS patch.
  # 18.1 keeps the native Solaris target (configure.nat sol2: procfs + sol-thread via libthread_db.so.1, which is
  # the world's, hence world in deps). gmp + mpfr (18.1 needs both: target-float.c) in-tree and static, as
  # gcc-src.nix. Departures from nixpkgs: no source-highlight/libipt/debuginfod (no solnix packages; nixpkgs gates
  # debuginfod on elfutils, Linux only), no NLS, and no gcore: the world's native gcore(1) stays first.
  gdb = let fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; }; in mkSrcPkg {
    pname = "gdb"; version = "18.1";
    src = { url = "https://mirrors.kernel.org/gnu/gdb/gdb-18.1.tar.xz";
            sha256 = "cd9fc3fe2b47743840e42c1592d3d87f8302eb18639c0b8b4ba0898002e2348f"; };
    # libiconv: gdb converts every string it prints from the host charset to UTF-32 with iconv(3); the world's iconv
    # modules have no 646/UTF-8 -> UTF-32 (a solnix host: `print "abc"` gave "Unable to find a valid charset", the OI build host
    # with 1395 modules printed it). nixpkgs links GNU libiconv off glibc too (as gettext here, base-src.nix).
    deps = [ world ncurses readline zlib graphics.expat nixChain.xz nixChain.zstd xxhash python3 libiconv ];
    nativeTools = [ perl gnupatch pkgconf gnum4 ] ++ hostTools;   # perl: pod2man for the man pages; m4: in-tree gmp's configure
    build = ''
      patch -p1 < ${../patches/gdb/debug-info-from-env.patch}
      patch -p1 < ${../patches/gdb/ignore-core-note0-segment.patch}   # OI/OmniOS: without it every illumos core aborts gdb
      # catch syscall: the procfs target + sol2 tdep parts, and the name table generated from the gate's header (tracks the gate)
      patch -p1 < ${../patches/gdb/catch-syscall-procfs.patch}
      sh ${../patches/gdb/gen-syscalls-xml.sh} "$gate/usr/include/sys/syscall.h" > gdb/syscalls/illumos.xml
      tar xf ${fetch "https://mirrors.kernel.org/gnu/gmp/gmp-6.3.0.tar.xz" "a3c2b80201b89e68616f4ad30bc66aee4927c3ce50e33929ca819d5c43538898"}; mv gmp-6.3.0 gmp
      tar xf ${fetch "https://mirrors.kernel.org/gnu/mpfr/mpfr-4.2.1.tar.xz" "277807353a6726978996945af13e52829e3abd7a9a5b7fb2793894e18f1fcbb2"}; mv mpfr-4.2.1 mpfr
      # nixpkgs: regenerate the man pages so gdbinit(5) names the system gdbinit (the shipped ones say "not enabled")
      rm gdb/doc/*.1 gdb/doc/*.5 gdb/doc/GDBvn.texi
      mkdir _build; cd _build
      T=x86_64-pc-solaris2.11
      # ABI unset: mk-src-pkg exports ABI=64, and the in-tree gmp (configured from gmake, host none-*) rejects it.
      # (GNU libiconv's iconv.h declares const char ** in C and C++ alike, so configure's iconv-prototype probe, run in C,
      # holds for gdb's C++; against the gate's <iconv.h> it did not: g++ predefines _XPG6, which switches it to char **.)
      ( unset ABI
      # -L gcc.lib first: gdb links through libtool, which found -latomic as the COMPILER's libatomic.la and added its
      # libdir (gcc out, build-time only) as -R (closure gate, measured); a plain .so found first adds no rpath.
      CFLAGS=-O2 CXXFLAGS=-O2 LDFLAGS="-L$gccLib/amd64" MAKEINFO=true ../configure --prefix="$out" \
        --build=$T --host=$T --target=$T --enable-targets=all --enable-64-bit-bfd --disable-werror \
        --disable-install-libbfd --disable-shared --enable-static --enable-tui --with-curses \
        --with-system-readline --with-system-zlib --with-expat --with-lzma --with-zstd --with-xxhash \
        --with-python=${python3}/bin/python3 --without-guile --disable-sim --without-debuginfod \
        --disable-source-highlight --disable-nls --with-static-standard-libraries=no \
        --with-libiconv-prefix=${libiconv} --with-system-gdbinit=/etc/gdb/gdbinit --with-system-gdbinit-dir=/etc/gdb/gdbinit.d \
        --with-auto-load-safe-path='$debugdir:$datadir/auto-load'
      gmake -j16 MAKEINFO=true; gmake install MAKEINFO=true )
      rm -f "$out/bin/gcore" "$out/share/man/man1/gcore.1"
      # `info gdb`: keep the shipped gdb/annotate manuals (dropDocs deleted them); bfd.info is binutils', as nixpkgs
      # removes it. The profile's info dir is built by documentation.nix, so no per-package dir file.
      rm -rf "$out/share/doc" "$out/share/info/bfd.info" "$out/share/info/dir"
      # gdb-add-index: solnix ships binutils' objcopy/readelf only as gobjcopy/greadelf (OI layout), so pin them, and
      # this gdb, by store path (nixpkgs pins its scripts' tools the same way).
      sed -i -e 's@^GDB=.*@GDB=''${GDB:="'"$out"'/bin/gdb"}@' \
        -e 's@^OBJCOPY=.*@OBJCOPY=''${OBJCOPY:=${base.binutils}/bin/gobjcopy}@' \
        -e 's@^READELF=.*@READELF=''${READELF:=${base.binutils}/bin/greadelf}@' "$out/bin/gdb-add-index"
      grep -q "^OBJCOPY=.*${base.binutils}/bin/gobjcopy" "$out/bin/gdb-add-index" || { echo "FATAL: gdb-add-index not pinned" >&2; exit 1; }
      # libstdc++ pretty printers. gcc installs them in its compiler out (share/gcc-*/python and lib/libstdc++*-gdb.py),
      # not in gcc.lib, which is what a C++ program loads; nixpkgs' gcc moves both into lib. Moving them here moves every
      # C++ package, so gdb carries a copy: the printers in $out/share, and an auto-load script per libstdc++ under
      # $datadir/auto-load/<realpath of the .so> (already in the safe path; Fedora's layout). gcc's own -gdb.py names the
      # compiler out, so the stub here names only $out.
      # shortcut: printers match the gcc these drvs build with; upgrade by moving them into gcc.lib at the next gcc rebuild.
      gv=$(basename "$(ls -d "$gcc"/share/gcc-*)")
      mkdir -p "$out/share/$gv"; cp -R "$gcc/share/$gv/python" "$out/share/$gv/"
      for so in "$gccLib"/libstdc++.so.6.*[0-9] "$gccLib"/amd64/libstdc++.so.6.*[0-9]; do
        mkdir -p "$out/share/gdb/auto-load$(dirname "$so")"
        printf 'import sys, gdb\nsys.path.insert(0, "%s")\nfrom libstdcxx.v6 import register_libstdcxx_printers\nregister_libstdcxx_printers(gdb.current_objfile())\n' \
          "$out/share/$gv/python" > "$out/share/gdb/auto-load$so-gdb.py"
      done
      [ -f "$out/share/$gv/python/libstdcxx/v6/printers.py" ] && ls "$out"/share/gdb/auto-load/nix/store/*/lib/amd64/libstdc++.so.6.*-gdb.py >/dev/null \
        || { echo "FATAL: libstdc++ printers not installed" >&2; exit 1; }
      # the checks below run gdb's Python: without this they write __pycache__/*.pyc into $out, stamped with the .py
      # mtimes of this build, so `nix-store --check` differed in those 2 bytes per file (measured, v4)
      export PYTHONDONTWRITEBYTECODE=1
      ${chk ''"$out/bin/gdb" --version'' "^GNU gdb \\(GDB\\) 18\\.1$"}
      ${chk ''"$out/bin/gdb" -nx -batch -ex "python print(1+1)"'' "^2$"}
      ${chk ''NIX_DEBUG_INFO_DIRS=/nix-debug-probe "$out/bin/gdb" -nx -batch -ex "show debug-file-directory"'' "/nix-debug-probe"}
      ${chk ''"$out/bin/gdb" --configuration'' "with-system-gdbinit=/etc/gdb/gdbinit"}
      n=$(/usr/bin/elfdump -d "$out/bin/gdb" | awk '$2=="NEEDED"{print $4}')
      # (the OI build host's own iconv modules would mask a missing libiconv here; the NEEDED check below does not)
      ${chk ''"$out/bin/gdb" -nx -batch -ex 'print "abc"' '' "^\\$1 = .abc.$"}
      ${chk ''"$out/bin/gdb" -nx -batch -ex 'set host-charset UTF-8' -ex 'print "abc"' '' "^\\$1 = .abc.$"}
      for l in libreadline libncursesw libpython3 libexpat liblzma libzstd libxxhash libz.so libstdc++ libiconv; do
        echo "$n" | grep -q "^$l" || { echo "FATAL: gdb does not NEED $l: $n" >&2; exit 1; }
      done
      if echo "$n" | grep -Eq '^lib(termcap|curses)\.'; then echo "FATAL: gdb NEEDs an SVR4 curses: $n" >&2; exit 1; fi
      ${chk ''"$out/bin/gdb" -nx -batch -ex 'python import gdb.types, gdb.printing; print("pymods-ok")' '' "^pymods-ok$"}
      grep -q 'name="write" number="4"' "$out/share/gdb/syscalls/illumos.xml" || { echo "FATAL: no illumos syscall table" >&2; exit 1; }
      ${chk ''"$out/bin/gdb" -nx -batch -ex 'set osabi Solaris' -ex 'catch syscall write' -ex 'catch syscall waitsys' '' "^Catchpoint 2 \\(syscall .waitid. \\[107\\]\\)$"}
      [ -f "$out/share/info/gdb.info" ] || { echo "FATAL: gdb.info missing" >&2; exit 1; }
      [ -z "$(find "$out" -name __pycache__)" ] || { echo "FATAL: __pycache__ in $out" >&2; exit 1; }
      [ -f "$out/share/man/man1/gdb.1" ] && grep -q /etc/gdb/gdbinit "$out/share/man/man5/gdbinit.5" \
        || { echo "FATAL: gdb man pages missing or not regenerated" >&2; exit 1; }
    '';
  };
}
