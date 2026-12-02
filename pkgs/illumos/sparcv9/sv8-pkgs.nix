# sparcv9/sv8-pkgs.nix -- the SV8 batch (arch5): the network CLI set on SV7's perl and openssl, at the served x86 rows' versions
# and sources, on the store-only stdenv (./stdenv.nix's mkSrcPkg), as sv7-pkgs.nix. Each recipe is x86's (file named per recipe)
# without the world: curl and wget link only the libc slice, zlib and openssl; screen links two gate libraries through a gate
# slice of its own, as aarch64's illumos-gate-libs-screen (../aarch64/src.nix mkGateLibs). Not here: bdwgc 8.2.8 and w3m on it
# (sv7-pkgs.nix's header: 5 of bdwgc's 16 own tests memory-fault on sparcv9, so the GC needs a port first).
{ mkSrcPkg, seed, gate, libc, zlib, sv3, sv5, sv7 }:
let
  inherit (sv7) perl openssl;
  withTools = tools: [ seed.coreutils seed.findutils ] ++ tools;
  dropDocs = ''find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true'';
  # sv7-pkgs.nix's chk: fail the build unless <cmd> prints <regex>
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  # stdenv.nix's note: gnulib's euidaccess probe finds eaccess in -lgen, which the libc slice does not have
  noGen = "ac_cv_search_eaccess=no";
  # configure scripts and Makefiles that run `sh` by name: the store-only PATH has none (and $BASH is /bin/false), so SV5's bash
  shOnPath = ''mkdir -p "$W/shbin"; ln -sf ${sv5.bash}/bin/bash "$W/shbin/sh"; export PATH="$W/shbin:$PATH"'';
