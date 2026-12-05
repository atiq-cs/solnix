# cli/c-rq2.nix -- C libraries and tools the build queue has user-request jobs for (lane recipes1, 2026-12-05), as ./c-rq1.nix: each
# attr's drv pname and version are the x86 queue job's (pname, target). A new file, so no served drv moves; x86 only (null gtkMeson
# on aarch64 drops it). Store-only builds (nativeTools), each with an in-build check that runs the result on real input. Sources,
# patches and flags are nixpkgs f4a03c0's, pinned by sha256 (equal to nixpkgs' flat or NAR hash, measured); where a recipe departs
# from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, autoreconfTools, autoreconf, gnupatch, cmake, gmp6, popt, cmocka, readline, ... }:
let
  inherit (base) gzip;
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  # a C test program against the just-installed library: <src> <link flags>
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
in {
  # boehmgc (Boehm-GC): the Boehm-Demers-Weiser conservative garbage collector, as nixpkgs' boehmgc (pname boehm-gc there; the queue
  # job's is boehmgc): the GitHub tag (autoreconf), --enable-cplusplus --with-libatomic-ops=none --enable-mmap, its test suite
  # (doCheck). Shared only, libdir lib/amd64. Check: a program allocates 10^6 objects through GC_MALLOC and reads them back.
  boehmgc = mkSrcPkg {
    pname = "boehmgc"; version = "8.2.12";
    src = gh "bdwgc/bdwgc" "refs/tags/v8.2.12" "d09001f45dabf1c29a5df3e63020a4bab5ad4aad69137bb07100c717e2ecba0b";
    deps = [ world ]; nativeTools = autoreconfTools ++ hostTools;
    build = ''
      ${autoreconf}
      # LDFLAGS -L gcc.lib: libtool found libstdc++.la in the compiler out and baked that libdir into libgccpp/libgctba as -R (closure
      # gate, measured), as c-recipes2.nix's gmp6
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-cplusplus --with-libatomic-ops=none --enable-mmap \
        LDFLAGS="-L$gccLib/amd64"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      ${tprog ''#include <gc.h>
#include <stdio.h>
int main(void){ GC_INIT(); long s = 0; for (int i = 0; i < 1000000; i++) { int *p = GC_MALLOC(sizeof *p * 4); p[3] = i; s += p[3] % 7; }
printf("ok %ld %d\n", s, GC_get_heap_size() > 0); return 0; }'' "-lgc"}
      ${chk ''"$W/t"'' "^ok 2999997 1$"}
    '';
  };

  # unixodbc (LGPL-2.1-or-later): the unixODBC driver manager (libodbc, isql, odbcinst), as nixpkgs: the GitHub tag (autoreconf),
  # --disable-gui --sysconfdir=/etc, on readline. Check: odbcinst prints its configuration paths, and a program links libodbc and
  # allocates an environment handle.
  unixodbc = mkSrcPkg {
    pname = "unixodbc"; version = "2.3.14";
    src = gh "lurcher/unixODBC" "refs/tags/v2.3.14" "3bd23171aca274820ef5cb4961b191adf2cf98509bea4d1b1b0a8630359ee2fb";
    deps = [ world readline ]; nativeTools = autoreconfTools ++ hostTools;
    build = ''
      # configure takes Solaris threads (-lthread, <thread.h>) wherever mutex_lock links, and then odbcinst's own static mutex_exit()
      # clashes with the one illumos' <synch.h> declares (measured). Treat solaris as configure treats AIX: pthreads, as on Linux.
      [ "$(grep -c '^    	"aix"\*)$' configure.ac)" = 1 ] || { echo "FATAL: unixodbc aix anchor" >&2; exit 1; }
      sed -i 's/^    	"aix"\*)$/    	"aix"*|"solaris"*)/' configure.ac
      ${autoreconf}
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-gui --sysconfdir=/etc
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/bin/odbcinst" -j'' "^unixODBC 2\\.3\\.14"}
      ${tprog ''#include <sql.h>
#include <sqlext.h>
#include <stdio.h>
int main(void){ SQLHENV e; SQLRETURN r = SQLAllocHandle(SQL_HANDLE_ENV, SQL_NULL_HANDLE, &e);
SQLSetEnvAttr(e, SQL_ATTR_ODBC_VERSION, (void *) SQL_OV_ODBC3, 0); printf("env %d\n", SQL_SUCCEEDED(r)); SQLFreeHandle(SQL_HANDLE_ENV, e); return 0; }'' "-lodbc"}
      ${chk ''"$W/t"'' "^env 1$"}
    '';
  };

  # glpk (GPL-3.0-or-later): the GNU Linear Programming Kit (libglpk, glpsol), --with-gmp, as nixpkgs: Sage's error_recovery patch and
  # Debian's gcc-15 patch (in c-fixups/), its test suite (doCheck). Departs from nixpkgs: no libmysqlclient (glpk's MathProg
  # table driver for MySQL dlopens it at run time; nixpkgs links it), so the mysql_config substitution has nothing to edit. Check:
  # glpsol solves a two-variable LP.
  glpk = mkSrcPkg {
    pname = "glpk"; version = "5.0";
    src = { url = "https://ftp.gnu.org/gnu/glpk/glpk-5.0.tar.gz"; sha256 = "4a1013eebb50f728fc601bdd833b0b2870333c3b3e5a816eeba921d95bec6f15"; };
    deps = [ world gmp6 ]; nativeTools = [ gnupatch ] ++ autoreconfTools ++ hostTools;
    build = ''
      # c-fixups/glpk-error-recovery.patch: Sage's (sagemath/sage d3c1f607 build/pkgs/glpk/patches/error_recovery.patch, as fetched);
      # c-fixups/glpk-gcc-15.patch: Debian glpk 5.0-2's gcc-15.patch, nixpkgs' fetchDebianPatch output (sha256-wuWPYqJK...).
      # Kept in the tree: sources.debian.org answers 404 for it now (measured 2026-12-05; salsa has the same hunks).
      patch -p1 < ${./c-fixups/glpk-error-recovery.patch}
      patch -p1 < ${./c-fixups/glpk-gcc-15.patch}
      # autoreconf: the tarball's ltmain.sh (libtool 2.4) defaults GREP/SED to /usr/bin/grep and /usr/bin/sed, which land in the
      # generated libtool (host-path scan, measured); the store libtool's does not
      ${autoreconf}
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --with-gmp
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      printf 'var x >= 0;\nvar y >= 0;\nmaximize z: 3*x + 2*y;\ns.t. a: x + y <= 4;\ns.t. b: x + 3*y <= 6;\nsolve;\nprintf "z=%%g x=%%g\\n", z, x;\nend;\n' > "$W/t.mod"
      ${chk ''"$out/bin/glpsol" --math "$W/t.mod"'' "^z=12 x=4$"}
    '';
  };

  # croaring (Apache-2.0 OR MIT): Roaring compressed bitmaps in C, shared, as nixpkgs: its fix-pkg-config patch (absolute libdir and
  # includedir in roaring.pc), ROARING_USE_CPM off, the unit tests on the store cmocka (doCheck). Check: a program fills a bitmap and
  # counts it.
  croaring = mkSrcPkg {
    pname = "croaring"; version = "5.4.0";
    src = gh "RoaringBitmap/CRoaring" "refs/tags/v5.4.0" "45721e700880556d69e327da2fc322394960b8b85120f716c38615429c92e932";
    deps = [ world cmocka ]; nativeTools = [ cmake gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${./c-fixups/croaring-fix-pkg-config.patch}
      cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
        -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" -DBUILD_SHARED_LIBS=ON -DROARING_USE_CPM=OFF \
        -DENABLE_ROARING_BENCHMARKS=OFF >&2
      cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2
      # the test programs find the build tree's libraries by LD_LIBRARY_PATH (CMAKE_SKIP_RPATH: no build-tree RUNPATH)
      ( cd _b && LD_LIBRARY_PATH="$(find "$PWD" -name '*.so*' -exec dirname {} \; | sort -u | tr '\n' ':')" ctest --output-on-failure -j''${NIX_BUILD_CORES:-4} ) >&2
      cmake --install _b >&2
      grep -qx "libdir=$out/lib/amd64" "$out/lib/amd64/pkgconfig/roaring.pc" || { echo "FATAL: roaring.pc libdir" >&2; exit 1; }
      ${tprog ''#include <roaring/roaring.h>
#include <stdio.h>
int main(void){ roaring_bitmap_t *r = roaring_bitmap_create(); for (uint32_t i = 0; i < 100000; i += 3) roaring_bitmap_add(r, i);
printf("card %llu %d\n", (unsigned long long) roaring_bitmap_get_cardinality(r), roaring_bitmap_contains(r, 99999)); roaring_bitmap_free(r); return 0; }'' "-lroaring"}
      ${chk ''"$W/t"'' "^card 33334 1$"}
    '';
  };

  # logrotate (GPL-2.0-or-later): rotates, compresses and mails system logs, as nixpkgs: the GitHub tag (autoreconf), on popt, the
  # store gzip as its compress/uncompress commands, its test suite (doCheck). No ACL support (nixpkgs' aclSupport is Linux's libacl;
  # illumos ACLs are not that API), as nixpkgs off Linux. Check: a log rotates and compresses under a private state file.
  logrotate = mkSrcPkg {
    pname = "logrotate"; version = "3.22.0";
    src = gh "logrotate/logrotate" "refs/tags/3.22.0" "f55b0f105f8ff145ea5b98166247d0c5d107f7fa8e8708130a2213dbde992db9";
    deps = [ world popt ]; nativeTools = [ gzip ] ++ autoreconfTools ++ hostTools;
    build = ''
      ${autoreconf}
      ./configure --prefix="$out" --with-compress-command=${gzip}/bin/gzip --with-uncompress-command=${gzip}/bin/gunzip --with-acl=no
      # The tests name /bin/date and treat `date --date "1 hour ago"` exiting 0 as GNU date; illumos date ignores the option and
      # exits 0, so test 50's hour-ago branch ran on the current hour (measured). They take the store's GNU date instead.
      [ "$(grep -l '/bin/date' test/test-*.sh | wc -l)" -ge 5 ] || { echo "FATAL: logrotate /bin/date anchor" >&2; exit 1; }
      sed -i "s@/bin/date@$(command -v date)@g" test/test-*.sh
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      ${chk ''"$out/sbin/logrotate" --version'' "^logrotate 3\\.22\\.0"}
      mkdir -p "$W/lr"; printf 'line\n' > "$W/lr/a.log"
      printf '%s {\n  rotate 2\n  compress\n}\n' "$W/lr/a.log" > "$W/lr/conf"
      "$out/sbin/logrotate" -f -s "$W/lr/state" "$W/lr/conf"
      ${chk ''ls "$W/lr"'' "^a\\.log\\.1\\.gz$"}
    '';
  };
}
