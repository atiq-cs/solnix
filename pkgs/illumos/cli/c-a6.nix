# cli/c-a6.nix -- small C leaves that the x86 and aarch64 queues both have jobs for and no solnix recipe served (arch4 lane A6,
# 2026-11-25; the orchestrator's option (b): one shared cli/ file, so both arches build the same recipe text). Each attr's drv pname
# and version are the queue job's (pname, target), so the builders' eval match (solnix-builder.sh eplan) turns the job into a build.
# A new file, so no served drv moves. x86 takes it through cli (gtkMeson non-null: ed's .tar.lz needs c-recipes4.nix's lzip);
# aarch64 takes it from cliQ (../aarch64/a64r-pkgs.nix), where mk-src-pkg's lp64Fix turns lib/amd64 into lib. Store-only builds
# (nativeTools), each with an in-build check that runs it on real input. Sources, patches and flags are nixpkgs f4a03c0's, pinned by
# sha256 (equal to nixpkgs' flat or NAR hash, measured); ed 1.22.6 is the queue's target (nixpkgs f4a03c0 has 1.22.5). Where a
# recipe departs from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, scrub, hostTools, autoreconfTools, autoreconf, cmake, gnupatch, perl, automake, lzip, bzip2-bin, ... }:
let
  inherit (base) zlib ncurses;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # a file of nixpkgs f4a03c0 (a package's own patch), by its sha256
  npFile = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}" sha256;
  # cmake projects: the store cmake, store prefixes only, -j from --cores (c-qnew8.nix's cmakeB)
  cmakeB = dir: extra: ''
    cmake -S ${dir} -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
      -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" ${extra} >&2
    cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2; cmake --install _b >&2
  '';
  # a C test program against the just-installed library: <src> <link flags>
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
  # configure into $out (nixpkgs' default --disable-static), build, run the package's own tests, install
  ac = flags: ''
    ./configure --prefix="$out" --libdir="$out/lib/amd64" ${flags}
    gmake -j''${NIX_BUILD_CORES:-4}
    gmake check
    gmake install
  '';
  # fail unless <file> holds exactly <n> lines matching <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
