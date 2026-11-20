# sparcv9/sv5-pkgs.nix -- the SV5 batch (sv9s): the queue's next sparcv9 jobs, mostly the maintainer's CLI set (tmux, tree,
# which, file, rsync, nano, bash, zip/unzip, ...), at the queue's versions, on the store-only stdenv as SV3/SV4 (./stdenv.nix's
# mkSrcPkg). Sources, patches and hashes are the served x86 rows' for the same (pname, version); each recipe is x86's (file named
# per recipe) without the world and the x86-only flags. Inputs are only what sparcv9 serves (SV3, SV4, zlib), so nothing here
# links a library the libc slice lacks: the configure probes that would find libgen/libsec/libkstat/libxnet/libsendfile in the
# gate are pinned off (stdenv.nix's noAcl/noGen note), and mk-src-pkg's closure gate fails any build that still NEEDs one.
{ mkSrcPkg, zlib, seed, sv3, sv4 }:
let
  inherit (sv3) bzip2 ncurses readline pkgconf flex;
  inherit (sv4) xorgproto;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  np = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}" sha256;
  pc = "PKG_CONFIG=${pkgconf}/bin/pkgconf";
  noGen = "ac_cv_search_eaccess=no";
  # the gate's <sys/signal.h> declares sa_handler K&R-style (sv3-pkgs.nix's note): C17, not a configure's C23
  noC23 = "ac_cv_prog_cc_c23=no";
  # the store-only PATH plus <tools> (a recipe's nativeTools replaces the default coreutils + findutils)
  withTools = tools: [ seed.coreutils seed.findutils ] ++ tools;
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
  dropDocs = ''find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true'';
  # cli/default.nix's scrub: the build dir's compiler names and the gate's and gcc's store hashes out of every non-ELF file (libtool
  # records its search paths), so the out does not reference the build-time gate and compiler. The hash is the store component's:
  # sparcv9's $gate is <store path>/proto (./gate.nix), whose basename is not the hash.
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
  # cli/c-qalias.nix's gnu: base-src.nix gnuTool's text (gnulib's getlocalename_l const fix, no NLS, no info)
  gnu = { pname, version, url, sha256, flags ? "", deps ? [ ], nativeTools ? null, pre ? "", post ? "" }: mkSrcPkg {
    inherit pname version deps nativeTools; src = { inherit url sha256; };
    build = ''
      for f in $(find . \( -name 'localename*.[ch]' -o -name 'getlocalename_l*.[ch]' -o -name 'setlocale_null*.c' \)); do
        sed -i 's/extern char \* *getlocalename_l/extern const char *getlocalename_l/;s/^char \* *getlocalename_l/const char *getlocalename_l/' "$f"
      done
      ${pre}
      FORCE_UNSAFE_CONFIGURE=1 MAKEINFO=true ./configure --prefix="$out" --disable-nls ${flags}
      gmake -j2 MAKEINFO=true
      gmake install MAKEINFO=true
      ${dropDocs}
      ${post}
    '';
  };
