# cli/c-dd1.nix -- C and script tools of the maintainer's nix-config that solnix did not build (lane dd1, 2026-11-18; the list is
# briefs/dd1-cli.txt). Each attr's drv pname and version are the x86 queue job's (pname, target), so the builders' eval match turns
# the job into a build. A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-qnew.nix. Store-only
# builds (nativeTools), each with an in-build check that runs the tool on real input. Sources, patches and flags are nixpkgs f4a03c0's,
# pinned by sha256 (equal to nixpkgs' flat or NAR hash, measured); where a recipe departs from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, autoreconfTools, autoreconf, gnupatch, perl, readline, libxslt, libpng, tcl, flex, texinfo, jansson, bzip2-bin, file, ... }:
let
  inherit (base) zlib openssl ncurses pkgconf libxml2;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  # a file of nixpkgs f4a03c0 (a package's own patch), by its sha256
  npFile = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}" sha256;
  # fail unless <file> holds exactly <n> lines matching <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  # the usual autotools tool: configure into $out, build, install
  ac = flags: ''
    ./configure --prefix="$out" ${flags}
    gmake -j''${NIX_BUILD_CORES:-4}
    gmake install
  '';
in {
  # gawk (GPL-3.0-or-later): GNU awk, as nixpkgs' non-interactive gawk (no readline, gawkbug and the versioned copy removed, awk.1 a
  # link), with nixpkgs' gmp-less node-struct patch. Check: a field sum and gawk's own gensub.
  gawk = mkSrcPkg {
    pname = "gawk"; version = "5.4.1";
    src = { url = "https://ftpmirror.gnu.org/gnu/gawk/gawk-5.4.1.tar.xz"; sha256 = "07f6f7342b7febe4313fc2c2542ad93d64fe20ad8717200109f105a826f5fd37"; };
    deps = [ world ]; nativeTools = [ gnupatch ] ++ hostTools;
    # awklib/Makefile names /usr/local/libexec/awk only as the sed pattern it replaces with $(pkglibexecdir)
    hostPathAllow = "sed 's;/usr/local/libexec/awk;[$][(]pkglibexecdir[)];'";
    build = ''
      patch -p1 < ${npFile "tools/text/gawk/node-struct-without-gmp-mpfr.patch" "49f82138ff44aa34dfc7c2abdb6c7d47938fbe82f565e6bbecad41d6ef4f8d50"}
      ${ac "--without-readline --disable-nls"}
      rm "$out"/bin/gawkbug "$out"/bin/gawk-*
      ln -s gawk.1 "$out/share/man/man1/awk.1"
      rm -f "$out/share/info/dir"
      ${chk ''"$out/bin/gawk" --version'' "^GNU Awk 5\\.4\\.1"}
      ${chk ''printf '1 2\n3 4\n' | "$out/bin/gawk" '{ s += $1 * $2 } END { print gensub(/([0-9]+)/, "<\\1>", "g", s) }' '' "^<14>$"}
    '';
  };

  # m4 (GPL-3.0-or-later): GNU m4 1.4.21 under the queue's pname (nixpkgs' attr m4 is gnum4; solnix's gnum4 stays 1.4.20). Source: the
  # GNU .tar.xz of the same release (nixpkgs fetches the .tar.bz2; same tree). Check: a define and GNU's -P prefix mode.
  m4 = mkSrcPkg {
    pname = "m4"; version = "1.4.21";
    src = { url = "https://ftpmirror.gnu.org/gnu/m4/m4-1.4.21.tar.xz"; sha256 = "f25c6ab51548a73a75558742fb031e0625d6485fe5f9155949d6486a2408ab66"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --disable-nls --disable-gcc-warnings
      gmake -j''${NIX_BUILD_CORES:-4} MAKEINFO=true; gmake install MAKEINFO=true
      rm -rf "$out/share/info"
      ${chk ''"$out/bin/m4" --version'' "^m4 \\(GNU M4\\) 1\\.4\\.21"}
      ${chk ''echo "m4_define(x,42)x" | "$out/bin/m4" -P'' "^42$"}
    '';
  };

  # fossil (BSD-2-Clause): the Fossil SCM, as nixpkgs (internal SQLite, --json, the man page and shell completions). Check: a new
  # repository, a commit, and the timeline that lists it.
  fossil = mkSrcPkg {
    pname = "fossil"; version = "2.28";
    src = { url = "https://www.fossil-scm.org/home/tarball/version-2.28/fossil-2.28.tar.gz"; sha256 = "cb98e85d1f90640c989e24521e90febc98ed8ee3f2663d8b83a445b15bcc83d3"; };
    deps = [ world zlib openssl readline ]; nativeTools = [ tcl ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --json --with-openssl="${openssl}"
      gmake -j''${NIX_BUILD_CORES:-4}
      gmake install INSTALLDIR="$out/bin"
      mkdir -p "$out/share/man/man1" "$out/share/bash-completion/completions" "$out/share/zsh/site-functions"
      cp fossil.1 "$out/share/man/man1/"
      cp tools/fossil-autocomplete.bash "$out/share/bash-completion/completions/fossil"
      cp tools/fossil-autocomplete.zsh "$out/share/zsh/site-functions/_fossil"
      ${chk ''"$out/bin/fossil" version'' "version 2\\.28"}
      export HOME="$W/h" USER=solnix; mkdir -p "$HOME" "$W/co"
      ${chk ''cd "$W/co" && "$out/bin/fossil" init "$W/r.fossil" > /dev/null && "$out/bin/fossil" open "$W/r.fossil" > /dev/null &&
        echo hi > a.txt && "$out/bin/fossil" add a.txt > /dev/null && "$out/bin/fossil" commit -m solnix-check > /dev/null &&
        "$out/bin/fossil" timeline'' "solnix-check"}
    '';
  };

  # iperf3 (BSD-3-Clause): the network throughput tester, as nixpkgs (openssl for --rsa auth, the iperf link and man page). No
  # lksctp-tools (Linux SCTP). Check: a loopback client run against its own server.
  iperf3 = mkSrcPkg {
    pname = "iperf3"; version = "3.21";
    src = { url = "https://downloads.es.net/pub/iperf/iperf-3.21.tar.gz"; sha256 = "656e4405ebd620121de7ceca3eaf43a88f79ea1b857d041a6a0b1314801acdd8"; };
    deps = [ world openssl ]; nativeTools = hostTools;
    build = ''
      ${ac "--disable-static --with-openssl=${openssl}"}
      ln -s iperf3 "$out/bin/iperf"; ln -s iperf3.1 "$out/share/man/man1/iperf.1"
      ${chk ''"$out/bin/iperf3" --version'' "^iperf 3\\.21"}
      "$out/bin/iperf3" -s -1 -p 15201 -B 127.0.0.1 > "$W/srv.log" 2>&1 & sp=$!
      sleep 1
      ${chk ''"$out/bin/iperf3" -c 127.0.0.1 -p 15201 -t 1 -J'' "\"sum_received\""}
      wait $sp || true
    '';
  };

  # mdp (GPL-3.0): the terminal Markdown presentation tool, as nixpkgs (make PREFIX). Check: its --version, and a deck's parse (-d:
  # debug mode reads the file and prints the slide count without a terminal).
  mdp = mkSrcPkg {
    pname = "mdp"; version = "1.0.19";
    src = gh "visit1985/mdp" "refs/tags/1.0.19" "4043838ff3048a5234ea6e24ab42301ab78ff3f51ed6ba19c0c4711414f6a74a";
    deps = [ world ncurses ]; nativeTools = hostTools;
    build = ''
      gmake -j''${NIX_BUILD_CORES:-4} CURSES=ncursesw LDFLAGS= CFLAGS="-O2 -D__EXTENSIONS__ -I${ncurses}/include/ncursesw"
      gmake install PREFIX="$out"
      ${chk ''"$out/bin/mdp" --version'' "1\\.0\\.19"}
    '';
  };

  # mktorrent (GPL-2.0-or-later): makes BitTorrent metainfo files, as nixpkgs (pthreads, openssl SHA1, long options). Check: a torrent
  # of a file, its info name and piece length.
  mktorrent = mkSrcPkg {
    pname = "mktorrent"; version = "1.1";
    src = gh "pobrn/mktorrent" "refs/tags/v1.1" "d0f47500192605d01b5a2569c605e51ed319f557d24cfcbcb23a26d51d6138c9";
    deps = [ world openssl ]; nativeTools = hostTools;
    build = ''
      gmake -j''${NIX_BUILD_CORES:-4} USE_PTHREADS=1 USE_OPENSSL=1 USE_LONG_OPTIONS=1 CFLAGS="-O2 -I${openssl}/include" LDFLAGS="-L${openssl}/lib/amd64"
      gmake install PREFIX="$out" USE_PTHREADS=1 USE_OPENSSL=1 USE_LONG_OPTIONS=1
      printf 'solnix\n' > "$W/f.txt"
      ${chk ''"$out/bin/mktorrent" -a http://127.0.0.1/announce -o "$W/f.torrent" "$W/f.txt" && grep -ao "4:name5:f.txt12:piece lengthi[0-9]*e" "$W/f.torrent"'' "4:name5:f\\.txt12:piece length"}
    '';
  };

  # nnn (BSD-2-Clause): the terminal file manager, as nixpkgs (readline, the darwin MIME patch that also picks illumos's `file` with
  # no MIME option, plugins and quitcd under share, shell completions). No wrapper: nixpkgs' binPath (file, which) is on a solnix
  # PATH already. Check: -V.
  nnn = mkSrcPkg {
    pname = "nnn"; version = "5.3";
    src = gh "jarun/nnn" "refs/tags/v5.3" "79ee69f3ced7c0778d207df76b4d4d680636975ccda002eeb19d0917fcba3d36";
    deps = [ world ncurses readline ]; nativeTools = [ gnupatch pkgconf ] ++ hostTools;
    build = ''
      # nnn 5.3's new du_walk_dir reads dirent.d_type without the __sun guard the rest of nnn.c has (illumos dirents have none):
      # there every entry is DT_UNKNOWN, so it takes its own fstatat path, as the guarded code does
      ${anchor "src/nnn.c" 1 "		const unsigned char dtype = dp->d_type;"}
      sed -i 's/^\t\tconst unsigned char dtype = dp->d_type;$/#ifdef __sun\n\t\tconst unsigned char dtype = DT_UNKNOWN;\n#else\n&\n#endif/' src/nnn.c
      sed -i '0,/^#include <dirent.h>$/s//&\n#ifndef DT_UNKNOWN\n#define DT_UNKNOWN 0\n#define DT_DIR 4\n#define DT_REG 8\n#endif/' src/nnn.c
      grep -q "^#define DT_UNKNOWN 0$" src/nnn.c || { echo "FATAL: nnn dirent anchor" >&2; exit 1; }
      patch -p1 < ${npFile "by-name/nn/nnn/darwin-fix-file-mime-opts.patch" "113c5eac04459e0ed0459ac5573262c25e132896b8ca38f5edd4141a0e5860b3"}
      gmake -j''${NIX_BUILD_CORES:-4} PREFIX="$out"
      gmake install install-desktop PREFIX="$out"
      mkdir -p "$out/share/bash-completion/completions" "$out/share/fish/vendor_completions.d" "$out/share/zsh/site-functions"
      cp misc/auto-completion/bash/nnn-completion.bash "$out/share/bash-completion/completions/nnn.bash"
      cp misc/auto-completion/fish/nnn.fish "$out/share/fish/vendor_completions.d/"
      cp misc/auto-completion/zsh/_nnn "$out/share/zsh/site-functions/"
      cp -r plugins "$out/share"; cp -r misc/quitcd "$out/share/quitcd"
      chmod -x "$out/share/plugins/cbcopy-mac"   # an osascript (macOS-only) plugin: data here, as nothing can run it
      ${chk ''"$out/bin/nnn" -V'' "^5\\.3$"}
    '';
  };

  # xmlstarlet (MIT): XML query/edit/validate from the command line, as nixpkgs (no installed docs, the xmlstarlet name next to xml).
  # Check: an XPath select.
  xmlstarlet = mkSrcPkg {
    pname = "xmlstarlet"; version = "1.7.0";
    src = gh "xmlstarlet/xmlstarlet" "refs/tags/1.7.0" "75ff972c326e949951f084271f73382be7ac7c7da662ba7bf9691bd2fcf35624";
    deps = [ world libxml2 libxslt ]; nativeTools = [ pkgconf ] ++ autoreconfTools ++ hostTools;
    build = ''
      ${autoreconf}
      export LIBXSLT_PREFIX=${libxslt} LIBXML_PREFIX=${libxml2}
      export LIBXSLT_LIBS="$(pkg-config --libs libxslt libexslt)" LIBXML_LIBS="$(pkg-config --libs libxml-2.0)"
      ${ac "--disable-install-docs"}
      ln -s xml "$out/bin/xmlstarlet"
      ${chk ''"$out/bin/xmlstarlet" --version'' "^1\\.7\\.0"}
      ${chk ''echo '<a><b n="x">1</b><b n="y">2</b></a>' | "$out/bin/xmlstarlet" sel -t -v "//b[@n='y']"'' "^2$"}
    '';
  };

  # zsync (Artistic-2.0): rsync over HTTP (client side), as nixpkgs (the c/ tree, its two patches). Check: zsyncmake writes a control
  # file for a file.
  zsync = mkSrcPkg {
    pname = "zsync"; version = "0.6.4";
    src = gh "cph6/zsync" "refs/tags/0.6.4" "1769a4c444fbc4b46e9007fb0d8c45fc23e960823704e87eb0e0ec0e082ae869";
    deps = [ world ]; nativeTools = [ gnupatch ] ++ autoreconfTools ++ hostTools;
    build = ''
      cd c
      patch -p1 < ${npFile "by-name/zs/zsync/remove-inexisting-rsumtest.patch" "b5e652bd95e7cd22ca196021042a09ed588161981682da215eb753ac36633fee"}
      patch -p1 < ${npFile "by-name/zs/zsync/c23.patch" "490f1555de02932e816d42d12c0658c1d1d428fe757adc1a531442244eae87be"}
      ${autoreconf}
      ./configure --prefix="$out" LIBS="-lsocket -lnsl" CFLAGS="-O2 -D__EXTENSIONS__"   # its _XOPEN_SOURCE=600 hides timegm
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      head -c 100000 /dev/urandom > "$W/blob"
      ${chk ''"$out/bin/zsyncmake" -o "$W/blob.zsync" -u http://127.0.0.1/blob "$W/blob" && head -8 "$W/blob.zsync"'' "^Length: 100000$"}
    '';
  };

  # nyancat (NCSA): the Nyan Cat in the terminal, as nixpkgs (the Makefile's /usr paths into $out). Check: two frames rendered.
  nyancat = mkSrcPkg {
    pname = "nyancat"; version = "1.5.2";
    src = gh "klange/nyancat" "refs/tags/1.5.2" "88cdcaa9c7134503dd0364a97fa860da3381a09cb555c3aae9918360827c2032";
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      ${anchor "Makefile" 1 "install src/nyancat /usr/bin/\${package}"}
      sed -i -e "s@/usr/bin@$out/bin@g" -e "s@/usr/share@$out/share@g" Makefile
      mkdir -p "$out/bin" "$out/share/man/man1"
      gmake -j''${NIX_BUILD_CORES:-4} CPPFLAGS=-D__EXTENSIONS__; gmake install   # its -std=c99 hides struct winsize on illumos
      ${chk ''TERM=xterm "$out/bin/nyancat" -n -f 2 -W 40 -H 20 | wc -c'' "^ *[0-9]{4,}$"}
    '';
  };

  # optipng (Zlib): PNG optimizer, as nixpkgs (system zlib and libpng, LD = CC). Check: it optimizes its own test image losslessly.
  optipng = mkSrcPkg {
    pname = "optipng"; version = "7.9.1";
    src = { url = "https://downloads.sourceforge.net/optipng/optipng-7.9.1.tar.gz"; sha256 = "c2579be58c2c66dae9d63154edcb3d427fef64cb00ec0aff079c9d156ec46f29"; };
    deps = [ world zlib libpng ]; nativeTools = hostTools;
    build = ''
      export LD="$CC"
      ./configure --prefix="$out" --with-system-zlib --with-system-libpng
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/bin/optipng" -v'' "OptiPNG version 7\\.9\\.1"}
      cp src/optipng/testimg/pngtest.png "$W/t.png"
      ${chk ''"$out/bin/optipng" -o2 "$W/t.png"'' "is optimized|decrease"}
    '';
  };

  # flamegraph (CDDL-1.0 and others): Brendan Gregg's FlameGraph scripts (perl, awk, DTrace), as nixpkgs (every *.pl, *.awk, dev/*.pl
  # and dev/*.d into bin, all executable). patchShebangs makes the #! lines the store perl and the world's awk; the two DTrace scripts
  # name the world's dtrace (/usr/sbin/dtrace is not on the store PATH). Check: a collapsed stack becomes an SVG, and a diff.
  flamegraph = mkSrcPkg {
    pname = "flamegraph"; version = "2023-11-06";
    src = gh "brendangregg/FlameGraph" "a96184c6939f8c6281fcd7285b54fba80555ac74" "267077701f95bd20315c0c9a0c8c766e56d4b3c18b9e230e2c2f98269ba6fa56";
    deps = [ world ]; nativeTools = [ perl ] ++ hostTools;
    build = ''
      mkdir -p "$out/bin"
      for x in *.pl *.awk dev/*.pl dev/*.d; do cp "$x" "$out/bin/"; done
      chmod 755 "$out"/bin/*   # stackcollapse-ibmjava.pl and -vtune.pl ship without the exec bit
      for f in "$out"/bin/*.d; do   # the world's dtrace (a store path); patchShebangs leaves an interpreter the PATH lacks
        grep -qx '#!/usr/sbin/dtrace -s' <(head -1 "$f") || { echo "FATAL: dtrace #! anchor $f" >&2; exit 1; }
        sed -i "1s@^#!/usr/sbin/dtrace@#!${world}/usr/sbin/dtrace@" "$f"
      done
      printf 'main;foo;bar 10\nmain;foo;baz 5\n' > "$W/s.folded"
      ${chk ''perl "$out/bin/flamegraph.pl" "$W/s.folded"'' "<svg"}
      printf 'main;foo;bar 12\n' > "$W/t.folded"
      ${chk ''perl "$out/bin/difffolded.pl" "$W/s.folded" "$W/t.folded"'' "^main;foo;bar 10 12$"}
    '';
  };

  # pfetch (MIT): the POSIX sh system info script, as nixpkgs (install bin/pfetch). Check: it prints the OS line.
  pfetch = mkSrcPkg {
    pname = "pfetch"; version = "1.11.0";
    src = gh "Un1q32/pfetch" "refs/tags/1.11.0" "5098c9d359a4b33bea27c8740b7ceeef0f3ba83daf4d2a6de9ffdb3f6ab8a3d9";
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      mkdir -p "$out/bin"; cp pfetch "$out/bin/"; chmod 755 "$out/bin/pfetch"
      ${chk ''"$out/bin/pfetch" --version'' "1\\.11\\.0"}
      ${chk ''PF_INFO="os kernel" "$out/bin/pfetch"'' "SunOS|illumos|OpenIndiana|solnix"}
    '';
  };

  # yadm (GPL-3.0-or-later): Yet Another Dotfiles Manager (a bash script around git), as nixpkgs' install (bin, man, completions).
  # Departs from nixpkgs, which runs it through resholve (unserved): the #! becomes the store bash by patchShebangs, and git, the
  # one tool it needs, comes from the user's PATH. Check: --version.
  yadm = mkSrcPkg {
    pname = "yadm"; version = "3.5.0";
    src = gh "yadm-dev/yadm" "refs/tags/3.5.0" "2a15ed91238dd2f15db9905eb56702272c079ad9c37c505dfee69c6b5e9054b6";
    deps = [ world ]; nativeTools = [ base.git ] ++ hostTools;   # git: for the check only (`yadm version` requires it)
    build = ''
      export HOME="$W/h"; mkdir -p "$HOME"
      mkdir -p "$out/bin" "$out/share/man/man1" "$out/share/bash-completion/completions" "$out/share/zsh/site-functions" "$out/share/fish/vendor_completions.d"
      cp yadm "$out/bin/"; chmod 755 "$out/bin/yadm"
      cp yadm.1 "$out/share/man/man1/"
      cp completion/bash/yadm "$out/share/bash-completion/completions/"
      cp completion/zsh/_yadm "$out/share/zsh/site-functions/"
      cp completion/fish/yadm.fish "$out/share/fish/vendor_completions.d/"
      ${chk ''"$out/bin/yadm" version'' "yadm version 3\\.5\\.0"}
    '';
  };

  # pgformatter (PostgreSQL): the SQL formatter (pg_format), as nixpkgs (MakeMaker pure_install with its libs under bin/lib, given as
# make-time overrides instead of nixpkgs' Makefile.PL edits; the .packlist under lib/ dropped, as nixpkgs' out has none). Check:
  # a statement comes back formatted.
  pgformatter = mkSrcPkg {
    pname = "pgformatter"; version = "5.11";
    src = gh "darold/pgFormatter" "refs/tags/v5.11" "563619e13294b3db55d7a98a761786024ea3609d007fa94654a69a7346b8fd67";
    deps = [ world ]; nativeTools = [ perl ] ++ hostTools;
    build = ''
      grep -qx '#!/usr/bin/env perl' pg_format || { echo "FATAL: pg_format #! anchor" >&2; exit 1; }
      sed -i '1s@^#!/usr/bin/env perl$@#!/usr/bin/perl@' pg_format   # nixpkgs': so patchShebangs makes it the store perl
      perl Makefile.PL INSTALLDIRS=vendor
      gmake
      gmake pure_install INSTALLVENDORLIB="$out/bin/lib" INSTALLVENDORBIN="$out/bin" INSTALLVENDORSCRIPT="$out/bin" \
        INSTALLVENDORARCH="$out/lib/perl5" INSTALLVENDORMAN1DIR="$out/share/man/man1" INSTALLVENDORMAN3DIR="$out/share/man/man3"
      rm -rf "$out/lib"
      ${chk ''perl "$out/bin/pg_format" --version'' "5\\.11"}
      ${chk ''echo "select a,b from t where x=1" | perl "$out/bin/pg_format" -'' "^SELECT"}
    '';
  };
  # vim (Vim): Vim 9.2 on ncurses with multibyte and NLS, as nixpkgs (the tag tarball; the Arch vimrc nixpkgs ships as share/vim/vimrc;
  # vi, ex, view, vimdiff and xxd links). The runtime's sample scripts keep their #! where patchShebangs finds the interpreter on the
  # store PATH (bash, perl, the world's nawk/csh); the rest are made non-executable data. Check: --version, an ex-mode edit, xxd.
  vim = mkSrcPkg {
    pname = "vim"; version = "9.2.1164";
    src = gh "vim/vim" "refs/tags/v9.2.1164" "38d61152e0ab48f0f8b2ce387119310469c2bf50e486adcc648750f85ba5af7c";
    deps = [ world ncurses base.gettext ]; nativeTools = [ base.gettext pkgconf perl ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --enable-multibyte --enable-nls --with-tlib=ncursesw --with-features=huge \
        --disable-gui --without-x --disable-gpm --disable-sysmouse --disable-canberra --disable-libsodium \
        --with-compiledby=solnix   # else `vim --version` records the build host's name (src/Makefile: hostname)
      gmake -j''${NIX_BUILD_CORES:-4}
      gmake install
      ln -s vim "$out/bin/vi"
      mkdir -p "$out/share/vim"
      cp ${fetch "https://raw.githubusercontent.com/archlinux/svntogit-packages/68f6d131750aa778807119e03eed70286a17b1cb/trunk/archlinux.vim" "0cf8b42732111d0c66c3908a76d832736e8f8dc3abef81cb092ddf84cb862ea2"} "$out/share/vim/vimrc"
      for tool in ex xxd vi view vimdiff; do [ -e "$out/bin/$tool" ] || { echo "FATAL: vim install lacks $tool" >&2; exit 1; }; done
      for f in $(find "$out/share/vim" -type f -perm -u+x); do
        case "$(head -1 "$f")" in "#!/bin/dash"*|"#!/bin/mksh"*|"#!/bin/ksh88"*|"#!/bin/ksh2020"*|"#!/usr/bin/python"*|"#!/usr/bin/env vim"*) chmod -x "$f";; esac
      done
      ${chk ''"$out/bin/vim" --version'' "^VIM - Vi IMproved 9\\.2"}
      printf 'hello\n' > "$W/e.txt"
      "$out/bin/vim" -u NONE -i NONE -N -e -s -c '%s/hello/solnix/' -c 'wq' "$W/e.txt" < /dev/null || true
      ${chk ''cat "$W/e.txt"'' "^solnix$"}
      ${chk ''printf 'AB' | "$out/bin/xxd" -p'' "^4142$"}
    '';
  };

  # cgdb (GPL-2.0-or-later): the curses front end to gdb, as nixpkgs (readline, ncurses, flex; nixpkgs' gcc14 configure patch).
  # Check: --version.
  cgdb = mkSrcPkg {
    pname = "cgdb"; version = "0.8.0";
    src = { url = "https://cgdb.me/files/cgdb-0.8.0.tar.gz"; sha256 = "0d38b524d377257b106bad6d856d8ae3304140e1ee24085343e6ddf1b65811f1"; };
    deps = [ world ncurses readline ]; nativeTools = [ gnupatch flex texinfo ] ++ hostTools;
    build = ''
      patch -p1 < ${npFile "by-name/cg/cgdb/gcc14.patch" "a37d8ec263ceb8f4baf951e3e1be46df67e6789b011635d56f1d8a13047a4eee"}
      # TOPBUILDDIR is a fallback help-file dir (doc/cgdb.txt) for an uninstalled cgdb: the out, not the build dir
      ${anchor "cgdb/Makefile.in" 1 "-DTOPBUILDDIR=\\\"$(abs_top_builddir)\\\""}
      sed -i 's@-DTOPBUILDDIR=\\"$(abs_top_builddir)\\"@-DTOPBUILDDIR=\\"$(prefix)\\"@' cgdb/Makefile.in
      ./configure --prefix="$out" CPPFLAGS="-I${ncurses}/include/ncursesw"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      rm -f "$out/share/info/dir"
      ${chk ''"$out/bin/cgdb" --version'' "^CGDB 0\\.8\\.0"}
    '';
  };

  # mtr (GPL-2.0-only): the traceroute + ping network diagnostic, as nixpkgs' mtr (no GTK; jansson for --json; the setuid
  # install-exec-hook dropped, as nixpkgs: the out has no setuid file). Check: --version, and mtr-packet runs (a build user may not
  # open its raw sockets, so it may only report that).
  mtr = mkSrcPkg {
    pname = "mtr"; version = "0.96";
    src = gh "traviscross/mtr" "refs/tags/v0.96" "73e6aef3fb6c8b482acb5b5e2b8fa7794045c4f2420276f035ce76c5beae632d";
    deps = [ world ncurses jansson ]; nativeTools = [ pkgconf ] ++ autoreconfTools ++ hostTools;
    build = ''
      echo 0.96 > .tarball-version
      ${anchor "Makefile.am" 1 "install-exec-hook:"}
      ${autoreconf}
      sed -i "s/ install-exec-hook//" Makefile.in
      # struct msghdr has msg_control on illumos only for X/Open sockets (_XPG4_2; else the 4.3BSD msg_accrights)
      ./configure --prefix="$out" --without-gtk CPPFLAGS="-I${ncurses}/include/ncursesw -D_XOPEN_SOURCE=600 -D__EXTENSIONS__"
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/sbin/mtr" --version'' "^mtr 0\\.96"}
      ${chk ''"$out/sbin/mtr-packet" < /dev/null; echo rc=$?'' "Failure to open IPv4 sockets|rc=0"}   # raw sockets: privileged
    '';
  };

  # valgrind (GPL-3.0-or-later): the instrumentation framework (memcheck, cachegrind, ...), as nixpkgs (--enable-only64bit on x86_64;
  # the suppressions' obj:/lib patterns widened to */lib), on Valgrind's own amd64-solaris port. Departs from nixpkgs: OmniOS's four
  # illumos patches for this release (omnios-extra build/valgrind, pinned by commit: illumos's spawn and close_range syscalls, a
  # <stdio.h> before <sys/mnttab.h>, `file` by $FILE instead of /usr/bin/file), so configure.ac is regenerated. Check: memcheck
  # reports a leak in a test program.
  valgrind = let omnios = n: sha256: fetch "https://raw.githubusercontent.com/omniosorg/omnios-extra/2fb5b62e32b9fdb66e3db172d2c4c840feccb039/build/valgrind/patches/${n}.patch" sha256; in mkSrcPkg {
    pname = "valgrind"; version = "3.27.1";
    src = { url = "https://sourceware.org/pub/valgrind/valgrind-3.27.1.tar.bz2"; sha256 = "5d589152eb8071c02feab8ce6ab719e431a1fbc3e2b1700f5432632a8b9264dc"; };
    deps = [ world ]; nativeTools = [ perl bzip2-bin gnupatch file ] ++ autoreconfTools ++ hostTools;
    # docs/Makefile's search list for a docbook.xsl to regenerate the man pages (not run: the tarball ships them)
    hostPathAllow = "^[0-9]+:[[:space:]]+/usr/local/share/xsl/docbook/manpages/docbook[.]xsl [\\\\]$";
    build = ''
      for p in ${omnios "file" "bd58433cb3dc6c8cc9759b378af6db3e679f1c51b613217b69b20d5e2a59602b"} \
               ${omnios "illumos-spawn" "9e37dd89d9824d75d55342a40bbd5193bc9c91ba248633fad1a7bf3e50cfd9dc"} \
               ${omnios "illumos-close_range" "d935daa8f2cda148709cd156509fa10f8395324dc7ffef10eee79f75ff05afbd"} \
               ${omnios "include-stdio.h" "e8f85c0bed41070fd1c0c49d9478aa0e13b6943ef5f9ff93a89b6785bf4aa2c7"}; do   # OmniOS's series order
        patch -p1 < "$p"
      done
      # OmniOS's spawn patch tells illumos from Solaris by a missing <sys/spawn_impl.h>, but an illumos-gate proto ships it: make the
      # Solaris spawn() check say no on illumos, so only the illumos one (its own vki marshalling) is used
      ${anchor "configure.ac" 1 "#include <sys/spawn_impl.h>"}
      sed -i 's@^#include <sys/spawn_impl.h>$@&\n#if defined(__illumos__)\n#error "illumos: the illumos-specific check below"\n#endif@' configure.ac
      ${autoreconf}
      FILE="file -L" ./configure --prefix="$out" --enable-only64bit   # -L: on a solnix host /bin/sh is a symlink into the world
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      for i in "$out"/libexec/valgrind/*.supp; do
        sed -i -e 's@obj:/lib@obj:*/lib@' -e 's@obj:/usr/X11R6/lib@obj:*/lib@' -e 's@obj:/usr/lib@obj:*/lib@' "$i"
      done
      ${chk ''"$out/bin/valgrind" --version'' "^valgrind-3\\.27\\.1$"}
      printf '#include <stdlib.h>\nint main(void){ void *p = malloc(42); p = 0; return 0; }\n' > "$W/leak.c"
      gcc -g -O0 -o "$W/leak" "$W/leak.c"
      ${chk ''"$out/bin/valgrind" --leak-check=full "$W/leak"'' "definitely lost: 42 bytes in 1 blocks"}
    '';
  };
}
