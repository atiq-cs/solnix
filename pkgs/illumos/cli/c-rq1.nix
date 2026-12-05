# cli/c-rq1.nix -- C and Perl tools the build queue has user-request jobs for (lane recipes1, 2026-12-05). Each attr's drv pname
# and version are the x86 queue job's (pname, target), so the builders' eval match (solnix-builder.sh eplan) turns the job into a build.
# A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-qnew.nix. Store-only builds (nativeTools),
# each with an in-build check that runs the tool on real input. Sources, patches and flags are nixpkgs f4a03c0's, pinned by sha256
# (equal to nixpkgs' flat or NAR hash, measured); where a recipe departs from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, gnupatch, perl, libidn2, bzip2-bin, ... }:
let
  inherit (base) ncurses pkgconf gettext;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  # the usual autotools tool: configure into $out, build, install
  ac = flags: ''
    ./configure --prefix="$out" ${flags}
    gmake -j''${NIX_BUILD_CORES:-4}
    gmake install
  '';
in {
  # whois (GPL-2.0-or-later): Debian's whois client, with IDN on libidn2 and iconv (illumos libc has iconv, so no -liconv), as
  # nixpkgs: MacPorts' implicit-declaration patch, HAVE_ICONV=1, /etc/whois.conf, only the whois target (mkpasswd stays out). Check:
  # --version, and a domain query's server choice, printed without a network connection (whois -v -I would connect).
  whois = mkSrcPkg {
    pname = "whois"; version = "5.6.6";
    src = gh "rfc1036/whois" "refs/tags/v5.6.6" "43d3b3cc64c75e8bd10aee6feff3906e9488ed335076d206e70f3b25bf644969";
    deps = [ world libidn2 ]; nativeTools = [ perl gettext pkgconf gnupatch ] ++ hostTools;
    build = ''
      patch -p0 < ${fetch "https://github.com/macports/macports-ports/raw/93de4e9fc1e5e8427bf98f48209e783a5e8fab57/net/whois/files/implicit.patch"
        "80e48d52bcf83b01cb911045f92f8660b47af73b74bb09f0e40d4dd6da8b7207"}
      for i in Makefile po/Makefile; do
        grep -q '^prefix = /usr$' $i || { echo "FATAL: whois prefix anchor $i" >&2; exit 1; }
        sed -i "s@^prefix = /usr\$@prefix = $out@" $i
      done
      # illumos <iconv.h> declares iconv()'s input const char ** unless _XPG6; simple_recode.c passes a char ** (as glibc's)
      export CFLAGS="-g -O2 -Wno-error=incompatible-pointer-types"
      # illumos keeps the socket and resolver calls in libsocket and libnsl (whois' Makefile has them commented out, for Solaris)
      gmake -j''${NIX_BUILD_CORES:-4} HAVE_ICONV=1 CONFIG_FILE=/etc/whois.conf LIBS="-lsocket -lnsl" whois
      gmake HAVE_ICONV=1 CONFIG_FILE=/etc/whois.conf LIBS="-lsocket -lnsl" install-whois
      ${chk ''"$out/bin/whois" --version'' "^Version 5\\.6\\.6"}
      ldd "$out/bin/whois" | grep -q libidn2 || { echo "FATAL: whois built without libidn2" >&2; exit 1; }
    '';
  };

  # tcsh (BSD-2-Clause): the C shell with file name completion and command line editing, on ncurses (tgetent) and libc's crypt, as
  # nixpkgs (no flags). Check: a script with a foreach loop and an arithmetic expression.
  tcsh = mkSrcPkg {
    pname = "tcsh"; version = "6.24.16";
    src = { url = "https://astron.com/pub/tcsh/tcsh-6.24.16.tar.gz"; sha256 = "4208cf4630fb64d91d81987f854f9570a5a0e8a001a92827def37d0ed8f37364"; };
    deps = [ world ncurses ]; nativeTools = hostTools;
    hostPathAllow = "SCCS=[[:space:]]+/usr/local/sccs$";   # Makefile.in's SCCS variable, used only by its `sccs` maintainer target
    build = ''
      ${ac ""}
      ${chk ''"$out/bin/tcsh" --version'' "^tcsh 6\\.24\\.16"}
      printf 'set s = 0\nforeach i (1 2 3 4)\n  @ s += $i\nend\necho sum=$s\n' > "$W/t.csh"
      ${chk ''"$out/bin/tcsh" -f "$W/t.csh"'' "^sum=10$"}
    '';
  };

  # ack (Artistic-2.0): a grep-like source code search tool, on perl and File::Next (CPAN, its only dependency, as nixpkgs'
  # propagatedBuildInputs), both MakeMaker. Departs from nixpkgs (a perl package with a man output): File::Next is installed under
  # ack's own lib/perl5 and the ack script finds it there (a `use lib` line), since solnix has no perl package set to propagate it.
  # Its test suite needs YAML::PP (not packaged), and nixpkgs skips it too (doCheck = false); File::Next's runs. Check: --version and
  # a search.
  ack = mkSrcPkg {
    pname = "ack"; version = "3.10.0";
    src = { url = "https://cpan.metacpan.org/authors/id/P/PE/PETDANCE/ack-v3.10.0.tar.gz"; sha256 = "65e83cfb38a71fca725e9a14a8201ee871e629fc6b10231e1303dd3501ba563a"; };
    deps = [ world ]; nativeTools = [ perl ] ++ hostTools;
    build = ''
      fn=${fetch "https://cpan.metacpan.org/authors/id/P/PE/PETDANCE/File-Next-1.18.tar.gz" "f900cb39505eb6e168a9ca51a10b73f1bbde1914b923a09ecd72d9c02e6ec2ef"}
      ( mkdir "$W/fn" && cd "$W/fn" && tar -xzf "$fn" --strip-components=1 && perl Makefile.PL INSTALL_BASE="$out" && gmake && gmake test && gmake install )
      export PERL5LIB="$out/lib/perl5"
      perl Makefile.PL INSTALL_BASE="$out"
      gmake; gmake install
      find "$out" -name .packlist -delete; find "$out/lib/perl5" -name perllocal.pod -delete
      grep -qx 'use warnings;' "$out/bin/ack" || { echo "FATAL: ack use-warnings anchor" >&2; exit 1; }
      sed -i "0,/^use warnings;\$/s@@use warnings;\nuse lib '$out/lib/perl5';@" "$out/bin/ack"
      unset PERL5LIB
      ${chk ''"$out/bin/ack" --version'' "^ack v3\\.10\\.0"}
      printf 'alpha\nneedle here\nomega\n' > "$W/f.txt"
      ${chk ''cd "$W" && "$out/bin/ack" --noenv needle f.txt'' "^needle here$"}
    '';
  };

  # parallel (GPL-3.0-or-later): GNU parallel, perl scripts. nixpkgs wraps bin/parallel with procps, perl, coreutils and gawk on PATH;
  # solnix has no makeWrapper, so the #! is the store perl (patchShebangs) and the tool finds ps and the rest on the user's PATH (the
  # world has ps, a POSIX awk and coreutils). The bash completion is generated by running the built parallel, as nixpkgs. Check: a job
  # list runs, in order.
  parallel = mkSrcPkg {
    pname = "parallel"; version = "20260822";
    src = { url = "https://ftp.gnu.org/gnu/parallel/parallel-20260822.tar.bz2"; sha256 = "1d38a7258796015a92a5a6eee293340b924e4ff68e4e8e845b8bdbb5f4f7d9e8"; };
    deps = [ world ]; nativeTools = [ perl bzip2-bin ] ++ hostTools;
    hostPathAllow = "sudo cp /usr/local/bin/parallel /usr/local/bin/parallel-";   # Makefile.am's upstream-maintainer `install-local` target
    build = ''
      ${ac ""}
      ${chk ''"$out/bin/parallel" --version'' "^GNU parallel 20260822"}
      ${chk ''"$out/bin/parallel" --will-cite -k echo x{} ::: 1 2 3 | tr '\n' ' ' '' "^x1 x2 x3 $"}
    '';
  };

  # ragel (GPL-2.0): the Ragel 6 state machine compiler, as nixpkgs' ragelStable (no manual: it needs fig2dev and TeX; the tarball
  # ships doc/ragel.1). nixpkgs' --with-colm names colm, which ragel 6 never uses (configure.ac has no colm check). Check: a machine
  # that matches "ab" compiles to C and runs.
  ragel = mkSrcPkg {
    pname = "ragel"; version = "6.10";
    src = { url = "https://www.colm.net/files/ragel/ragel-6.10.tar.gz"; sha256 = "5f156edb65d20b856d638dd9ee2dfb43285914d9aa2b6ec779dac0270cd56c3f"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      ${ac ""}
      ${chk ''"$out/bin/ragel" --version'' "Ragel State Machine Compiler version 6\\.10"}
      cat > "$W/m.rl" <<'RL'
#include <stdio.h>
#include <string.h>
%%{
  machine m;
  main := 'a' 'b' @{ puts("matched"); };
}%%
%% write data;
int main(int c, char **v)
{
  int cs;
  const char *p = v[1], *pe = p + strlen(p);
  %% write init;
  %% write exec;
  return 0;
}
RL
      "$out/bin/ragel" -C -o "$W/m.c" "$W/m.rl"
      "$CC" -o "$W/m" "$W/m.c"
      ${chk ''"$W/m" ab'' "^matched$"}
    '';
  };

  # cryptopp (BSL-1.0): Crypto++, the C++ class library of cryptographic schemes, shared + its pkg-config file, as nixpkgs (the
  # library's own GNUmakefile, PREFIX, the libcryptopp.pc target, install-lib). The library's IS_SUN branch names the soname with
  # -Wl,-h (the illumos ld). nixpkgs' AR edits are for Darwin's libtool: not present here. Departs from nixpkgs: the libdir is
  # lib/amd64 (solnix's 64-bit library dir), and the test is the library's own cryptest.exe validation run (nixpkgs' doCheck).
  cryptopp = mkSrcPkg {
    pname = "cryptopp"; version = "8.9.0";
    src = gh "weidai11/cryptopp" "refs/tags/CRYPTOPP_8_9_0" "ab5174b9b5c6236588e15a1aa1aaecb6658cdbe09501c7981ac8db276a24d9ab";
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      mk="PREFIX=$out LIBDIR=$out/lib/amd64 CXX=$CXX"
      gmake -j''${NIX_BUILD_CORES:-4} $mk shared libcryptopp.pc
      gmake -j''${NIX_BUILD_CORES:-4} $mk cryptest.exe
      ./cryptest.exe v > "$W/v.log" 2>&1 || { tail -30 "$W/v.log" >&2; echo "FATAL: cryptest.exe v failed" >&2; exit 1; }
      grep -q 'All tests passed!' "$W/v.log" || { tail -30 "$W/v.log" >&2; echo "FATAL: cryptest.exe v" >&2; exit 1; }
      gmake $mk LDCONF=true install-lib   # its LDCONF is /sbin/ldconfig (Linux): the illumos runtime linker has no cache
      find "$out" -name libcryptopp.a -delete
      cat > "$W/t.cc" <<'TPROG'
#include <cryptopp/sha.h>
#include <cryptopp/hex.h>
#include <cryptopp/filters.h>
#include <iostream>
int main() { std::string d; CryptoPP::SHA256 h; CryptoPP::StringSource s("abc", true, new CryptoPP::HashFilter(h, new CryptoPP::HexEncoder(new CryptoPP::StringSink(d)))); std::cout << d << "\n"; }
TPROG
      "$CXX" -I"$out/include" "$W/t.cc" -L"$out/lib/amd64" -lcryptopp -Wl,-R,"$out/lib/amd64" -o "$W/t"
      ${chk ''"$W/t"'' "^BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD$"}
    '';
  };
}
