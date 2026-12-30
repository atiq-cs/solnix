# cli/c-big.nix -- perl, the autotools, python3, cmake, ccache.
{ base, mkSrcPkg, world, zlib, openssl, ncurses, readline, pkgconf, nixChain, graphics, chk, scrub, dropDocs, gnum4, sqlite, hostTools, gnupatch, ... }:
rec {
  # perl, shared libperl, threads. libpth is the gate proto's only (no host /usr/lib probe).
  perl = mkSrcPkg {
    pname = "perl"; version = "5.42.2";   # queue target (policy-refresh,security; perl CVEs fixed in 5.42.2)
    # no upstream signature; sha256 == CPAN's perl-5.42.2.tar.gz.sha256.txt
    docOutputs = [ "man" ];   # nixpkgs perl: man output (953 pages, mostly 3pm)
    src = { url = "https://www.cpan.org/src/5.0/perl-5.42.2.tar.gz";
            sha256 = "9384e8deb75b7b1695e5637971b752281aaecd025a3d5d4734d33c1d0adfee47"; };
    deps = [ world ];
    # store-only PATH + config.site (recipes1); GNU patch for no-sys-dirs. The seed instance (hostTools = [ ]) keeps the OI PATH, as
    # before the merge: [ gnupatch ] alone there was a gnupatch-only PATH ("rm: command not found", wave6 P0 run j).
    nativeTools = if hostTools == [ ] then [ ] else [ gnupatch ] ++ hostTools;
    build = ''
      # hints/solaris_2.sh picks gcc vs Sun cc by "gcc" in the compiler's NAME; the builder's
      # wrapper is cc64 (-> Sun cc flags -xarch=generic64, measured). A gcc-named link to it.
      mkdir -p "$W/gccbin"; ln -sf "$(command -v $CC)" "$W/gccbin/gcc"; export PATH="$W/gccbin:$PATH"
      sed -i 's@ldflags="$ldflags -L/usr/gnu/lib"@:@; s@-L/usr/gnu/lib@@g' hints/solaris_2.sh
      # nixpkgs no-sys-dirs: Configure must not search the build host's /usr/gnu/lib, /usr/lib, /usr/ccs/lib, /bin (recipes1 W3: the OI build host and
      # the x86 builder baked different Config_heavy.pl). The hint's `set \`echo $glibpth ...\`` would, with glibpth empty, take Configure's own args.
      chmod u+w Configure hints/solaris_2.sh; patch -p1 < ${../patches/perl-no-sys-dirs.patch}
      sed -i 's|^set `echo $glibpth |set X `echo $glibpth |; s|^\(set X `echo $glibpth .*`\)$|\1; shift|' hints/solaris_2.sh
      grep -q '^set X `echo $glibpth .*`; shift$' hints/solaris_2.sh || { echo "FATAL: solaris_2.sh glibpth line not patched" >&2; exit 1; }
      # Configure compiles and runs a program that prints each SIG* name's value, and illumos's SIGRTMIN/SIGRTMAX are
      # sysconf() calls, so the signal table recorded the BUILDER'S running kernel (73 on stock illumos, 74 with the lx
      # patches) against headers that say 74.  That program takes the headers' _SIGRTMIN/_SIGRTMAX instead.
      awk '/^: generate a few handy files for later$/ { r = 1 } /^: generate list of signal names$/ { r = 0 } { print }
        r && /^#include <signal.h>$/ { print "#ifdef _SIGRTMAX"; print "#undef SIGRTMIN"; print "#undef SIGRTMAX"
          print "#define SIGRTMIN _SIGRTMIN"; print "#define SIGRTMAX _SIGRTMAX"; print "#endif" }' Configure > Configure.sig
      mv Configure.sig Configure
      [ "$(grep -c '^#define SIGRTMAX _SIGRTMAX$' Configure)" = 2 ] || { echo "FATAL: perl Configure signal.c anchors moved" >&2; exit 1; }
      # Configure records the build time, host name, domain, user and uname -a (Config_heavy.pl, config.h, perlbug). Pinned to
      # neutral values (solnix.io policy: no build-host facts in a NAR), as nixpkgs interpreter.nix does; cf_time = SOURCE_DATE_EPOCH.
      printf '%s\n' 'myuname="solnix"' 'myhostname="localhost"' 'mydomain=""' 'cf_by="nixbld"' 'cf_email=""' \
        'perladmin="root@localhost"' 'cf_time="Tue Jan  1 00:00:00 UTC 1980"' > config.over
      sh ./Configure -des -Dprefix="$out" -Dcc=gcc -Duseshrplib -Dusethreads -Duse64bitall \
        -Dlibpth="$gate/lib/amd64 $gate/usr/lib/amd64" -Dloclibpth= -Dlocincpth= -Dglibpth= \
        -Dinstallstyle=lib/perl5 -Dman1dir="$out/share/man/man1" -Dman3dir="$out/share/man/man3" \
        -Dman1ext=1 -Dman3ext=3pm -Dlddlflags="-shared -m64" -Uinstallusrbinperl \
        -Dlibswanted="pthread socket nsl dl m c" -Dccflags="-fno-stack-protector" -Ui_gdbm -Ui_db -Ui_ndbm
      gmake -j16; gmake install
      ${scrub}
      ${chk ''"$out/bin/perl" -v'' "v5\\.42\\.2"}
      ${chk ''"$out/bin/perl" -V:myhostname'' "^myhostname=.localhost.;$"}
      # (main's host-dir check; the seed instance is host-built by definition -- exempt, its host names recorded by wave6's x86 seed builder
      # check -- and records the OI PATH's perl5=/usr/bin/perl, P0 run k)
      # every instance (the seed too, wave6t): no OI tool path in the recorded configuration. Configure records the tools where it found
      # them on PATH (seed perl jb0z0bkp: lns='/usr/gnu/bin/ln -s', rm_try='/usr/gnu/bin/rm -f ...'): the bare names, as on a NixOS PATH.
      for f in "$out"/lib/perl5/*/*/Config_heavy.pl "$out"/lib/perl5/*/*/Config.pm; do chmod u+w "$f"; sed -i 's@/usr/gnu/bin/@@g' "$f"; done
      ! grep -n '/usr/gnu/' "$out"/lib/perl5/*/*/Config_heavy.pl "$out"/lib/perl5/*/*/Config.pm > "$W/perlgnu" \
        || { echo "FATAL: perl Config names /usr/gnu: $(head -3 "$W/perlgnu")" >&2; exit 1; }
      ${chk ''"$out/bin/perl" -V:lns'' (/* lns: the seed's is the bare name (the sed above); a store-only instance records the store
        coreutils' ln, as nixpkgs perl does (nixpkgs 5.42.0: lns='/nix/store/...-coreutils-9.11/bin/ln -s'; wave6u: W2 t7 perl
        bk8v93iv failed the bare-name check). A Nix comment: the seed drv's text must not change. */ if hostTools == [ ] then "^lns=.ln -s.;$" else "^lns=./nix/store/[a-z0-9]{32}-coreutils-[0-9.]+/bin/ln -s.;$")}
      ${if hostTools == [ ] then "" else ''
      # no build-host search dir in the recorded configuration (the OI build host recorded /usr/gnu/lib, /usr/ccs/lib and perl5=/bin/perl; the x86 builder did not)
      for v in libpth glibpth loclibpth locincpth xlibpth ldflags lddlflags perl5 libspath; do
        "$out/bin/perl" -V:$v | grep -qE "/usr/gnu|/usr/ccs|/usr/local|/opt/|[ ']/usr/lib[ ']|[ ']/lib[ ']|/bin/perl" \
          && { echo "FATAL: perl Config $v names a host dir: $("$out/bin/perl" -V:$v)" >&2; exit 1; }
      done
      ''}
      ${chk ''"$out/bin/perl" -MPOSIX -MSocket -MDigest::SHA=sha1_hex -e "print sha1_hex(q(abc)),qq(\\n)"'' "^a9993e364706816aba3e25717850c26c9cd0d89d$"}
      # the recorded table names RTMAX at the headers' _SIGRTMAX, whatever kernel ran the build
      hm=$(awk '$1 == "#define" && $2 == "_SIGRTMAX" { print $3 }' "$gate/usr/include/sys/iso/signal_iso.h")
      pm=$("$out/bin/perl" -MConfig -e '@n = split " ", $Config{sig_name}; @v = split " ", $Config{sig_num};
        for (0 .. $#n) { print "$v[$_]\n" if $n[$_] eq "RTMAX" }')
      [ -n "$hm" ] && [ "$pm" = "$hm" ] || { echo "FATAL: perl records RTMAX as '$pm', the headers' _SIGRTMAX is '$hm'" >&2; exit 1; }
      [ -f "$out/share/man/man1/perl.1" ] || { echo "FATAL: no perl.1" >&2; exit 1; }
    '';
  };

  autoconf = mkSrcPkg {
    pname = "autoconf"; version = "2.73";
    src = { url = "https://mirrors.kernel.org/gnu/autoconf/autoconf-2.73.tar.xz";
            sha256 = "9fd672b1c8425fac2fa67fa0477b990987268b90ff36d5f016dae57be0d6b52e"; };
    deps = [ perl gnum4 ];
    nativeTools = hostTools;   # store-only PATH + config.site (recipes1); m4 and perl by store path
    build = ''
      MAKEINFO=true ./configure --prefix="$out" M4=${gnum4}/bin/m4 PERL=${perl}/bin/perl
      gmake -j8 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/autoconf" --version'' "^autoconf \\(GNU Autoconf\\) 2\\.73"}
      T=$(mktemp -d /var/tmp/ac.XXXXXX); printf 'AC_INIT([t],[1])\nAC_PROG_CC\nAC_OUTPUT\n' > "$T/configure.ac"
      (cd "$T" && "$out/bin/autoconf" && ./configure >/dev/null) || { echo "FATAL: autoconf functional" >&2; exit 1; }
    '';
  };

  automake = mkSrcPkg {
    pname = "automake"; version = "1.20";
    src = { url = "https://mirrors.kernel.org/gnu/automake/automake-1.20.tar.xz";
            sha256 = "f6f34dad4cbe395715762b0710f7c511e39bd5cf777e6b95818ccbecf7714248"; };
    deps = [ perl autoconf ];
    # store-only PATH + config.site (recipes1). bash: configure insists on a "sturdy" POSIX shell for its testsuite (the world's sh fails
    # that probe) and finds it on PATH; NixOS's stdenv always has bash on PATH.
    nativeTools = [ base.bash ] ++ hostTools;
    build = ''
      export PATH=${autoconf}/bin:${perl}/bin:$PATH
      MAKEINFO=true ./configure --prefix="$out" PERL=${perl}/bin/perl
      gmake -j8 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/automake" --version'' "^automake \\(GNU automake\\) 1\\.20"}
    '';
  };

  libtool = mkSrcPkg {
    pname = "libtool"; version = "2.6.2";
    src = { url = "https://mirrors.kernel.org/gnu/libtool/libtool-2.6.2.tar.xz";
            sha256 = "2ef1067c16c97db930fd740cc9bc3d3ba9a583804ae5ac42cc3e8719e49e191e"; };
    deps = [ gnum4 ];
    # gnum4 on PATH and M4 exported, as nixpkgs' libtool has m4 in nativeBuildInputs: Makefile.in computes libtoolize's
    # ltdl_ac_aux_dir with `build-aux/extract-trace AC_CONFIG_AUX_DIR libltdl/configure.ac` inside backticks, and extract-trace
    # finds GNU m4 only by name on PATH or through M4 (configure's M4= does not reach it). Without either it dies quietly and
    # libtoolize shipped `ltdl_ac_aux_dir=""` (served bgbjnx5h): `libtoolize --ltdl` in a project with LT_CONFIG_LTDL_DIR then built
    # the sed filter `s||..|g`, which every sed rejects, and autoreconf failed (unixodbc, qnew2 2026-11-12).
    # x86 store-only only: aarch64 (hostTools = [ ]) has GNU m4 on its build PATH, and its libtoolize says "../build-aux" (measured on
    # the aarch64 out nwv2kws6), so its drv stays as it is; the seed instance (hostTools = [ ]) too.
    nativeTools = if hostTools == [ ] then hostTools else [ gnum4 ] ++ hostTools;   # store-only PATH + config.site (wave4)
    build = (if hostTools == [ ] then "" else ''
      export M4=${gnum4}/bin/m4
    '') + ''
      MAKEINFO=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static M4=${gnum4}/bin/m4
      gmake -j8 MAKEINFO=true; gmake install MAKEINFO=true
      ${scrub}
      ${dropDocs}
      ${chk ''"$out/bin/libtool" --version'' "GNU libtool\\) 2\\.6\\.2"}
      ${chk ''"$out/bin/libtoolize" --version'' "^libtoolize \\(GNU libtool\\) 2\\.6\\.2"}
    '' + (if hostTools == [ ] then "" else ''
      grep -qx '    ltdl_ac_aux_dir="../build-aux"' "$out/bin/libtoolize" || { echo "FATAL: libtoolize: ltdl_ac_aux_dir is not ../build-aux" >&2; exit 1; }
      # libtoolize --ltdl on a minimal project that bundles libltdl in a subdir (unixodbc's shape): it must write the subdir's
      # configure.ac and Makefile.am. With the empty ltdl_ac_aux_dir it wrote neither (sed: first RE may not be empty).
      T="$W/ltdl-t"; mkdir -p "$T/m4"; cd "$T"
      printf 'AC_INIT([t],[1])\nAC_CONFIG_AUX_DIR([build-aux])\nAC_CONFIG_MACRO_DIRS([m4])\nLT_CONFIG_LTDL_DIR([libltdl])\nLT_INIT([dlopen])\nLTDL_INIT([subproject])\nAC_OUTPUT\n' > configure.ac
      PATH="$out/bin:$PATH" "$BASH" "$out/bin/libtoolize" --copy --ltdl > "$W/ltdl-t.log" 2>&1 || { cat "$W/ltdl-t.log" >&2; echo "FATAL: libtoolize --ltdl failed" >&2; exit 1; }
      [ -s libltdl/configure.ac ] && [ -s libltdl/Makefile.am ] && grep -q '^AC_CONFIG_AUX_DIR(\[\.\./build-aux\])$' libltdl/configure.ac \
        || { cat "$W/ltdl-t.log" >&2; ls -la libltdl >&2; echo "FATAL: libtoolize --ltdl did not write libltdl/configure.ac + Makefile.am" >&2; exit 1; }
      ! grep -i "empty\|no previous regular" "$W/ltdl-t.log" >&2 || { echo "FATAL: libtoolize --ltdl: sed error" >&2; exit 1; }
      cd "$SRC"
    '');
  };
}