in {
  # lz4 (BSD-2-Clause lib, GPL-2.0-or-later cli): the LZ4 compressor, cmake (build/cmake) as nixpkgs, with nixpkgs' CVE-2025-62813
  # patch. Check: a compress/decompress round trip through the cli and the library's frame API.
  lz4 = mkSrcPkg {
    pname = "lz4"; version = "1.10.0";
    src = { url = "https://codeload.github.com/lz4/lz4/tar.gz/refs/tags/v1.10.0";
            sha256 = "537512904744b35e232912055ccf8ec66d768639ff3abe5788d90d792ec5f48b"; };
    deps = [ world ]; nativeTools = [ cmake gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${fetch "https://github.com/lz4/lz4/commit/f64efec011c058bd70348576438abac222fe6c82.patch" "d3ce935156e92248659531cfda7a25ab0ffb01f1fde3f3c8f9ec1951d096e3b1"} >&2
      ${cmakeB "build/cmake" ""}
      ${chk ''"$out/bin/lz4" --version'' "v1\\.10\\.0"}
      printf 'solnix lz4\n%.0s' $(seq 1 200) > "$W/in"
      ${chk ''"$out/bin/lz4" -q -9 "$W/in" "$W/in.lz4" && "$out/bin/lz4" -q -dc "$W/in.lz4" | cmp - "$W/in" && echo same'' "^same$"}
      ${tprog ''#include <lz4frame.h>
#include <stdio.h>
#include <string.h>
int main(void){ char in[4096], c[8192], d[4096]; for (int i = 0; i < 4096; i++) in[i] = (char)(i % 13);
size_t n = LZ4F_compressFrame(c, sizeof c, in, sizeof in, NULL); if (LZ4F_isError(n)) return 1;
LZ4F_dctx *x; LZ4F_createDecompressionContext(&x, LZ4F_VERSION); size_t dn = sizeof d, sn = n;
LZ4F_decompress(x, d, &dn, c, &sn, NULL); LZ4F_freeDecompressionContext(x);
printf("ok %d %d\n", LZ4F_getVersion(), dn == sizeof in && !memcmp(in, d, dn)); return 0; }'' "-llz4"}
      ${chk ''"$W/t"'' "^ok 100 1$"}
    '';
  };

  # ed (GPL-3.0-or-later): GNU ed, its own configure (CC= as nixpkgs), the GNU .tar.lz (GNU tar unpacks it with lzip on PATH).
  # Check: ed's own `make check`, and a substitution on a file.
  ed = mkSrcPkg {
    pname = "ed"; version = "1.22.6";
    src = { url = "https://ftpmirror.gnu.org/gnu/ed/ed-1.22.6.tar.lz";
            sha256 = "3f33b22135219c39c3c695f7b7171c2567d3e2a17c798c0a90607320cbb268f2"; };
    deps = [ world ]; nativeTools = [ lzip ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" CC="$CC"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake check; gmake install
      rm -f "$out/share/info/dir"
      ${chk ''"$out/bin/ed" --version'' "^GNU ed 1\\.22\\.6"}
      printf 'one\ntwo\n' > "$W/f"
      ${chk ''printf ',s/two/three/\nw\nq\n' | "$out/bin/ed" -s "$W/f" && cat "$W/f"'' "^three$"}
    '';
  };

  # time (GPL-3.0-or-later): GNU time, autotools, the info page in its own output as nixpkgs. Check: the child's exit status and
  # a format string.
  time = mkSrcPkg {
    pname = "time"; version = "1.10";
    src = { url = "https://ftpmirror.gnu.org/gnu/time/time-1.10.tar.xz";
            sha256 = "706bf7b8444ca9eb9037e9eda18e1d0eb7c2327ae7d8c2ce3a4823c5f80c7b11"; };
    deps = [ world ]; nativeTools = hostTools;
    docOutputs = [ "info" ];
    build = ''
      ${ac ""}
      ${chk ''"$out/bin/time" --version'' "^time \\(GNU Time\\) 1\\.10"}
      ${chk ''"$out/bin/time" -f "status %x" sh -c "exit 3"'' "^status 3$"}
    '';
  };

  # unifdef (BSD-2-Clause): removes #ifdef'ed lines, its own Makefile (prefix=$out DESTDIR= as nixpkgs), with nixpkgs' gcc15
  # patch. No test suite, as nixpkgs (two of its tests compare GNU diff's and cc's messages). Check: one -D run.
  unifdef = mkSrcPkg {
    pname = "unifdef"; version = "2.12";
    src = { url = "https://dotat.at/prog/unifdef/unifdef-2.12.tar.xz";
            sha256 = "43ce0f02ecdcdc723b2475575563ddb192e988c886d368260bc0a63aee3ac400"; };
    deps = [ world ]; nativeTools = [ gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npFile "by-name/un/unifdef/unifdef-fix-build-with-gcc15.patch" "ab44f1d12f3f8c38a2887cbb7281b69115ed4c892d1152e7b2b40af78e3fbac7"} >&2
      gmake -j''${NIX_BUILD_CORES:-4} CC="$CC"; gmake install prefix="$out" DESTDIR=
      printf '#ifdef A\nyes\n#else\nno\n#endif\n' > "$W/t.h"
      ${chk ''"$out/bin/unifdef" -DA "$W/t.h"'' "^yes$"}
    '';
  };

  # hello (GPL-3.0-or-later): GNU Hello, autotools, `make check` as nixpkgs. --disable-nls: nixpkgs links GNU gettext; here the
  # message catalogs would need it too, and the greeting is the same without them.
  hello = mkSrcPkg {
    pname = "hello"; version = "2.12.3";
    src = { url = "https://ftpmirror.gnu.org/gnu/hello/hello-2.12.3.tar.gz";
            sha256 = "0d5f60154382fee10b114a1c34e785d8b1f492073ae2d3a6f7b147687b366aa0"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      ${ac "--disable-nls"}
      rm -f "$out/share/info/dir"
      ${chk ''"$out/bin/hello" --version'' "^hello \\(GNU Hello\\) 2\\.12\\.3"}
      ${chk ''"$out/bin/hello"'' "^Hello, world!$"}
    '';
  };

  # sharutils (GPL-3.0-or-later): shar/unshar/uuencode/uudecode, autotools, with nixpkgs' patches and its test edits (-s
  # submitter: no passwd lookup). nixpkgs also has two m4 patches (stdbool, getcwd under gcc 15's C23) and runs autoreconf for
  # them; mk-src-pkg's wrappers pin -std=gnu17, so the shipped configure is kept and those two are left out (applied, they only
  # make the Makefile rerun aclocal-1.14).
  # --disable-nls as hello. Check: its own tests, and a shar archive that unpacks back to the same bytes.
  sharutils = mkSrcPkg {
    pname = "sharutils"; version = "4.15.2";
    src = { url = "https://ftpmirror.gnu.org/gnu/sharutils/sharutils-4.15.2.tar.xz";
            sha256 = "2b05cff7de5d7b646dc1669bc36c35fdac02ac6ae4b6c19cb3340d87ec553a9a"; };
    deps = [ world ]; nativeTools = [ gnupatch ] ++ hostTools;
    build = ''
      for p in ${fetch "https://sources.debian.org/data/main/s/sharutils/1:4.15.2-2+deb9u1/debian/patches/01-fix-heap-buffer-overflow-cve-2018-1000097.patch" "bd2fbd5bb30a02a7d5c41c61e1e4282284910029bfc5d25e912a9d8758d7e0a5"} \
        ${fetch "https://sources.debian.org/data/main/s/sharutils/1:4.15.2-4/debian/patches/02-fix-ftbfs-with-glibc-2.28.patch" "6c6e210e09fb9ffd1411a0bfa3a8ea0864adeae117c15973341625ed2c967796"} \
        ${fetch "https://lists.gnu.org/archive/html/bug-gnu-utils/2020-01/txtDL8i6V6mUU.txt" "27880fbf6e51a01331580cfbbc5ca714b274b885e375cfc298d64750a42a6bd0"} \
        ${fetch "https://lists.gnu.org/archive/html/bug-gnu-utils/2020-01/txt5Z_KZup0yN.txt" "e8d95fbdc9ba4c5f4c57713c07688e6d70dcafbc1b6bdb5d5d0b9d01cc3fedb9"} \
        ${npFile "by-name/sh/sharutils/gcc15-c23-port.patch" "743ffe131f0185e5bf3f8e99463b0b59297cc9b8b71822f3caf069cc65fa8dd8"}; do
        patch -p1 < "$p" >&2
      done
      ${anchor "tests/shar-1" 1 "\${SHAR}"} ; ${anchor "tests/shar-2" 1 "\${SHAR}"}
      sed -i 's/\''${SHAR}/\''${SHAR} -s submitter/g' tests/shar-1 tests/shar-2
      sed -i 's/^AR = ar$//' intl/Makefile.in
      ${ac "--disable-nls CFLAGS=\"-O2 -Wno-implicit-function-declaration\""}
      rm -f "$out/share/info/dir"
      ${chk ''"$out/bin/shar" --version'' "^shar \\(GNU sharutils\\) 4\\.15\\.2"}
      mkdir -p "$W/a" "$W/b"; printf 'solnix\001\002\n' > "$W/a/f"
      ${chk ''cd "$W/a" && "$out/bin/shar" -s solnix f > "$W/x.shar" && cd "$W/b" && PATH="$out/bin:$PATH" sh "$W/x.shar" > /dev/null && cmp "$W/a/f" "$W/b/f" && echo same'' "^same$"}
    '';
  };

  # libdaemon (LGPL-2.1-or-later): a library for writing UNIX daemons, autotools as nixpkgs (its include patch, --disable-lynx).
  # Its 2008 config.sub predates aarch64 (aarch64's --build is refused), so automake's current config.sub/guess replace it, as
  # nixpkgs' updateAutotoolsGnuConfigScriptsHook does. Check: its own tests, and a pid-file round trip.
  libdaemon = mkSrcPkg {
    pname = "libdaemon"; version = "0.14";
    src = { url = "https://0pointer.de/lennart/projects/libdaemon/libdaemon-0.14.tar.gz";
            sha256 = "fd23eb5f6f986dcc7e708307355ba3289abe03cc381fc47a80bca4a50aa6b834"; };
    deps = [ world ]; nativeTools = [ gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npFile "by-name/li/libdaemon/fix-includes.patch" "6f27a2acc2707b91320190a7946b18f0a34ed68acf0c282e6ec08ee8345b0739"} >&2
      cp ${automake}/share/automake-1.20/config.sub ${automake}/share/automake-1.20/config.guess .; chmod u+w config.sub config.guess
      ${ac "--disable-static --disable-lynx"}
      ${tprog ''#include <libdaemon/dpid.h>
#include <stdio.h>
#include <unistd.h>
static const char *pf(void) { return PIDF; }
int main(void){ daemon_pid_file_proc = pf; if (daemon_pid_file_create()) return 1; pid_t p = daemon_pid_file_is_running();
daemon_pid_file_remove(); printf("ok %d\n", p == getpid()); return 0; }'' "-DPIDF=\\\"$W/t.pid\\\" -ldaemon"}
      ${chk ''"$W/t"'' "^ok 1$"}
    '';
  };

  # lhasa (ISC): LHA/LArc archive extraction (lha) and its library, autotools as nixpkgs (no test suite, as nixpkgs: its
  # test-dry-run fails on illumos). Check: a listing of a LArc test archive.
  lhasa = mkSrcPkg {
    pname = "lhasa"; version = "0.6.0";
    src = { url = "https://soulsphere.org/projects/lhasa/lhasa-0.6.0.tar.gz";
            sha256 = "9840154367f73e9d9c3196f944a121ab4d398d84e921c8fe8fca8a931274aed7"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/bin/lha" 2>&1 || true'' "^Lhasa v0\\.6\\.0 "}
      ${chk ''"$out/bin/lha" -l test/archives/larc333/long.lzs'' "long\\.txt$"}
    '';
  };

  # duktape (MIT): an embeddable JavaScript engine, its two Makefiles as nixpkgs (the duk cli, then the shared library).
  # LD_SONAME_ARG=-h: the Makefile's -soname is GNU ld's spelling; illumos ld's is -h. Check: duk runs a script, and a program
  # against libduktape evaluates one.
  duktape = mkSrcPkg {
    pname = "duktape"; version = "2.7.0";
    src = { url = "https://duktape.org/duktape-2.7.0.tar.xz";
            sha256 = "90f8d2fa8b5567c6899830ddef2c03f3c27960b11aca222fa17aa7ac613c2890"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      # __EXTENSIONS__: duk_bi_date_unix.c calls gmtime_r/localtime_r/strptime, which illumos headers show only with it
      export LDFLAGS=-lm CPPFLAGS=-D__EXTENSIONS__
      gmake -j''${NIX_BUILD_CORES:-4} -f Makefile.cmdline CC="$CC"
      gmake -j''${NIX_BUILD_CORES:-4} -f Makefile.sharedlibrary CC="$CC" INSTALL_PREFIX="$out" LIBDIR=/lib/amd64 LD_SONAME_ARG=-h
      mkdir -p "$out/bin"; cp duk "$out/bin/"
      gmake -f Makefile.sharedlibrary install CC="$CC" INSTALL_PREFIX="$out" LIBDIR=/lib/amd64 LD_SONAME_ARG=-h
      printf 'print(6 * 7);\n' > "$W/t.js"
      ${chk ''"$out/bin/duk" "$W/t.js"'' "^42$"}
      ${tprog ''#include <duktape.h>
#include <stdio.h>
int main(void){ duk_context *c = duk_create_heap_default(); duk_eval_string(c, "[1,2,3].map(function(x){return x*x;}).join()");
printf("%s %ld\n", duk_get_string(c, -1), (long)DUK_VERSION); duk_destroy_heap(c); return 0; }'' "-lduktape -lm"}
      ${chk ''"$W/t"'' "^1,4,9 20700$"}
    '';
  };

  # json_c (MIT): the json-c library under the queue's pname (nixpkgs' attr json_c, its drv pname json-c), cmake as nixpkgs
  # (BUILD_APPS off). Check: a parse and a serialization through the library.
  json_c = mkSrcPkg {
    pname = "json_c"; version = "0.18";
    src = { url = "https://codeload.github.com/json-c/json-c/tar.gz/refs/tags/json-c-0.18-20240915";
            sha256 = "3112c1f25d39eca661fe3fc663431e130cc6e2f900c081738317fba49d29e298"; };
    deps = [ world ]; nativeTools = [ cmake ] ++ hostTools;
    build = ''
      ${cmakeB "." "-DBUILD_APPS=OFF"}
      ${tprog ''#include <json-c/json.h>
#include <stdio.h>
int main(void){ json_object *o = json_tokener_parse("{\"a\":[1,2,42]}"); if (!o) return 1; json_object *a;
if (!json_object_object_get_ex(o, "a", &a)) return 1; printf("%d %s %s\n", json_object_get_int(json_object_array_get_idx(a, 2)),
json_object_to_json_string_ext(a, JSON_C_TO_STRING_PLAIN), json_c_version()); json_object_put(o); return 0; }'' "-ljson-c"}
      ${chk ''"$W/t"'' "^42 \\[1,2,42\\] 0\\.18$"}
    '';
  };

  # apr (Apache-2.0): the Apache Portable Runtime, autotools after autoreconf as nixpkgs (its configure.in patch), `make check`.
  # nixpkgs removes test/testsock.* (its sandbox has no network); that breaks the sockchild build here, and an unsandboxed illumos
  # build has loopback, so the test stays. One output (nixpkgs splits dev; its build dir goes to share/build as there).
  # Check: apr's own tests and a program that formats the version and a time through the library.
  apr = mkSrcPkg {
    pname = "apr"; version = "1.7.6";
    src = { url = "https://archive.apache.org/dist/apr/apr-1.7.6.tar.bz2";
            sha256 = "49030d92d2575da735791b496dc322f3ce5cff9494779ba8cc28c7f46c5deb32"; };
    deps = [ world ]; nativeTools = [ bzip2-bin gnupatch ] ++ autoreconfTools ++ hostTools;
    build = ''
      patch -p1 < ${npFile "by-name/ap/apr/cross-assume-dev-zero-mmappable.patch" "09ecef986e8891b17926bba5fd2744c71dccdbb848f68862419cc904d5440da6"} >&2
      ${autoreconf}
      ${ac "--disable-static --with-installbuilddir=\"$out/share/build\""}
      # apr-1-config and share/build record the build's cc wrapper, the gate proto and gcc: build-time only. apr-1-config also
      # names the build tree, which it reads only when run from there.
      ${scrub}
      [ "$(grep -cE "^APR_(SOURCE|BUILD)_DIR=\"$SRC\"$" "$out/bin/apr-1-config")" = 2 ] || { echo "FATAL: anchor apr-1-config dirs" >&2; exit 1; }
      sed -i "s|^APR_SOURCE_DIR=\"$SRC\"|APR_SOURCE_DIR=\"\"|; s|^APR_BUILD_DIR=\"$SRC\"|APR_BUILD_DIR=\"\"|" "$out/bin/apr-1-config"
      ${chk ''"$out/bin/apr-1-config" --version'' "^1\\.7\\.6$"}
      ${tprog ''#include <apr_general.h>
#include <apr_version.h>
#include <apr_strings.h>
#include <stdio.h>
int main(void){ apr_pool_t *p; apr_initialize(); apr_pool_create(&p, NULL);
printf("%s %s\n", apr_version_string(), apr_psprintf(p, "%d-%s", 42, "ok")); apr_terminate(); return 0; }'' "-I$out/include/apr-1 -lapr-1"}
      ${chk ''"$W/t"'' "^1\\.7\\.6 42-ok$"}
    '';
  };

  # aspell (LGPL-2.1-or-later): GNU Aspell, autotools as nixpkgs: both its patches (the dictionary search through NIX_PROFILES,
  # clang's aspell.h fix), pkglib/pkgdata under lib/aspell, the u-deva maps from the mr dictionary, `make check`. --disable-nls
  # as hello. Check: the version and the library's config API (no dictionary ships with aspell itself).
  aspell = mkSrcPkg {
    pname = "aspell"; version = "0.60.8.2";
    src = { url = "https://ftpmirror.gnu.org/gnu/aspell/aspell-0.60.8.2.tar.gz";
            sha256 = "57fe4863eae6048f72245a8575b44b718fb85ca14b9f8c0afc41b254dfd76919"; };
    deps = [ world ncurses ]; nativeTools = [ gnupatch bzip2-bin perl ] ++ hostTools;
    build = ''
      patch -p1 < ${npFile "development/libraries/aspell/data-dirs-from-nix-profiles.patch" "9f436af3b7a8670d93a78bb38e0d6f2bb262ef069e82ae36035524d046ba621e"} >&2
      patch interfaces/cc/aspell.h < ${npFile "development/libraries/aspell/clang.patch" "2ea5d57b1bc8c6997f858e280469b3a87f0aa7f9e27bf2a29b6e79ecaf56559f"} >&2
      # -L gcc.lib: libtool found libstdc++.la in the compiler out and baked that libdir into the RUNPATH (gmp6's fix)
      ${ac "--disable-static --disable-nls LDFLAGS=-L$gccLib/amd64 --enable-pkglibdir=\"$out/lib/aspell\" --enable-pkgdatadir=\"$out/lib/aspell\""}
      rm -f "$out/share/info/dir"
      sed -i "1s|^#!.*perl.*|#!${perl}/bin/perl|" "$out/bin/aspell-import"
      mkdir "$W/mr"; tar xjf ${fetch "https://ftp.gnu.org/gnu/aspell/dict/mr/aspell6-mr-0.10-0.tar.bz2" "d3a35a40bee0234a5b388375485ab8bf0ba8edbf3b0a82e2c2f76a40a8586f33"} -C "$W/mr"
      cp "$W"/mr/aspell6-mr-0.10-0/u-deva.cmap "$W"/mr/aspell6-mr-0.10-0/u-deva.cset "$out/lib/aspell/"
      ${chk ''"$out/bin/aspell" --version'' "Aspell 0\\.60\\.8\\.2"}
      ${tprog ''#include <aspell.h>
#include <stdio.h>
int main(void){ AspellConfig *c = new_aspell_config(); aspell_config_replace(c, "lang", "mr");
printf("%s ", aspell_config_retrieve(c, "lang")); printf("%s\n", aspell_config_retrieve(c, "data-dir")); delete_aspell_config(c); return 0; }'' "-laspell"}
      ${chk ''"$W/t"'' "^mr "}
    '';
  };

  # mandoc (ISC): the mdoc/man formatter (mandoc, man, apropos, makewhatis), its own configure via configure.local as nixpkgs
  # (NixOS's manpath, symlinks, sbin in bin, makewhatis may follow links into the store, HAVE_WCHAR with C.UTF-8); the pages
  # in share/man, where NixOS's install moves mandoc's $out/man. LD_OHASH stays
  # empty (nixpkgs' -lutil is glibc's; mandoc's compat_ohash.c covers illumos). Check: `make regress` (perl) and a formatted page.
  mandoc = mkSrcPkg {
    pname = "mandoc"; version = "1.14.6";
    src = { url = "https://mandoc.bsd.lv/snapshots/mandoc-1.14.6.tar.gz";
            sha256 = "8bf0d570f01e70a6e124884088870cbed7537f36328d512909eb10cd53179d9c"; };
    deps = [ world zlib ]; nativeTools = [ perl ] ++ hostTools;
    build = ''
      cat > configure.local <<EOF
    MANPATH_DEFAULT="/run/current-system/sw/share/man"
    MANPATH_BASE="/run/current-system/sw/share/man"
    OSNAME="Nixpkgs"
    PREFIX="$out"
    LN="ln -sf"
    SBINDIR="$out/bin"
    MANDIR="$out/share/man"
    CC="$CC"
    READ_ALLOWED_PATH=/nix/store
    HAVE_WCHAR=1
    UTF8_LOCALE=C.UTF-8
    CFLAGS="-O2 -I${zlib}/include"
    LDFLAGS="-L${zlib}/lib/amd64"
    EOF
      ./configure >&2
      gmake -j''${NIX_BUILD_CORES:-4}
      sed -i "1s|^#!/usr/bin/env perl|#!${perl}/bin/perl|" regress/regress.pl
      gmake regress
      gmake install
      printf '.Dd 2026\n.Dt T 1\n.Os\n.Sh NAME\n.Nm solnix\n.Nd check\n' > "$W/t.1"
      ${chk ''"$out/bin/mandoc" -T markdown "$W/t.1"'' "^\\*\\*solnix\\*\\* - check$"}
    '';
  };
}