in rec {
  # nix-src.nix's cacert (the Mozilla bundle, curl.se's extract), as a plain copy on the seed coreutils: no host PATH entry
  cacert = derivation {
    name = "cacert-2024-09-24"; pname = "cacert"; version = "2024-09-24"; system = "sparcv9-solaris";
    pem = import <nix/fetchurl.nix> { url = "https://curl.se/ca/cacert-2024-09-24.pem";
            sha256 = "189d3cf6d103185fba06d76c1af915263c6d42225481a1759e853b33ac857540"; };
    builder = "/usr/bin/bash"; PATH = "${seed.coreutils}/bin";
    # trailing true: bash -c execs its last command, and a store coreutils cp as the builder was killed (nix-src.nix's note)
    args = [ "-c" "mkdir -p $out/etc/ssl/certs && cp $pem $out/etc/ssl/certs/ca-bundle.crt && true" ];
  };

  # nix-src.nix's curl 8.23.0 (x86's packages.curl), perl on PATH for the man pages as on x86. The check fetches a file:// URL.
  curl = mkSrcPkg {
    pname = "curl"; version = "8.23.0";
    src = { url = "https://curl.se/download/curl-8.23.0.tar.xz";
            sha256 = "8dadd7d2536a314f982ad05a651b713f426bf7d02cc2c76cffb9796f2218e6c5"; };
    deps = [ zlib openssl ];
    nativeTools = withTools [ perl ];
    build = ''
      ${shOnPath}   # configure's runtime-libs probe runs `sh ./run-compiler`
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static \
        --with-openssl=${openssl} --with-zlib=${zlib} --without-libpsl --without-brotli \
        --without-zstd --without-libidn2 --without-nghttp2 --without-libssh2 --disable-ldap \
        --with-ca-bundle=${cacert}/etc/ssl/certs/ca-bundle.crt --without-ca-path
      gmake -j2; gmake install
      grep -q '#define CURL_CA_BUNDLE "${cacert}/etc/ssl/certs/ca-bundle.crt"' lib/curl_config.h \
        || { echo "FATAL: curl CA bundle default is not the store cacert" >&2; exit 1; }
      ${chk ''"$out/bin/curl" --version'' "^curl 8\\.23\\.0 .*OpenSSL/3\\.4\\.8"}
      printf 'solnix-curl\n' > "$W/f.txt"
      ${chk ''"$out/bin/curl" -s "file://$W/f.txt"'' "^solnix-curl$"}
      [ -f "$out/share/man/man1/curl.1" ] || { echo "FATAL: curl ships no man page" >&2; exit 1; }
    '';
  };

  # base-src.nix's wgetWith perl gnupatch (x86's packages.wget, with its CVE patches; the farm has gnupatch), --without-libuuid as
  # aarch64's (libuuid's NEEDED closure is the world's)
  wget = mkSrcPkg {
    pname = "wget"; version = "1.25.0";
    src = { url = "https://mirrors.kernel.org/gnu/wget/wget-1.25.0.tar.gz";
            sha256 = "766e48423e79359ea31e41db9e5c289675947a7fcf2efdcedb726ac9d0da3784"; };
    deps = [ zlib openssl ];
    nativeTools = withTools [ perl ];
    build = ''
      for p in ${../patches/wget}/0*.patch; do patch -p1 < "$p"; done
      for f in $(find . \( -name 'localename*.[ch]' -o -name 'getlocalename_l*.[ch]' -o -name 'setlocale_null*.c' \)); do
        sed -i 's/extern char \* *getlocalename_l/extern const char *getlocalename_l/;s/^char \* *getlocalename_l/const char *getlocalename_l/' "$f"
      done
      # no -D_XOPEN_SOURCE_EXTENDED=1 (x86's): with it the sparcv9 gate's feature_tests.h selects XPG4v2, which hides wmemchr and
      # wmemcpy, and gnulib's wmempcpy.c fails to compile (measured in the sparcv9 build zone)
      CFLAGS="''${CFLAGS:-} -D__EXTENSIONS__ -D_XOPEN_SOURCE=600" \
      CPPFLAGS="''${CPPFLAGS:-} -D__EXTENSIONS__ -D_XOPEN_SOURCE=600 -I${openssl}/include" \
      LDFLAGS="''${LDFLAGS:-} -L${openssl}/lib/amd64 -R${openssl}/lib/amd64 -L${zlib}/lib/amd64 -R${zlib}/lib/amd64" \
        ./configure --prefix="$out" --with-ssl=openssl --with-libssl-prefix=${openssl} \
          --with-zlib --disable-nls --without-libpsl --disable-pcre --disable-pcre2 --without-libuuid ${noGen}
      gmake -j2
      gmake install
      ${dropDocs}
      ${chk ''"$out/bin/wget" --version'' "^GNU Wget 1\\.25\\.0 "}
      [ -f "$out/share/man/man1/wget.1" ] || { echo "FATAL: wget ships no man page" >&2; exit 1; }
      /usr/bin/elfdump -d "$out/bin/wget" | grep -q 'NEEDED.*libssl' || { echo "FATAL: wget not linked to openssl" >&2; exit 1; }
    '';
  };

  # screen's gate libraries (aarch64's illumos-gate-libs-screen): libcrypt (and libgen, its NEEDED), libutempter and libkstat
  # (screen's configure adds -lkstat on every Solaris, for its load average; x86 links the world's), copied from
  # the gate proto with RUNPATH -> itself + the libc slice. The builder runs on the seed coreutils; elfdump/elfedit/ldd are the
  # host's by absolute path, as every sparcv9 slice (stdenv.nix's header).
  illumos-gate-libs-screen = derivation {
    name = "illumos-gate-libs-screen"; system = "sparcv9-solaris";
    inherit gate libc; roots = "libcrypt.so.1 libutempter.so.1 libkstat.so.1";
    builder = "/usr/bin/bash"; PATH = "${seed.coreutils}/bin:${seed.gawk}/bin";
    args = [ "-c" ''
      set -eu
      L=lib/sparcv9; mkdir -p $out/$L
      # the roots' NEEDED closure inside the gate, minus what the libc slice provides
      todo="$roots"; libs=""
      while [ -n "$todo" ]; do
        set -- $todo; l=$1; shift; todo="$*"
        case " $libs " in *" $l "*) continue;; esac
        [ -e $libc/$L/$l ] && continue
        f=$gate/$L/$l; [ -e $f ] || f=$gate/usr/$L/$l; [ -e $f ] || { echo "FATAL: $l not in the gate" >&2; exit 1; }
        libs="$libs $l"
        todo="$todo $(/usr/bin/elfdump -d $f | awk '$2=="NEEDED"{print $4}' | tr '\n' ' ')"
      done
      echo "gate libs:$libs" >&2
      for l in $libs; do
        f=$gate/$L/$l; [ -e $f ] || f=$gate/usr/$L/$l; cp -L $f $out/$L/$l; chmod u+w $out/$L/$l
        ln -s $l $out/$L/''${l%.1}
        /usr/bin/elfedit -e "dyn:runpath $out/$L:$libc/$L" $out/$L/$l
      done
      [ "$(echo $libs)" = "libcrypt.so.1 libutempter.so.1 libkstat.so.1 libgen.so.1" ] || { echo "FATAL: gate libs are not the 4 expected:$libs" >&2; exit 1; }
      bad=$(for f in $out/$L/*.so.1; do /usr/bin/ldd $f 2>&1 | awk -v f=$f '/not found/ || (/=>/ && $NF !~ /^\/nix\/store\//) {print f": "$0}'; done)
      [ -z "$bad" ] || { echo "FATAL: gate libs leave the store: $bad" >&2; exit 1; }
      true
    '' ];
  };

  # cli/c-net.nix's screen 4.9.1 (4.9: screen 5 needs openpty(), which illumos libc lacks). The detached-session check runs SV5's
  # bash: the store-only PATH has no sh.
  screen = mkSrcPkg {
    pname = "screen"; version = "4.9.1";
    src = { url = "https://mirrors.kernel.org/gnu/screen/screen-4.9.1.tar.gz";
            sha256 = "26cef3e3c42571c0d484ad6faf110c5c15091fbf872b06fa7aa4766c7405ac69"; };
    deps = [ illumos-gate-libs-screen sv3.ncurses ];
    build = ''
      # _XOPEN_SOURCE=600: msg_control/CMSG_* in illumos <sys/socket.h> are XPG4.2+ only.
      CFLAGS="-O2 -D__EXTENSIONS__ -D_XOPEN_SOURCE=600" ./configure --prefix="$out" --disable-pam --disable-socket-dir \
        --enable-telnet --enable-colors256 --with-sys-screenrc=/etc/screenrc
      # c-net.nix's note: the getutent probe misses on gcc 14, and utmp.c calls kill() without <signal.h>
      grep -q '^#define UTMPOK' config.h && printf '#define GETUTENT 1\n#include <signal.h>\n' >> config.h
      ${shOnPath}   # the Makefile runs `sh osdef.sh`
      gmake -j2; gmake install
      ${chk ''"$out/bin/screen" --version'' "^Screen version 4\\.09\\.01"}
      export SCREENDIR=$(mktemp -d /var/tmp/scr.XXXXXX); chmod 700 "$SCREENDIR"
      "$out/bin/screen" -D -m ${sv5.bash}/bin/bash -c 'echo screen-ok > "$SCREENDIR/o"'
      ${chk ''cat "$SCREENDIR/o"'' "^screen-ok$"}
      [ -f "$out/share/man/man1/screen.1" ] || { echo "FATAL: no screen.1" >&2; exit 1; }
      /usr/bin/elfdump -d "$out/bin/screen" | grep -q 'NEEDED.*libcrypt.so.1' || { echo "FATAL: screen without libcrypt" >&2; exit 1; }
    '';
  };

  # base-src.nix's git 2.54.1 (NO_PERL/PYTHON/TCLTK/GETTEXT/EXPAT, curl + openssl + zlib) and aarch64's watchman-sample fix. The
  # check makes a repository, commits, and reads the log back.
  git = mkSrcPkg {
    pname = "git"; version = "2.54.1";   # CVE-2026-111760 (High) and five more (RelNotes 2.54.1)
    src = { url = "https://www.kernel.org/pub/software/scm/git/git-2.54.1.tar.xz";
            sha256 = "ca988eb9af7d8770339df7cdc38106fec8244664ff886840767cb9be3ef0e16c"; };
    deps = [ zlib openssl curl ];
    build = ''
      cat > config.mak <<EOF
      CC = $CC
      prefix = $out
      SHELL_PATH = ${sv5.bash}/bin/bash
      NO_PERL = YesPlease
      NO_PYTHON = YesPlease
      NO_TCLTK = YesPlease
      NO_GETTEXT = YesPlease
      NO_EXPAT = YesPlease
      NO_INSTALL_HARDLINKS = YesPlease
      INSTALL_SYMLINKS = YesPlease
      SKIP_DASHED_BUILT_INS = YesPlease
      INSTALL = install
      TAR = tar
      ZLIB_PATH = ${zlib}
      OPENSSLDIR = ${openssl}
      CURLDIR = ${curl}
      CURL_LDFLAGS = -lcurl
      lib = lib/amd64
      CC_LD_DYNPATH = -Wl,-R,
      EOF
      # config.mak.uname reads the platform with `sh -c 'uname -s'`, and the store-only PATH has no sh: uname_S came out empty, so
      # git skipped its SunOS block (-D__EXTENSIONS__, the 5.11 NO_ settings) and strcasecmp/memmem were undeclared. Set them here.
      U="uname_S=SunOS uname_R=5.11 uname_M=sun4v uname_O=Solaris"
      gmake -j2 $U all
      gmake $U install
      f=$out/share/git-core/templates/hooks/fsmonitor-watchman.sample; chmod u+w $f
      sed -i '1s|^#!/usr/bin/perl$|#!/usr/bin/env perl|' $f
      head -1 $f | grep -qx '#!/usr/bin/env perl' || { echo 'FATAL: watchman sample #!' >&2; exit 1; }
      ${chk ''"$out/bin/git" --version'' "^git version 2\\.54\\.1$"}
      export HOME=$W/home GIT_CONFIG_NOSYSTEM=1; mkdir -p "$HOME" "$W/r"
      ( cd "$W/r" && "$out/bin/git" init -q && echo solnix > f && "$out/bin/git" add f \
        && "$out/bin/git" -c user.name=n -c user.email=n@localhost commit -qm sv8 ) || { echo "FATAL: git commit" >&2; exit 1; }
      ${chk ''cd "$W/r" && "$out/bin/git" log --format=%s%n%T'' "^sv8$"}
      /usr/bin/elfdump -d "$out/libexec/git-core/git-remote-http" | grep -q 'NEEDED.*libcurl' || { echo "FATAL: git-remote-http without curl" >&2; exit 1; }
    '';
  };
}