in rec {
  # tier 1: libc and gcc only
  # cli/c-recipes3.nix's which
  which = mkSrcPkg {
    pname = "which"; version = "2.25";
    src = { url = "https://mirrors.kernel.org/gnu/which/which-2.25.tar.gz";
            sha256 = "1cb83e4f702e60b8211ab5ec4c2afbab1b1dec80209456a7d2faf7584ed225ea"; };
    build = ''
      # its getopt.h declares `extern int getopt();`: the K&R meaning, gnu89, as the source was written for
      ./configure --prefix="$out" CFLAGS="-O2 -std=gnu89" ${noGen}
      gmake -j2; gmake install
      find "$out/share/info" -delete 2>/dev/null || true
      ${chk ''PATH="$out/bin" "$out/bin/which" which'' "^/nix/store/[a-z0-9]{32}-which-2\\.25/bin/which$"}
    '';
  };
  # base-src.nix's tree
  tree = mkSrcPkg {
    pname = "tree"; version = "2.1.3";
    src = { url = "https://gitlab.com/OldManProgrammer/unix-tree/-/archive/2.1.3/unix-tree-2.1.3.tar.gz";
            sha256 = "f554a1b62233b96fa8eaa2d85e91bc62cad80ee441fd591380f16cdfbe3e8868"; };
    build = ''
      for f in *.c *.h; do [ -f "$f" ] && sed -i 's/struct comment/struct tree_comment/g' "$f"; done
      gmake -j2 CC="$CC" CFLAGS="-D__EXTENSIONS__ -O2" MANDIR="$out/share/man" PREFIX="$out"
      gmake install PREFIX="$out" MANDIR="$out/share/man"
      mkdir -p "$W/t/a"; : > "$W/t/a/f"
      ${chk ''"$out/bin/tree" --noreport "$W/t" | tail -1'' "f$"}
      [ -f "$out/share/man/man1/tree.1" ] || { echo "FATAL: tree ships no man page" >&2; exit 1; }
    '';
  };
  # nix-src.nix's zstd (library only, as the x86 row)
  zstd = mkSrcPkg {
    pname = "zstd"; version = "1.5.6";
    src = { url = "https://github.com/facebook/zstd/releases/download/v1.5.6/zstd-1.5.6.tar.gz";
            sha256 = "8c29e06cf42aacc1eafc4077ae2ec6c6fcb96a626157e0593d5e82a34fd403c1"; };
    build = ''
      gmake -C lib -j2 CC="$CC" PREFIX="$out" LIBDIR="$out/lib/amd64" libzstd libzstd.pc
      gmake -C lib CC="$CC" PREFIX="$out" LIBDIR="$out/lib/amd64" INSTALL=install install-shared install-includes install-pc
      ${tprog ''#include <zstd.h>
#include <stdio.h>
#include <string.h>
int main(void){ const char s[] = "solnix solnix solnix solnix solnix solnix"; char c[256], d[256];
size_t n = ZSTD_compress(c, sizeof c, s, sizeof s, 3); size_t m = ZSTD_decompress(d, sizeof d, c, n);
printf("ok %d\n", m == sizeof s && !memcmp(s, d, m)); return 0; }'' "-lzstd"}
      ${chk ''"$W/t"'' "^ok 1$"}
    '';
  };
  # cli/c-dd1.nix's m4
  m4 = mkSrcPkg {
    pname = "m4"; version = "1.4.21";
    src = { url = "https://ftpmirror.gnu.org/gnu/m4/m4-1.4.21.tar.xz";
            sha256 = "f25c6ab51548a73a75558742fb031e0625d6485fe5f9155949d6486a2408ab66"; };
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --disable-nls --disable-gcc-warnings ${noGen} ${noC23}
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      rm -rf "$out/share/info"
      ${chk ''"$out/bin/m4" --version'' "^m4 \\(GNU M4\\) 1\\.4\\.21"}
      ${chk ''echo "m4_define(x,42)x" | "$out/bin/m4" -P'' "^42$"}
    '';
  };
  # base-src.nix's bash (its SYS_BASHRC defines and the pinned PIPESIZE)
  bash = mkSrcPkg {
    pname = "bash"; version = "5.2.37";
    src = { url = "https://ftp.gnu.org/gnu/bash/bash-5.2.37.tar.gz";
            sha256 = "9599b22ecd1d5787ad7d3b7bf0c59f312b3396d1e281175dd1f8a4014da621ff"; };
    deps = [ ncurses ];
    build = ''
      sed -i -e 's@^/\* #define SYS_BASHRC .*@#define SYS_BASHRC "/etc/bashrc"@' \
        -e 's@^/\* #define SYS_BASH_LOGOUT .*@#define SYS_BASH_LOGOUT "/etc/bash_logout"@' \
        -e 's@^/\* #define NON_INTERACTIVE_LOGIN_SHELLS \*/@#define NON_INTERACTIVE_LOGIN_SHELLS@' \
        -e 's@^/\* #define SSH_SOURCE_BASHRC \*/@#define SSH_SOURCE_BASHRC@' config-top.h
      [ "$(grep -cE '^#define (SYS_BASHRC "/etc/bashrc"|SYS_BASH_LOGOUT "/etc/bash_logout"|NON_INTERACTIVE_LOGIN_SHELLS|SSH_SOURCE_BASHRC)$' config-top.h)" = 4 ] \
        || { echo "FATAL: bash config-top.h defines not set" >&2; exit 1; }
      # termcap from SV3's ncurses: the libc slice has no libtermcap/libcurses, and bash's bundled lib/termcap does not compile on
      # gcc 14 (write and bcopy undeclared, measured)
      CFLAGS="-O2 -Wno-error=incompatible-pointer-types" \
      ./configure --prefix="$out" --without-bash-malloc --disable-nls ${noGen} bash_cv_termcap_lib=libncurses
      printf '#!/bin/sh\necho "#define PIPESIZE 5120"\n' > builtins/psize.sh
      gmake -j2
      grep -qx '#define PIPESIZE 5120' builtins/pipesize.h || { echo "FATAL: bash PIPESIZE not pinned" >&2; exit 1; }
      gmake install
      gstrings -a "$out/bin/bash" | grep -qx /etc/bashrc || { echo "FATAL: bash built without SYS_BASHRC" >&2; exit 1; }   # binutils' strings
      ${chk ''"$out/bin/bash" -c 'a=(x y z); echo "''${#a[@]} $((6*7))"' '' "^3 42$"}
    '';
  };
  # cli/c-recipes2.nix's cpio (bzip2 on PATH: GNU tar unpacks .tar.bz2 through it)
  cpio = mkSrcPkg {
    pname = "cpio"; version = "2.15";
    src = { url = "https://mirrors.kernel.org/gnu/cpio/cpio-2.15.tar.bz2";
            sha256 = "937610b97c329a1ec9268553fb780037bcfff0dcffe9725ebc4fd9c1aa9075db"; };
    nativeTools = withTools [ bzip2 ];
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --disable-nls --disable-rmt ${noGen}
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/cpio" --version'' "^cpio \\(GNU cpio\\) 2\\.15"}
      mkdir -p "$W/c/d"; echo cpio-ok > "$W/c/d/f"; ( cd "$W/c" && echo d/f | "$out/bin/cpio" -o -H newc > "$W/a.cpio" )
      ${chk ''mkdir -p "$W/x" && cd "$W/x" && "$out/bin/cpio" -id < "$W/a.cpio" 2>/dev/null && cat d/f'' "^cpio-ok$"}
    '';
  };
  # packages.nix's libevent 2.1.12 (base-src.nix's flags); libsendfile is the gate's, not the libc slice's
  libevent = mkSrcPkg {
    pname = "libevent"; version = "2.1.12";
    src = { url = "https://github.com/libevent/libevent/releases/download/release-2.1.12-stable/libevent-2.1.12-stable.tar.gz";
            sha256 = "92e6de1be9ec176428fd2367677e61ceffc2ee1cb119035037a27d346b0403bb"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-samples \
        --disable-openssl --disable-libevent-regress --disable-debug-mode ac_cv_search_sendfile=no
      gmake -j2; gmake install
      ${tprog ''#include <event2/event.h>
#include <stdio.h>
int main(void){ struct event_base *b = event_base_new(); if (!b) return 1; printf("ok %s\n", event_base_get_method(b)); event_base_free(b); return 0; }'' "-levent"}
      ${chk ''"$W/t"'' "^ok (devpoll|evport|poll|select)$"}
    '';
  };
  # cli/c-qnew6.nix's ncompress (nixpkgs' three gcc 15 commits, their Changes hunks excluded)
  ncompress = mkSrcPkg {
    pname = "ncompress"; version = "5.0";
    src = { url = "https://codeload.github.com/vapier/ncompress/tar.gz/v5.0";
            sha256 = "96ec931d06ab827fccad377839bfb91955274568392ddecf809e443443aead46"; };
    build = ''
      for p in ${fetch "https://github.com/vapier/ncompress/commit/af7d29d87ddf8b2002dad41152efa94e9c825b35.patch" "087a77380674c7ebd068c00db35e67ae3ce834af7f9d5af25b09b72f46c02c0f"} \
               ${fetch "https://github.com/vapier/ncompress/commit/aa359df10ec29a56c12f6e5c2bcec8d8ecfa2740.patch" "16992ccd0237e825b6773e275f14d0c91509b1735333cff19c9d12ac4b119395"} \
               ${fetch "https://github.com/vapier/ncompress/pull/40/commits/90810a7f11bf157b479c23c0fe6cee0bebec15c6.patch" "3c80128b45176e437868765de26dcf9bf0e12d5141bcb29da8835e1c635a0927"}; do
        awk '/^diff --git /{ keep = ($3 != "a/Changes") } keep' "$p" | patch -p1
      done
      gmake -j2 PREFIX="$out" CC="$CC"
      gmake install_core PREFIX="$out" CC="$CC"
      mv "$out/bin/uncompress" "$out/bin/uncompress-ncompress"
      head -c 20000 "$out/bin/compress" > "$W/x"; "$out/bin/compress" -c "$W/x" > "$W/x.Z"
      ${chk ''od -An -tx1 -N2 "$W/x.Z"'' "1f 9d"}
      "$out/bin/compress" -d -c "$W/x.Z" | cmp -s - "$W/x" || { echo "FATAL: ncompress round trip" >&2; exit 1; }
    '';
  };
  # cli/c-recipes4.nix's libargon2 (no OPTTARGET: sparc has no -march, so its Makefile takes the portable ref.c)
  libargon2 = mkSrcPkg {
    pname = "libargon2"; version = "20190702";
    src = { url = "https://codeload.github.com/P-H-C/phc-winner-argon2/tar.gz/refs/tags/20190702";
            sha256 = "daf972a89577f8772602bf2eb38b6a3dd3d922bf5724d45e7f9589b5e830442c"; };
    build = ''
      patch -p1 < ${fetch "https://github.com/P-H-C/phc-winner-argon2/commit/cd1c1d8d204e4ec4557e358013567c097cb70562.patch" "b8ea6b730ae8f192d7c9160e1f5612d9844188fbf70807752cd73b70366e4222"}
      F=(CC="$CC" AR=ar PREFIX="$out" ARGON2_VERSION=20190702 LIBRARY_REL=lib/amd64 PKGCONFIG_REL=lib/amd64 OPTTARGET=none
         LIB_EXT=so.1 LINKED_LIB_EXT=so "LIB_CFLAGS=-shared -fPIC -fvisibility=hidden -DA2_VISCTL=1" "SO_LDFLAGS=-Wl,-soname,libargon2.so.1")
      gmake -j2 "''${F[@]}"; gmake "''${F[@]}" install
      ${chk ''printf password | "$out/bin/argon2" somesalt -t 2 -m 16 -p 4 -l 24'' "^Hash:[[:space:]]+45d7ac72e76f242b20b77b9bf9bf9d5915894e669a24e6c6$"}
    '';
  };
  # cli/c-dd1.nix's nyancat
  nyancat = mkSrcPkg {
    pname = "nyancat"; version = "1.5.2";
    src = { url = "https://codeload.github.com/klange/nyancat/tar.gz/refs/tags/1.5.2";
            sha256 = "88cdcaa9c7134503dd0364a97fa860da3381a09cb555c3aae9918360827c2032"; };
    build = ''
      [ "$(grep -cF -- 'install src/nyancat /usr/bin/''${package}' Makefile)" = 1 ] || { echo "FATAL: nyancat Makefile anchor" >&2; exit 1; }
      sed -i -e "s@/usr/bin@$out/bin@g" -e "s@/usr/share@$out/share@g" Makefile
      mkdir -p "$out/bin" "$out/share/man/man1"
      gmake -j2 CPPFLAGS=-D__EXTENSIONS__; gmake install
      ${chk ''TERM=xterm "$out/bin/nyancat" -n -f 2 -W 40 -H 20 | wc -c'' "^ *[0-9]{4,}$"}
    '';
  };
  # cli/c-recipes4.nix's xtrans (and nixpkgs' socket-reopen fix)
  xtrans = mkSrcPkg {
    pname = "xtrans"; version = "1.6.0";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/xtrans-1.6.0.tar.xz";
            sha256 = "faafea166bf2451a173d9d593352940ec6404145c5d1da5c213423ce4d359e92"; };
    build = ''
      patch -p1 < ${fetch "https://gitlab.freedesktop.org/xorg/lib/libxtrans/-/commit/79f6b0bfe2170496e8c37626043d009f4cd3f1e1.patch" "a9f79d1edde220924d14be197826f719b4d4588a9229fd462ec12a62a8de59ca"}
      ./configure --prefix="$out" --disable-docs --without-xmlto --without-fop --without-xsltproc ${pc}
      gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      ${chk ''ls "$out/include/X11/Xtrans/Xtranssock.c" "$out/share/pkgconfig/xtrans.pc"'' "xtrans\\.pc$"}
    '';
  };
  # cli/c-recipes4.nix's font-util
  font-util = mkSrcPkg {
    pname = "font-util"; version = "1.4.2";
    src = { url = "https://xorg.freedesktop.org/releases/individual/font/font-util-1.4.2.tar.xz";
            sha256 = "02e4f8afdcf03cc8372ca9c37aa104b1e36b47722dbc79531be08f0a4c622999"; };
    build = ''
      ./configure --prefix="$out" ${pc}
      gmake -j2; gmake install
      ${chk ''ls "$out/share/fonts/X11/util/map-ISO8859-1" "$out/lib/pkgconfig/fontutil.pc" && "$out/bin/bdftruncate" -h 2>&1'' "Usage: bdftruncate"}
    '';
  };
  # cli/c-recipes4.nix's yasm (an x86 assembler; it builds and runs on any host)
  yasm = mkSrcPkg {
    pname = "yasm"; version = "1.3.0";
    src = { url = "https://www.tortall.net/projects/yasm/releases/yasm-1.3.0.tar.gz";
            sha256 = "3dce6601b495f5b3d45b59f7d2492a340ee7e84b5beca17e48f862502bd5603f"; };
    build = ''
      patch -p1 < ${np "by-name/ya/yasm/gcc-15.patch" "c0d34f6aa9706b78bf734a19b6ea344c232f636e28980398e3ab13227881b923"}
      ./configure --prefix="$out" --disable-python --disable-python-bindings
      gmake -j2; gmake install
      printf 'bits 64\nmov eax, 42\nret\n' > "$W/t.asm"
      ${chk ''"$out/bin/yasm" -f elf64 -o "$W/t.o" "$W/t.asm" && od -An -tx1 -N4 "$W/t.o"'' "7f 45 4c 46"}
    '';
  };
  # cli/c-qnew7.nix's vo-aacenc (its ADTS frame check through the codec API)
  vo-aacenc = mkSrcPkg {
    pname = "vo-aacenc"; version = "0.1.3";
    src = { url = "https://downloads.sourceforge.net/opencore-amr/fdk-aac/vo-aacenc-0.1.3.tar.gz";
            sha256 = "e51a7477a359f18df7c4f82d195dab4e14e7414cbd48cf79cc195fc446850f36"; };
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j2; gmake install
      ${tprog ''#include <vo-aacenc/voAAC.h>
#include <vo-aacenc/cmnMemory.h>
#include <math.h>
#include <stdio.h>
int main(void){ VO_AUDIO_CODECAPI api = { 0 }; VO_HANDLE h = 0; VO_MEM_OPERATOR mo = { 0 }; VO_CODEC_INIT_USERDATA ud = { 0 }; AACENC_PARAM p = { 44100, 64000, 1, 1 };
voGetAACEncAPI(&api); mo.Alloc = cmnMemAlloc; mo.Copy = cmnMemCopy; mo.Free = cmnMemFree; mo.Set = cmnMemSet; mo.Check = cmnMemCheck;
ud.memflag = VO_IMF_USERMEMOPERATOR; ud.memData = &mo; if (api.Init(&h, VO_AUDIO_CodingAAC, &ud) || api.SetParam(h, VO_PID_AAC_ENCPARAM, &p)) return 1;
short in[1024]; unsigned char out[2048]; int frames = 0, adts = 1;
for (int k = 0; k < 43; k++) { for (int i = 0; i < 1024; i++) in[i] = (short)(8000 * sin(2 * M_PI * 440 * (k * 1024 + i) / 44100.0));
  VO_CODECBUFFER ib = { (VO_PBYTE)in, sizeof in, 0 }, ob = { out, sizeof out, 0 }; VO_AUDIO_OUTPUTINFO oi = { { 0 } };
  api.SetInputData(h, &ib); if (api.GetOutputData(h, &ob, &oi) == VO_ERR_NONE && ob.Length > 7) { frames++; adts &= out[0] == 0xff && (out[1] & 0xf0) == 0xf0; } }
api.Uninit(h); printf("ok %d %d\n", frames > 30, adts); return 0; }'' "-lvo-aacenc -lm"}
      ${chk ''"$W/t"'' "^ok 1 1$"}
    '';
  };
  # cli/c-recipes4.nix's libmpg123 (its sweep.mp3 decoded through the library)
  libmpg123 = mkSrcPkg {
    pname = "libmpg123"; version = "1.33.7";
    src = { url = "https://downloads.sourceforge.net/mpg123/mpg123-1.33.7.tar.bz2";
            sha256 = "31d0e35a4ca567ec9b5ebda6c3062bb4435d6d3eacd6ef0d95cadd7854dc03ee"; };
    nativeTools = withTools [ bzip2 ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static CPPFLAGS=-D__EXTENSIONS__
      gmake -j2; gmake install
      ${tprog ''#include <mpg123.h>
#include <stdio.h>
int main(int c, char **v){ (void)c; int err = 0, ch, enc; long rate; unsigned char b[8192]; size_t d = 0, tot = 0; mpg123_handle *m = mpg123_new(NULL, &err);
if (!m || mpg123_open(m, v[1]) != MPG123_OK || mpg123_getformat(m, &rate, &ch, &enc) != MPG123_OK) return 1;
int rc; while ((rc = mpg123_read(m, b, sizeof b, &d)) == MPG123_OK || rc == MPG123_NEW_FORMAT) tot += d; tot += d; printf("ok %ld %d %d\n", rate, ch, tot > 10000); mpg123_close(m); mpg123_delete(m); return 0; }'' "-lmpg123"}
      ${chk ''"$W/t" src/tests/sweep.mp3'' "^ok 44100 2 1$"}
      ${chk ''"$out/bin/mpg123" --version'' "^mpg123 1\\.33\\.7"}
    '';
  };
  # cli/c-qalias.nix's gnumake42 (nixpkgs' four patches; getloadavg is libc's, not libkstat's)
  gnumake42 = gnu {
    pname = "gnumake42"; version = "4.2.1";
    url = "https://mirrors.kernel.org/gnu/make/make-4.2.1.tar.bz2";
    sha256 = "d6e262bf3601b42d2b1e4ef8310029e1dcf20083c5446b4b7aa67081fdffc589";
    nativeTools = withTools [ bzip2 ];
    flags = "--without-guile ac_cv_lib_kstat_kstat_open=no";
    pre = let p = f: sha256: np "by-name/gn/gnumake42/${f}" sha256; in ''
      for p in ${p "impure-dirs.patch" "47e2b15f79a9d5b4fa54661e3e18ff24cfbb112f6061684fbb770541b66c5728"} \
               ${p "pselect.patch" "7189638e363a3cdb15998f571e83bb9905ee40373cef5ca92311f35953c8a658"} \
               ${p "glibc-2.27-glob.patch" "75926607612bd83ca2a127064338f98230194f38df6bc65650bfe5467c90365b"} \
               ${p "glibc-2.33-glob.patch" "36196e8dcde5442789607161f33dd17ac4638545dd768e8abd9b4ef232785e2e"}; do patch -p0 < "$p"; done
      grep -qx '#ifndef HAVE_GETLOADAVG' job.c || { echo "FATAL: gnumake42 getloadavg anchor" >&2; exit 1; }
      sed -i 's|^#ifndef HAVE_GETLOADAVG$|#include <sys/loadavg.h>\n&|' job.c
    '';
    post = ''
      ${chk ''"$out/bin/make" --version'' "^GNU Make 4\\.2\\.1$"}
      printf 'all:\n\t@echo made-$(MAKE_VERSION)\n' > "$W/Makefile"
      ${chk ''"$out/bin/make" -C "$W" -s'' "^made-4\\.2\\.1$"}
    '';
  };

  # tier 2: on SV3/SV4 or tier 1
  # cli/c-base.nix's file (zlib only); the target's ELF is big-endian
  file = mkSrcPkg {
    pname = "file"; version = "5.46";
    src = { url = "https://astron.com/pub/file/file-5.46.tar.gz";
            sha256 = "c9cc77c7c560c543135edc555af609d5619dbef011997e988ce40a3d75d86088"; };
    deps = [ zlib ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-zlib \
        --disable-bzlib --disable-xzlib --disable-zstdlib --disable-lzlib --disable-libseccomp
      gmake -j2; gmake install
      ${chk ''"$out/bin/file" --version'' "^file-5.46"}
      ${chk ''"$out/bin/file" "$out/bin/file"'' "ELF 64-bit MSB"}
      [ -f "$out/share/man/man1/file.1" ] || { echo "FATAL: no file.1" >&2; exit 1; }
    '';
  };
  # base-src.nix's rsync (the bundled popt and zlib, no optional hash/compression libraries), with no ACL/xattr support: its
  # configure still looks for aclsort in -lsec and links it when found (measured: the closure gate failed on libsec), so that
  # probe is answered no
  rsync = mkSrcPkg {
    pname = "rsync"; version = "3.4.1";
    src = { url = "https://download.samba.org/pub/rsync/src/rsync-3.4.1.tar.gz";
            sha256 = "2924bcb3a1ed8b551fc101f740b9f0fe0a202b115027647cf69850d65fd88c52"; };
    build = ''
      ./configure --prefix="$out" --with-included-popt --with-included-zlib --disable-openssl \
        --disable-xxhash --disable-zstd --disable-lz4 --disable-md2man --disable-debug --disable-acl-support --disable-xattr-support \
        ac_cv_lib_sec_aclsort=no
      gmake -j2; gmake install
      ${chk ''"$out/bin/rsync" --version'' "^rsync  *version 3\\.4\\.1"}
      mkdir -p "$W/a/d"; echo rsync-ok > "$W/a/d/f"
      ${chk ''"$out/bin/rsync" -a "$W/a/" "$W/b/" && cat "$W/b/d/f"'' "^rsync-ok$"}
    '';
  };
  # cli/c-recipes4.nix's zip (nixpkgs' eleven patches). The archive check is zipnote's: zip -T runs unzip, built after it.
  zip = let
    n = "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/by-name/zi/zip";
    ge = "https://gitweb.gentoo.org/repo/gentoo.git/plain/app-arch/zip/files"; gi = "id=d37d095fc7a2a9e4a8e904a7bf0f597fe99df85a";
    db = "https://sources.debian.org/data/main/z/zip/3.0-16/debian/patches";
    ps = [
      (fetch "${n}/fix-implicit-declarations.patch" "928a717cacc9fb89c7a9bf0bf6ebea12745c96e518555cfd5a9797f66b558e22")
      (fetch "${n}/fix-time.h-not-included.patch" "50dddb4a82b887f291540eaa1ac7a141fce2a2f169b9db2a7faf700787d93e8b")
      (fetch "${db}/fix-build-with-gcc-14.patch" "336049111eca935abea8a5e19078e48f1f6734b0f209af15545455f9fb5fee32")
      (fetch "${ge}/zip-3.0-pic.patch?${gi}" "afca923887828f6ccdcb98bcb1130f138d014614ca49c2a2526bd0fdc91dda6e")
      (fetch "${ge}/zip-3.0-no-crypt.patch?${gi}" "32d263c492dbc2b37b71d0aa80e566283422e8e6493d91f8aa12946d6d587a4a")
      (fetch "${ge}/zip-3.0-format-security.patch?${gi}" "62618a8af67488508598f8d562e3aff43f18d311b642758ea5ab3c80c8284373")
      (fetch "${ge}/zip-3.0-exec-stack.patch?${gi}" "5e46b247107c71f34e00c93d27d9f5cf0812d1c8ffc171fc71addee715308ff5")
      (fetch "${ge}/zip-3.0-build.patch?${gi}" "a66386c3a48019d8063a48c3610a28862412926f04a3b8f44662c6a87bb250f5")
      (fetch "${ge}/zip-3.0-zipnote-freeze.patch?${gi}" "c4eac1c60d8c71dd5242999255a30beda3925b628ff17a658bf1bfb2ef11cd3e")
      (fetch "${db}/buffer-overflow-cve-2018-13410.patch" "39461c3ffd5fbd2a377779855c9e3e87e30e0db235e41256c6547a752da1f388")
      (fetch "${db}/fix-command-injection.patch" "0905dd62604a4db8d7d9fb2bc228f355e90635fbc32208c21ed72bde1541bdc4")
    ];
  in mkSrcPkg {
    pname = "zip"; version = "3.0";
    src = { url = "https://downloads.sourceforge.net/infozip/zip30.tar.gz";
            sha256 = "f0e8bb1f9b7eb0b01285495a2699df3a4b766784c1765a8f1aeedf63c0806369"; };
    build = ''
      for p in ${builtins.concatStringsSep " " ps}; do patch -p1 < "$p"; done
      sed -i 's/^CC = cc$//' unix/Makefile; sed -i 's/O3/O2/' unix/configure
      # its `flags` rule runs `sh unix/configure` by name; the store-only PATH has no sh: /bin/sh
      grep -q '^	sh unix/configure ' unix/Makefile || { echo "FATAL: zip unix/Makefile sh anchor" >&2; exit 1; }
      sed -i 's@^	sh unix/configure @	/bin/sh unix/configure @' unix/Makefile
      gmake -f unix/Makefile generic CC="$CC"
      gmake -f unix/Makefile install prefix="$out" BINDIR="$out/bin" MANDIR="$out/share/man/man1" INSTALL=cp
      printf 'solnix solnix solnix solnix\n' > "$W/a.txt"
      ${chk ''cd "$W" && "$out/bin/zip" -9 t.zip a.txt && "$out/bin/zipnote" t.zip'' "^@ a\\.txt$"}
      ${chk ''"$out/bin/zip" -v'' "This is Zip 3\\.0"}
    '';
  };
  # cli/c-recipes4.nix's unzip (nixpkgs' patch set, bzip2 from the store library). The check archive is zip's (no python here).
  unzip = let
    n = f: sha256: np "by-name/un/unzip/${f}" sha256;
    patches = [
      (n "CVE-2014-8139.diff" "29c88d94e0dbd829b2712ac038e5af97a15dcb2e3cd62de0a3b43173e0a5d115")
      (n "CVE-2014-8140.diff" "0b3573a4c633c84c7ca4030c7110b6f2a4bcf94891a9928459d04974e0485c4f")
      (n "CVE-2014-8141.diff" "af0235ac2fe308540068eb7747ab2afc7cc42e75108738c398999dfc0d949b6a")
      (n "CVE-2014-9636.diff" "332fd1ff79cac03d1cf93ea80538e6478242ed29e8b35010719a473385123d8d")
      (n "CVE-2015-7696.diff" "fc6d36383ba9ca35e888912e5f8fd5178ae7e987c78a25816c2c0b60c3b377ba")
      (n "CVE-2015-7697.diff" "949c05868c47e737f0acd3904287631b5876c0500fa82a4abc334c646356b3f5")
      (n "CVE-2014-9913.patch" "1872ffdd4d82edd7b1e62c469642bf16a1ca12dd26d41bd3f0b44f0f7602eb63")
      (n "CVE-2016-9844.patch" "60840ea8f5d11a276972fb5b43652cdd49a9ed93b2cc0586ad309bf52104b012")
      (n "CVE-2018-18384.patch" "bacf33a0ef6352e44c33ac5aed6a40f9a6b41aeeae34f119a90dd8bf99b83621")
      (n "dont-hardcode-cc.patch" "bc4263b56133aef83f041a04b3dbe14b16c15c9f625b467cf89cf0efe31ba27b")
      (fetch "https://sources.debian.org/data/main/u/unzip/6.0-31/debian/patches/cve-2018-1000035-unzip-buffer-overflow.patch" "4eabc3faeddd56ebc3d5053486b61f8758d840902725fd555d3472cffb094437")
      (fetch "https://github.com/madler/unzip/commit/41beb477c5744bc396fa1162ee0c14218ec12213.patch" "24582ff3dcd926d1a46caf8506f76999d2525dd66e36f50b25dca50799695f12")
      (fetch "https://github.com/madler/unzip/commit/47b3ceae397d21bf822bc2ac73052a4b1daf8e1c.patch" "6268e9c9565f731fdbd631adbd82ee72ba82de65fceb28c09499ffed25e3c247")
      (fetch "https://github.com/madler/unzip/commit/6d351831be705cc26d897db44f878a978f4138fc.patch" "ee9e26018190a515572b66a26118916843aa1002131a86b5c52769dc663b7acb")
      (n "06-initialize-the-symlink-flag.patch" "f2878c1caac445dbe884821a8e83b56b69e757cf98500ecc721ccab79b6c00c0")
      (n "28-cve-2022-0529-and-cve-2022-0530.patch" "a27efd8c4950fb3d942d602ad7846996e02aafd77a8ad1e26700e42ae6c1cd37")
      (n "implicit-declarations-fix.patch" "928a717cacc9fb89c7a9bf0bf6ebea12745c96e518555cfd5a9797f66b558e22")
      (n "CVE-2021-4217.patch" "60a1388d535296b1cb6eccd7358611b4042cd25cb802ca1d133ead69d30856a1")
      (fetch "https://sources.debian.org/data/main/u/unzip/6.0-31/debian/patches/cve-2019-13232-fix-bug-in-uzbunzip2.patch" "c25fdc17e946e091ec801ad69a56e25c0b73b38c606da95bc602b7d48a46ac3f")
    ];
  in mkSrcPkg {
    pname = "unzip"; version = "6.0";
    src = { url = "https://downloads.sourceforge.net/infozip/unzip60.tar.gz";
            sha256 = "036d96991646d0449ed0aa952e4fbe21b476ce994abc276e49d30e686708bd37"; };
    deps = [ bzip2 ]; nativeTools = withTools [ zip ];
    build = ''
      for p in ${toString patches}; do patch -p1 -F3 < "$p"; done
      [ "$(grep -c '^\[ -f /[a-z/]*cpp \] && CPP=' unix/configure)" = 4 ] || { echo "FATAL: unzip cpp probe anchor" >&2; exit 1; }
      sed -i '/^\[ -f \/[a-z\/]*cpp \] && CPP=/d' unix/configure
      grep -qx 'echo "int main(){ char k; memset(&k,0,0); return 0; }" > conftest.c' unix/configure || { echo "FATAL: unzip memset probe anchor" >&2; exit 1; }
      grep -q '^#  if (!defined(GOT_UTIMBUF) && (defined(__hpux) || defined(__SUNPRO_C)))$' unix/unxcfg.h || { echo "FATAL: unzip utime.h anchor" >&2; exit 1; }
      sed -i 's/^#  if (!defined(GOT_UTIMBUF) \&\& (defined(__hpux) || defined(__SUNPRO_C)))$/#  if (!defined(GOT_UTIMBUF) \&\& (defined(__hpux) || defined(__SUNPRO_C) || defined(__sun)))/' unix/unxcfg.h
      sed -i 's|^echo "int main(){ char k; memset(&k,0,0); return 0; }" > conftest.c$|echo "#include <string.h>\nint main(){ char k; memset(\&k,0,0); return 0; }" > conftest.c|' unix/configure
      # its `flags` rule runs `sh unix/configure` by name; the store-only PATH has no sh: /bin/sh
      grep -q '^	sh unix/configure ' unix/Makefile || { echo "FATAL: unzip unix/Makefile sh anchor" >&2; exit 1; }
      sed -i 's@^	sh unix/configure @	/bin/sh unix/configure @' unix/Makefile
      gmake -f unix/Makefile flags CC="$CC" D_USE_BZ2=-DUSE_BZIP2
      grep -q 'D_USE_BZ2=""' flags && grep -q 'L_BZ2=""' flags || { echo "FATAL: unzip flags anchor" >&2; exit 1; }
      sed -i 's/D_USE_BZ2=""/D_USE_BZ2="-DUSE_BZIP2"/; s/L_BZ2=""/L_BZ2="-lbz2"/' flags
      eval gmake -f unix/Makefile unzips ACONF_DEP=flags "$(cat flags)"
      gmake -f unix/Makefile install prefix="$out" MANDIR="$out/share/man/man1"
      for i in $(seq 64); do echo solnix-deflate; done > "$W/a.txt"; ( cd "$W" && zip -q t.zip a.txt )
      ${chk ''"$out/bin/unzip" -p "$W/t.zip" a.txt | uniq'' "^solnix-deflate$"}
      ${chk ''"$out/bin/unzip" -tq "$W/t.zip"; echo "rc=$?"'' "^rc=0$"}
      ${chk ''/usr/bin/elfdump -d "$out/bin/unzip"'' "NEEDED.*libbz2\\.so"}
    '';
  };
  # base-src.nix's nano (gnuTool)
  nano = gnu {
    pname = "nano"; version = "8.4";
    url = "https://www.nano-editor.org/dist/v8/nano-8.4.tar.xz";
    sha256 = "5ad29222bbd55624d87ea677928b3106a743114d6c6f9b41f36c97be2a8e628d";
    deps = [ ncurses ];
    flags = "--disable-libmagic --disable-speller ${noGen} ${noC23} ${pc}";
    post = chk ''"$out/bin/nano" --version'' "GNU nano, version 8\\.4";
  };
  # cli/c-net.nix's ncdu
  ncdu = mkSrcPkg {
    pname = "ncdu"; version = "1.22";
    src = { url = "https://dev.yorhel.nl/download/ncdu-1.22.tar.gz";
            sha256 = "0ad6c096dc04d5120581104760c01b8f4e97d4191d6c9ef79654fa3c691a176b"; };
    deps = [ ncurses ];
    build = ''
      CFLAGS="-O2 -D__EXTENSIONS__" ./configure --prefix="$out" --with-ncursesw ${pc}
      gmake -j2; gmake install
      ${chk ''"$out/bin/ncdu" -v'' "^ncdu 1.22"}
      ${chk ''"$out/bin/ncdu" -o- -x "$out"'' ''"progname":"ncdu"''}
    '';
  };
  # cli/c-dd1.nix's mdp
  mdp = mkSrcPkg {
    pname = "mdp"; version = "1.0.19";
    src = { url = "https://codeload.github.com/visit1985/mdp/tar.gz/refs/tags/1.0.19";
            sha256 = "4043838ff3048a5234ea6e24ab42301ab78ff3f51ed6ba19c0c4711414f6a74a"; };
    deps = [ ncurses ];
    build = ''
      gmake -j2 CURSES=ncursesw LDFLAGS= CFLAGS="-O2 -D__EXTENSIONS__ -I${ncurses}/include/ncursesw"
      gmake install PREFIX="$out"
      ${chk ''"$out/bin/mdp" --version'' "1\\.0\\.19"}
    '';
  };
  # cli/c-base.nix's bc
  bc = mkSrcPkg {
    pname = "bc"; version = "1.08.2";
    src = { url = "https://mirrors.kernel.org/gnu/bc/bc-1.08.2.tar.gz";
            sha256 = "ae470fec429775653e042015edc928d07c8c3b2fc59765172a330d3d87785f86"; };
    deps = [ readline ncurses ];
    # configure insists on flex with readline (bc/scan.l is regenerated): SV3's
    nativeTools = withTools [ flex ];
    build = ''
      MAKEINFO=true ./configure --prefix="$out" --with-readline
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      ${dropDocs}
      ${chk ''"$out/bin/bc" --version'' "^bc 1.08.2"}
      ${chk ''echo "2^64" | "$out/bin/bc"'' "^18446744073709551616$"}
      ${chk ''echo "2 3 + p" | "$out/bin/dc"'' "^5$"}
    '';
  };
  # cli/c-dd1.nix's nnn (its illumos dirent fix and nixpkgs' darwin mime patch)
  nnn = mkSrcPkg {
    pname = "nnn"; version = "5.3";
    src = { url = "https://codeload.github.com/jarun/nnn/tar.gz/refs/tags/v5.3";
            sha256 = "79ee69f3ced7c0778d207df76b4d4d680636975ccda002eeb19d0917fcba3d36"; };
    deps = [ ncurses readline ];
    build = ''
      [ "$(grep -cF -- '		const unsigned char dtype = dp->d_type;' src/nnn.c)" = 1 ] || { echo "FATAL: nnn d_type anchor" >&2; exit 1; }
      sed -i 's/^\t\tconst unsigned char dtype = dp->d_type;$/#ifdef __sun\n\t\tconst unsigned char dtype = DT_UNKNOWN;\n#else\n&\n#endif/' src/nnn.c
      sed -i '0,/^#include <dirent.h>$/s//&\n#ifndef DT_UNKNOWN\n#define DT_UNKNOWN 0\n#define DT_DIR 4\n#define DT_REG 8\n#endif/' src/nnn.c
      grep -q "^#define DT_UNKNOWN 0$" src/nnn.c || { echo "FATAL: nnn dirent anchor" >&2; exit 1; }
      patch -p1 < ${np "by-name/nn/nnn/darwin-fix-file-mime-opts.patch" "113c5eac04459e0ed0459ac5573262c25e132896b8ca38f5edd4141a0e5860b3"}
      gmake -j2 PREFIX="$out" ${pc}
      gmake install install-desktop PREFIX="$out"
      mkdir -p "$out/share/bash-completion/completions" "$out/share/fish/vendor_completions.d" "$out/share/zsh/site-functions"
      cp misc/auto-completion/bash/nnn-completion.bash "$out/share/bash-completion/completions/nnn.bash"
      cp misc/auto-completion/fish/nnn.fish "$out/share/fish/vendor_completions.d/"
      cp misc/auto-completion/zsh/_nnn "$out/share/zsh/site-functions/"
      cp -r plugins "$out/share"; cp -r misc/quitcd "$out/share/quitcd"
      chmod -x "$out/share/plugins/cbcopy-mac"
      ${chk ''"$out/bin/nnn" -V'' "^5\\.3$"}
    '';
  };
  # base-src.nix's tmux on packages.nix's libevent 2.1.12 (the x86 row's). libxnet is the gate's, not the libc slice's.
  tmux = mkSrcPkg {
    pname = "tmux"; version = "3.5a";
    src = { url = "https://github.com/tmux/tmux/releases/download/3.5a/tmux-3.5a.tar.gz";
            sha256 = "16216bd0877170dfcc64157085ba9013610b12b082548c7c9542cc0103198951"; };
    deps = [ libevent ncurses ];
    build = ''
      # cmd-parse.c ships pre-generated; configure only checks that a yacc exists
      ./configure --prefix="$out" --disable-utf8proc YACC=true ac_cv_lib_xnet_socket=no ${pc}
      gmake -j2; gmake install
      # the version only, as x86's: a detached session's server did not stay up in the build (measured: list-sessions found none)
      ${chk ''"$out/bin/tmux" -V'' "^tmux 3\\.5a$"}
    '';
  };
  # apps/x11.nix's libice (cli/c-recipes4.nix's xlib flags and its protocol-registration check)
  libice = mkSrcPkg {
    pname = "libice"; version = "1.1.2";
    src = { url = "https://xorg.freedesktop.org/releases/individual/lib/libICE-1.1.2.tar.xz";
            sha256 = "974e4ed414225eb3c716985df9709f4da8d22a67a2890066bc6dfc89ad298625"; };
    linkDeps = [ xorgproto xtrans ];
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-specs --disable-devel-docs \
        --without-xmlto --without-fop --without-xsltproc --without-doxygen ac_cv_file__usr_share_man_man7_attributes_7=yes ${pc}
      gmake -j2; gmake install
      ${tprog ''#include <X11/ICE/ICElib.h>
#include <stdio.h>
static void pm(IceConn c, IcePointer d, int o, unsigned long l, Bool s, IceReplyWaitInfo *r, Bool *h) { (void)c; (void)d; (void)o; (void)l; (void)s; (void)r; (void)h; }
int main(void){ IcePoVersionRec v = { 1, 0, pm }; int op = IceRegisterForProtocolSetup("solnix", "solnix", "1.0", 1, &v, 0, NULL, NULL, NULL);
printf("ok %d\n", op > 0); return op <= 0; }'' "-I${xorgproto}/include -lICE"}
      ${chk ''"$W/t"'' "^ok 1$"}
    '';
  };
  # cli/c-big.nix's libtool, at the queue's 2.5.4, on this batch's m4 (libtoolize's extract-trace finds GNU m4 only by name or M4)
  libtool = mkSrcPkg {
    pname = "libtool"; version = "2.5.4";
    src = { url = "https://mirrors.kernel.org/gnu/libtool/libtool-2.5.4.tar.xz";
            sha256 = "f81f5860666b0bc7d84baddefa60d1cb9fa6fceb2398cc3baca6afaa60266675"; };
    nativeTools = withTools [ m4 ];
    build = ''
      export M4=${m4}/bin/m4
      MAKEINFO=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static M4=${m4}/bin/m4
      gmake -j2 MAKEINFO=true; gmake install MAKEINFO=true
      ${scrub}
      ${dropDocs}
      ${chk ''"$out/bin/libtool" --version'' "GNU libtool\\) 2\\.5\\.4"}
      # libtoolize is `#! /usr/bin/env sh`, and the store-only PATH has no sh
      ${chk ''/bin/sh "$out/bin/libtoolize" --version'' "^libtoolize \\(GNU libtool\\) 2\\.5\\.4"}
    '';
  };
}
