# sparcv9/sv7-pkgs.nix -- the SV7 batch (arch2): perl and openssl, the two inputs curl, wget, git and openssh wait on, then the
# sparcv9 queue's leaves on them and on SV3..SV6, at the queue's versions, on the store-only stdenv (./stdenv.nix's mkSrcPkg), as
# sv6-pkgs.nix. Sources and hashes are the served x86 rows' for the same (pname, version); each recipe is x86's (file named per
# recipe) without the world and the x86-only flags. mk-src-pkg's closure gate fails any build that NEEDs a library outside the
# libc slice and these inputs. Not here: bdwgc 8.2.8 (and w3m on it): 5 of its own 16 tests (gctest, cordtest, staticrootstest,
# disclaim_*) die with a memory fault on sparcv9 (the sparcv9 build zone, 2026-11-24), so the GC needs a port first.
{ mkSrcPkg, seed, zlib, sv3, sv5 }:
let
  inherit (sv3) ncurses readline;
  inherit (sv5) m4;
  withTools = tools: [ seed.coreutils seed.findutils ] ++ tools;
  dropDocs = ''find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true'';
  # sv5-pkgs.nix's scrub (cli/default.nix's, for sparcv9's $gate = <store path>/proto): the gate's and gcc's hashes out of every
  # non-ELF file, so perl's Config (libpth, timeincl, config_args) does not pull the build-time gate proto into its closure
  scrub = ''
    grep -rlF "$W/c" "$out" 2>/dev/null | while read -r f; do
      [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] && continue
      chmod u+w "$f"; sed -i "s@$W/cc64@gcc@g; s@$W/c++64@g++@g" "$f"
    done
    for x in "$gate" "$gcc"; do h=$(echo "$x" | cut -d/ -f4 | cut -c1-32)
      grep -rlF "$h" "$out" 2>/dev/null | while read -r f; do
        [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] && continue
        chmod u+w "$f"; LC_ALL=C sed -i "s/$h/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" "$f"
      done
    done
  '';
  # cli/default.nix's chk: fail the build unless <cmd> prints <regex>
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  # cli/c-recipes4.nix's tprog (lib/amd64 is rewritten to lib/sparcv9)
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
in rec {
  # packages.nix's perl 5.42.0 (the queue's sparcv9 target) with cli/c-big.nix's store-only recipe: nixpkgs' no-sys-dirs, neutral
  # host facts, and no build-host dir in the recorded configuration. A build tool here (openssl's Configure, autoconf, automake).
  # The gate's libs are in lib/sparcv9; -m64 is gcc's default for sparcv9, but Configure's hint still wants it on the shared link.
  perl = mkSrcPkg {
    pname = "perl"; version = "5.42.0";
    src = { url = "https://www.cpan.org/src/5.0/perl-5.42.0.tar.gz";
            sha256 = "e093ef184d7f9a1b9797e2465296f55510adb6dab8842b0c3ed53329663096dc"; };
    nativeTools = withTools [ seed.gnupatch ];
    build = ''
      # hints/solaris_2.sh picks gcc vs Sun cc by "gcc" in the compiler's NAME (cli/c-big.nix). Configure and its UU scripts run
      # `sh` by name, which x86 finds in its world: sparcv9's store PATH has none (and $BASH is /bin/false there), so SV5's bash.
      mkdir -p "$W/gccbin"; ln -sf "$(command -v $CC)" "$W/gccbin/gcc"; ln -sf ${sv5.bash}/bin/bash "$W/gccbin/sh"; export PATH="$W/gccbin:$PATH"
      sed -i 's@ldflags="$ldflags -L/usr/gnu/lib"@:@; s@-L/usr/gnu/lib@@g' hints/solaris_2.sh
      chmod u+w Configure hints/solaris_2.sh; patch -p1 < ${../patches/perl-no-sys-dirs.patch}
      sed -i 's|^set `echo $glibpth |set X `echo $glibpth |; s|^\(set X `echo $glibpth .*`\)$|\1; shift|' hints/solaris_2.sh
      grep -q '^set X `echo $glibpth .*`; shift$' hints/solaris_2.sh || { echo "FATAL: solaris_2.sh glibpth line not patched" >&2; exit 1; }
      printf '%s\n' 'myuname="solnix"' 'myhostname="localhost"' 'mydomain=""' 'cf_by="nixbld"' 'cf_email=""' \
        'perladmin="root@localhost"' 'cf_time="Tue Jan  1 00:00:00 UTC 1980"' > config.over
      # On sparc, hints/solaris_2.sh's use64bitall branch puts the host's /usr/lib/sparcv9 in loclibpth, and Configure records it as
      # -L in ldflags/lddlflags and in libpth/libspath (publish-gate B15, the sparcv9 build zone); x86's branch has no such line. config.over runs last:
      # drop it. (libc='/usr/lib/sparcv9/libc.so' stays: the hint's sanity check for the 64-bit libc, a name, not a search dir.)
      cat >> config.over <<'OVER'
for v in libpth libspath ldflags lddlflags loclibpth; do
  eval "x=\" \$$v \""; x=$(echo "$x" | sed -e 's@ -L/usr/lib/sparcv9 @ @g' -e 's@ /usr/lib/sparcv9 @ @g' -e 's@^ *@@' -e 's@ *$@@')
  eval "$v=\$x"
done
OVER
      sh ./Configure -des -Dprefix="$out" -Dcc=gcc -Duseshrplib -Dusethreads -Duse64bitall \
        -Dlibpth="$gate/lib/amd64 $gate/usr/lib/amd64" -Dloclibpth= -Dlocincpth= -Dglibpth= \
        -Dinstallstyle=lib/perl5 -Dman1dir="$out/share/man/man1" -Dman3dir="$out/share/man/man3" \
        -Dman1ext=1 -Dman3ext=3pm -Dlddlflags="-shared -m64" -Uinstallusrbinperl \
        -Dlibswanted="pthread socket nsl dl m c" -Dccflags="-fno-stack-protector" -Ui_gdbm -Ui_db -Ui_ndbm > "$W/cfg.log" 2>&1 \
        || { tail -60 "$W/cfg.log" >&2; echo "FATAL: perl Configure" >&2; exit 1; }
      gmake -j2; gmake install
      ${scrub}
      ${chk ''"$out/bin/perl" -v'' "v5\\.42\\.0"}
      ${chk ''"$out/bin/perl" -V:myhostname'' "^myhostname=.localhost.;$"}
      for v in libpth glibpth loclibpth locincpth xlibpth ldflags lddlflags perl5 libspath; do   # + sparcv9's /usr/lib/sparcv9
        "$out/bin/perl" -V:$v | grep -qE "[ '=]/usr/lib/sparcv9|-L/usr/lib/sparcv9" && { echo "FATAL: perl Config $v names /usr/lib/sparcv9: $("$out/bin/perl" -V:$v)" >&2; exit 1; }
        "$out/bin/perl" -V:$v | grep -qE "/usr/gnu|/usr/ccs|/usr/local|/opt/|[ ']/usr/lib[ ']|[ ']/lib[ ']|/bin/perl" \
          && { echo "FATAL: perl Config $v names a host dir: $("$out/bin/perl" -V:$v)" >&2; exit 1; }
      done
      ${chk ''"$out/bin/perl" -MPOSIX -MSocket -MDigest::SHA=sha1_hex -e "print sha1_hex(q(abc)),qq(\\n)"'' "^a9993e364706816aba3e25717850c26c9cd0d89d$"}
      # big-endian: pack's native order is the network order here
      ${chk ''"$out/bin/perl" -e 'print unpack("H*", pack("L", 1)), "\n"' '' "^00000001$"}
    '';
  };

  # openssl 3.4.0 (the queue's sparcv9 target; ../aarch64/src.nix's version): openssl's own solaris64-sparcv9-gcc target, libc only,
  # as base-src.nix's. Its Configure runs the perl above. The check round-trips a SHA-256 and an AES-256 encryption through the CLI.
  openssl = mkSrcPkg {
    pname = "openssl"; version = "3.4.0";
    src = { url = "https://github.com/openssl/openssl/releases/download/openssl-3.4.0/openssl-3.4.0.tar.gz";
            sha256 = "e15dda82fe2fe8139dc2ac21a36d4ca01d5313c75f99f46c4e8a27709b7294bf"; };
    nativeTools = withTools [ perl ];
    build = ''
      ./Configure solaris64-sparcv9-gcc --prefix="$out" --libdir=lib/amd64 --openssldir=/etc/openssl \
        shared no-tests no-docs
      gmake -j2 build_sw
      gmake install_sw
      ${chk ''"$out/bin/openssl" version'' "^OpenSSL 3\\.4\\.0 "}
      ${chk ''printf abc | "$out/bin/openssl" dgst -sha256'' "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad$"}
      printf solnix > "$W/p"
      ${chk ''"$out/bin/openssl" enc -aes-256-cbc -pbkdf2 -k k -in "$W/p" | "$out/bin/openssl" enc -d -aes-256-cbc -pbkdf2 -k k'' "^solnix$"}
      # c_rehash is #!/usr/bin/env perl (B9 allows env); the perl it names is not a run-time reference
    '';
  };

  # cli/c-big.nix's autoconf 2.72 (the served aarch64 seed's text) and automake 1.18.1, on the perl above and SV5's m4
  autoconf = mkSrcPkg {
    pname = "autoconf"; version = "2.72";
    src = { url = "https://mirrors.kernel.org/gnu/autoconf/autoconf-2.72.tar.xz";
            sha256 = "ba885c1319578d6c94d46e9b0dceb4014caafe2490e437a0dbca3f270a223f5a"; };
    deps = [ perl m4 ];
    build = ''
      MAKEINFO=true ./configure --prefix="$out" M4=${m4}/bin/m4 PERL=${perl}/bin/perl
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/autoconf" --version'' "^autoconf \\(GNU Autoconf\\) 2\\.72"}
      T=$(mktemp -d /var/tmp/ac.XXXXXX); printf 'AC_INIT([t],[1])\nAC_PROG_CC\nAC_OUTPUT\n' > "$T/configure.ac"
      (cd "$T" && "$out/bin/autoconf" && ./configure >/dev/null) || { echo "FATAL: autoconf functional" >&2; exit 1; }
    '';
  };
  automake = mkSrcPkg {
    pname = "automake"; version = "1.18.1";
    src = { url = "https://mirrors.kernel.org/gnu/automake/automake-1.18.1.tar.xz";
            sha256 = "168aa363278351b89af56684448f525a5bce5079d0b6842bd910fdd3f1646887"; };
    deps = [ perl autoconf ];
    # configure wants a "sturdy" POSIX shell on PATH for its testsuite: SV5's bash, as cli/c-big.nix's base.bash
    nativeTools = withTools [ sv5.bash ];
    build = ''
      export PATH=${autoconf}/bin:${perl}/bin:$PATH
      MAKEINFO=true ./configure --prefix="$out" PERL=${perl}/bin/perl
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/automake" --version'' "^automake \\(GNU automake\\) 1\\.18\\.1"}
    '';
  };

  # packages.nix's socat 1.8.0.3 (the queue's sparcv9 target) with cli/c-net.nix's recipe, on the openssl above
  socat = mkSrcPkg {
    pname = "socat"; version = "1.8.0.3";
    src = { url = "http://www.dest-unreach.org/socat/download/socat-1.8.0.3.tar.gz";
            sha256 = "a9f9eb6cfb9aa6b1b4b8fe260edbac3f2c743f294db1e362b932eb3feca37ba4"; };
    deps = [ openssl readline ncurses ];
    build = ''
      CFLAGS="-O2 -D__EXTENSIONS__" ./configure --prefix="$out" --disable-libwrap
      gmake -j2; gmake install
      ${chk ''"$out/bin/socat" -V'' "socat version 1\\.8\\.0\\.3"}
      ${chk ''echo hlcli | "$out/bin/socat" - -'' "^hlcli$"}
      /usr/bin/elfdump -d "$out/bin/socat" | grep -q 'NEEDED.*libssl' || { echo "FATAL: socat without openssl" >&2; exit 1; }
    '';
  };

  # cli/c-dd1.nix's mktorrent 1.1 on the openssl above
  mktorrent = mkSrcPkg {
    pname = "mktorrent"; version = "1.1";
    src = { url = "https://codeload.github.com/pobrn/mktorrent/tar.gz/refs/tags/v1.1";
            sha256 = "d0f47500192605d01b5a2569c605e51ed319f557d24cfcbcb23a26d51d6138c9"; };
    deps = [ openssl ];
    build = ''
      gmake -j2 USE_PTHREADS=1 USE_OPENSSL=1 USE_LONG_OPTIONS=1 CFLAGS="-O2 -I${openssl}/include" LDFLAGS="-L${openssl}/lib/amd64"
      gmake install PREFIX="$out" USE_PTHREADS=1 USE_OPENSSL=1 USE_LONG_OPTIONS=1
      printf 'solnix\n' > "$W/f.txt"
      ${chk ''"$out/bin/mktorrent" -a http://127.0.0.1/announce -o "$W/f.torrent" "$W/f.txt" && grep -ao "4:name5:f.txt12:piece lengthi[0-9]*e" "$W/f.torrent"'' "4:name5:f\\.txt12:piece length"}
    '';
  };

  # cli/c-recipes4.nix's gsm 1.0.24 (shared libgsm, its 33-byte frame round trip). make's SHELL is SV5's bash: x86's "$BASH" is
  # /bin/false in this stdenv, so every recipe line failed with no output.
  gsm = mkSrcPkg {
    pname = "gsm"; version = "1.0.24";
    src = { url = "https://www.quut.com/gsm/gsm-1.0.24.tar.gz";
            sha256 = "a3c40c6471928383f4abfcb2e8f24012a1f562be2f17b8d672145d5986681a92"; };
    build = ''
      grep -qF '$(AR) $(ARFLAGS) $(LIBGSM) $(GSM_OBJECTS)' Makefile && grep -qF '$(RANLIB) $(LIBGSM)' Makefile \
        && [ "$(grep -cE '^[[:space:]]+make \$\(' Makefile)" = 2 ] || { echo "FATAL: gsm Makefile anchors" >&2; exit 1; }
      sed -i -e 's,libgsm\.a,libgsm.so,g' \
        -e 's/\$(AR) \$(ARFLAGS) \$(LIBGSM) \$(GSM_OBJECTS)/$(LD) -shared -Wl,-h,libgsm.so -o $(LIBGSM) $(GSM_OBJECTS) -lc/' \
        -e '/\$(RANLIB) \$(LIBGSM)/d' -e 's/^\([[:space:]]*\)make \$(/\1$(MAKE) $(/' Makefile
      mkdir -p "$out/bin" "$out/lib/amd64" "$out/include/gsm" "$out/share/man/man1" "$out/share/man/man3"
      set -- SHELL=${sv5.bash}/bin/bash CC="$CC" CCFLAGS="-c -O2 -fPIC -DNeedFunctionPrototypes=1 -Wall -Wno-comment" INSTALL_ROOT="$out" \
        GSM_INSTALL_LIB="$out/lib/amd64" GSM_INSTALL_INC="$out/include/gsm" GSM_INSTALL_MAN="$out/share/man/man3" TOAST_INSTALL_MAN="$out/share/man/man1"
      gmake "$@"; gmake "$@" install
      [ -x "$out/bin/toast" ] && [ -f "$out/lib/amd64/libgsm.so" ] || { echo "FATAL: gsm install" >&2; exit 1; }
      ${tprog ''#include <gsm/gsm.h>
#include <stdio.h>
#include <math.h>
int main(void){ gsm g = gsm_create(); gsm_signal s[160], o[160]; gsm_frame f; if (!g) return 1;
for (int i = 0; i < 160; i++) s[i] = (gsm_signal)(8000 * sin(i * 0.2));
gsm_encode(g, s, f); gsm_destroy(g); g = gsm_create(); if (!g || gsm_decode(g, f, o)) return 2; gsm_destroy(g);
printf("ok %d %d.%d.%d\n", (int)sizeof(gsm_frame), GSM_MAJOR, GSM_MINOR, GSM_PATCHLEVEL); return 0; }'' "$out/lib/amd64/libgsm.so -lm"}
      ${chk ''"$W/t"'' "^ok 33 1\\.0\\.24$"}
    '';
  };

  # cli/c-recipes4.nix's libmodplug 0.8.9.0 (C++ through libtool: -L gcc.lib, so no libstdc++.la libdir becomes a RUNPATH)
  libmodplug = mkSrcPkg {
    pname = "libmodplug"; version = "0.8.9.0";
    src = { url = "https://downloads.sourceforge.net/project/modplug-xmms/libmodplug/0.8.9.0/libmodplug-0.8.9.0.tar.gz";
            sha256 = "457ca5a6c179656d66c01505c0d95fafaead4329b9dbaa0f997d00a3508ad9de"; };
    build = ''
      [ "$(grep -c 'register ' src/fastmix.cpp)" = 2 ] || { echo "FATAL: libmodplug register anchor" >&2; exit 1; }
      sed -i 's/register //g' src/fastmix.cpp
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static LDFLAGS="-L$gccLib/amd64"
      gmake -j2; gmake install
      ${tprog ''#include <libmodplug/modplug.h>
#include <stdio.h>
#include <string.h>
static unsigned char m[1084 + 1024 + 32]; static char b[4096];
int main(void){ memcpy(m, "solnix", 6); m[43] = 16; m[45] = 64; m[950] = 1; m[951] = 127; memcpy(m + 1080, "M.K.", 4);
for (int i = 0; i < 32; i++) m[1084 + 1024 + i] = (unsigned char)(i * 8);
ModPlugFile *f = ModPlug_Load(m, sizeof m); if (!f) return 1; int n = ModPlug_Read(f, b, sizeof b);
printf("ok %s %u %d\n", ModPlug_GetName(f), ModPlug_NumPatterns(f), n > 0); ModPlug_Unload(f); return 0; }'' "$out/lib/amd64/libmodplug.so"}
      ${chk ''"$W/t"'' "^ok solnix 1 1$"}
    '';
  };
}
