# cli/c-port1.nix -- C tools of the maintainer's workstation that solnix did not build (lane port1, 2026-11-25; the list is lane
# hm4b's list of the workstation's missing tools). A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-dd1.nix.
# Store-only builds (nativeTools), each with an in-build check that runs the tool on real input. Versions, sources, patches and
# flags are nixpkgs f4a03c0's, pinned by sha256 (equal to nixpkgs' flat or NAR hash, measured); where a recipe departs from
# nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, dropDocs, hostTools, gnupatch, perl, readline, bison, gnum4, icu4c, lz4, tzdata, lua5_4, gtkMeson, libwebp, libtiff,
  unzip, bzip2-bin, ... }:
let
  inherit (base) zlib openssl pkgconf libxml2;
  inherit (base.nixChain) zstd;
  inherit (gtkMeson) glib pcre2 freetype libjpeg-turbo ftPriv;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # a file of nixpkgs f4a03c0 (a package's own patch), by its sha256
  npFile = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}" sha256;
  # fail unless <file> holds exactly <n> lines matching <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  # flex 2.6.4, c-qnew.nix's (doxygen's) recipe text byte for byte, so the same drv: nixpkgs builds PostgreSQL with 2.6.4, and
  # main's 2.6.5 writes reentrant scanners around a yybuffer type that PostgreSQL's scanner preambles do not declare (measured)
  flex264 = mkSrcPkg {
    pname = "flex"; version = "2.6.4";
    src = { url = "https://github.com/westes/flex/releases/download/v2.6.4/flex-2.6.4.tar.gz";
            sha256 = "e87aae032bf07c26f85ac0ed3250998c37621d95f8bd748b31f15b33c45ee995"; };
    deps = [ world ]; nativeTools = [ gnum4 ] ++ hostTools;   # GNU m4 (-P): the world's m4 is SVR4 ('bad option: -P')
    build = ''
      MAKEINFO=true HELP2MAN=true ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-nls
      gmake -j8 MAKEINFO=true HELP2MAN=true; gmake install MAKEINFO=true HELP2MAN=true
      ${dropDocs}
      ${chk ''"$out/bin/flex" --version'' "^flex 2\\.6\\.4"}
    '';
  };
in {
  # entr (ISC): runs a command when files change. nixpkgs builds upstream's Linux port (kqueue emulated on inotify). illumos has
  # neither kqueue nor, outside an lx zone's drivers, /dev/inotify, so entr builds in its BSD mode (TARGET_OS=SunOS: Makefile.bsd)
  # with a kqueue on event ports, ./c-fixups/entr-kqueue-port.c (PORT_SOURCE_FILE watches, PORT_SOURCE_FD for the keyboard), in the
  # place of upstream's empty compat.c. nixpkgs' /bin/cat substitution: illumos /bin/cat is the world's, so it stays.
  # Check: `make test` (a one-shot run), then a watched file changed by a second process must rerun the command (-p: the first run
  # waits for an event), with the 1 s sleep entr itself uses for files to settle.
  entr = mkSrcPkg {
    pname = "entr"; version = "5.9";
    src = { url = "https://eradman.com/entrproject/code/entr-5.9.tar.gz"; sha256 = "0ef2ce7db728167844a91904944cd07c7ccc6fd3041b849cad861224d106a845"; };
    deps = [ world ]; nativeTools = hostTools;
    build = ''
      TARGET_OS=SunOS ./configure
      ${anchor "Makefile" 1 "cat /dev/null \${EXTRA_SRC} > compat.c"}
      cp ${./c-fixups/entr-kqueue-port.c} missing/kqueue_port.c
      gmake CC=gcc CPPFLAGS="-Imissing -D__EXTENSIONS__" EXTRA_SRC=missing/kqueue_port.c
      gmake test
      gmake install PREFIX="$out" MANPREFIX="$out/share/man"
      ${chk ''"$out/bin/entr" 2>&1'' "^release: 5\\.9"}
      echo a > "$W/w"; : > "$W/runs"
      ( echo "$W/w" | "$out/bin/entr" -np sh -c "echo run >> $W/runs" & echo $! > "$W/pid"; wait ) &
      sleep 1; echo b >> "$W/w"; sleep 2; echo c >> "$W/w"; sleep 2; kill "$(cat "$W/pid")" 2>/dev/null || :; wait
      ${chk ''wc -l < "$W/runs"'' "^ *2$"}
    '';
  };

  # chafa (LGPL-3.0-or-later): terminal graphics (sixel, kitty, iTerm2, symbols), the library and the tool. nixpkgs builds the git
  # tag through autogen.sh; the release tarball is the same source with configure generated, so no autotools here. Loaders:
  # nixpkgs' glib + avif/jxl/svg/webp; here glib, freetype (the tool's fonts), jpeg, png (built in), webp and tiff; avif, jxl and
  # svg (web/'s libavif/libjxl, no librsvg) are left out: cli/ cannot take web/. The man page is the tarball's (nixpkgs regenerates
  # it with xsltproc from the DocBook source). Check: --version, and a PNG drawn as symbols.
  chafa = mkSrcPkg {
    pname = "chafa"; version = "1.18.3";
    src = { url = "https://hpjansson.org/chafa/releases/chafa-1.18.3.tar.xz"; sha256 = "fb995ef21dce6c73dd0dd454ba3e0f7fac08e053ea16060a2e5ce69a3746ee27"; };
    deps = [ world glib freetype libjpeg-turbo libwebp libtiff zlib ]; linkDeps = [ pcre2 ] ++ ftPriv;
    nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-man --without-avif --without-jxl --without-svg \
        --without-heif --with-jpeg --with-webp --with-tiff
      gmake -j''${NIX_BUILD_CORES:-4}
      gmake install
      mkdir -p "$out/share/man/man1" "$out/share/fish/vendor_completions.d" "$out/share/zsh/site-functions"
      cp docs/chafa.1 "$out/share/man/man1/"
      cp tools/completions/fish-completion.fish "$out/share/fish/vendor_completions.d/chafa.fish"
      cp tools/completions/zsh-completion.zsh "$out/share/zsh/site-functions/_chafa"
      ${chk ''"$out/bin/chafa" --version'' "^Chafa version 1\\.18\\.3"}
      ${chk ''"$out/bin/chafa" -f symbols -s 20x10 --animate off tests/data/good/card-32c-noalpha.png | wc -l'' "^ *([3-9]|10)$"}
    '';
  };

  # luarocks (MIT): the Lua package manager, on solnix's lua5_4 (nixpkgs' top-level luarocks is the lua 5.2 set's; solnix has only
  # 5.4), its own configure with the store lua, as nixpkgs' luarocks_bootstrap (configure insists on unzip, as nixpkgs' build has it).
  # nixpkgs wraps the scripts with LUA_PATH/LUA_CPATH and zip/unzip/cmake on PATH; here luarocks finds its own modules by the
  # prefix configure baked in (its #! is the store lua) and those tools on the user's PATH. Check: --version and `config` (the lua it was configured for).
  luarocks = mkSrcPkg {
    pname = "luarocks"; version = "3.13.0";
    src = { url = "https://codeload.github.com/luarocks/luarocks/tar.gz/refs/tags/v3.13.0"; sha256 = "71adfead6966e2912034b8fb8103dd343c3adc6c91a276f1d209eebbaefe3a15"; };
    deps = [ world lua5_4 ]; nativeTools = [ lua5_4 unzip ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" --lua-version=5.4 --with-lua=${lua5_4} --with-lua-include=${lua5_4}/include --with-lua-lib=${lua5_4}/lib
      gmake -j''${NIX_BUILD_CORES:-4}
      gmake install
      for f in "$out"/bin/luarocks "$out"/bin/luarocks-admin; do
        head -1 "$f" | grep -q "^#!${lua5_4}/bin/lua" || { echo "FATAL: luarocks #! $f" >&2; head -1 "$f" >&2; exit 1; }
      done
      ${chk ''HOME="$W" "$out/bin/luarocks" --version'' "^/.*luarocks 3\\.13\\.0"}
      ${chk ''HOME="$W" "$out/bin/luarocks" config lua_version'' "^5\\.4$"}
    '';
  };

  # postgresql (PostgreSQL): the server, psql and the libraries (libpq), the `world` build minus the docs, as nixpkgs' with
  # openssl, libxml, icu, lz4, zstd, readline, the e2fs-style uuid (illumos libuuid has the same API: --with-uuid=e2fs finds
  # uuid_generate in it), the store tzdata, and nixpkgs' patches that apply to one output: relative-to-symlinks, the empty pg_config
  # view, less as the pager, and `locale -a` from the world. Departs from nixpkgs: one output (nixpkgs splits lib/dev/doc/man and
  # carries the paths-for-split-outputs and postgresql-suffix patches for that), no man pages or HTML docs (docbook 4.5 is not
  # packaged), no PL/Perl, PL/Python, PL/Tcl, JIT, GSSAPI, PAM, libcurl or NUMA. Check: `make check` (the regression suite on a
  # temporary instance), then initdb + pg_ctl start and a query over the Unix socket.
  postgresql = mkSrcPkg {
    pname = "postgresql"; version = "18.6";
    src = { url = "https://ftp.postgresql.org/pub/source/v18.6/postgresql-18.6.tar.bz2"; sha256 = "555610c24d53e4316da5b7d3fc25c279d96856d5e0e23ee308c328c5fa881d9f"; };
    deps = [ world zlib openssl libxml2 icu4c lz4 zstd readline ];
    nativeTools = [ pkgconf bison flex264 gnum4 perl gnupatch bzip2-bin ] ++ hostTools;   # gnum4: flex runs `m4 -P`
    build = ''
      patch -p1 < ${npFile "servers/sql/postgresql/patches/relative-to-symlinks-16+.patch" "7c52a99c0d045a293955b3f606126b0dc9b5e9067f7e478a14727e7f1477bde9"} >&2
      patch -p1 < ${npFile "servers/sql/postgresql/patches/empty-pg-config-view-15+.patch" "9ec97b85a40cac1c6bdab78eb93da2de8284e738087470a8fd2fae4d47ab5de7"} >&2
      patch -p1 < ${npFile "servers/sql/postgresql/patches/less-is-more.patch" "a8a7ce142fa22202671dce7265e5fee619ad2141c4deac25fb0f341693cdfaea"} >&2
      sed "s|@locale@|${world}/usr/bin/locale|" ${npFile "servers/sql/postgresql/patches/locale-binary-path.patch" "55073f6bc9ae4f29880669ea3f322be63e65eb8a2d853f5662d3af8b14152e8d"} | patch -p1 >&2
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --sysconfdir=/etc --with-system-tzdata=${tzdata}/share/zoneinfo \
        --enable-debug --with-openssl --with-libxml --with-icu --with-lz4 --with-zstd --with-uuid=e2fs --without-perl --without-python \
        --without-tcl --without-llvm --without-gssapi --without-pam --without-libcurl
      gmake -j''${NIX_BUILD_CORES:-4} world-bin
      gmake check
      gmake install-world-bin
      # pgxs's Makefile.global records the build tree (abs_top_builddir/srcdir) in its not-PGXS branch, which an installed pgxs
      # never reads (NixOS's sandbox records /build there): the build dir must not ship (publish gate B8)
      f="$out/lib/amd64/pgxs/src/Makefile.global"
      [ "$(grep -c "^abs_top_\(builddir\|srcdir\) = $W/" "$f")" = 2 ] || { echo "FATAL: postgresql pgxs abs_top anchor" >&2; exit 1; }
      sed -i -e "s|^abs_top_builddir = $W/.*|abs_top_builddir = /build|" -e "s|^abs_top_srcdir = $W/.*|abs_top_srcdir = /build|" "$f"
      ! grep -rlF "$W" "$out" || { echo "FATAL: postgresql: the build dir is still named" >&2; exit 1; }
      ${chk ''"$out/bin/psql" --version'' "^psql \\(PostgreSQL\\) 18\\.6$"}
      "$out/bin/initdb" -D "$W/pgdata" -U postgres --no-sync >&2
      "$out/bin/pg_ctl" -D "$W/pgdata" -o "-k $W -c listen_addresses=" -l "$W/pg.log" -w start >&2
      ${chk ''"$out/bin/psql" -h "$W" -U postgres -At -c "select 6 * 7, gen_random_uuid() is not null, (select count(*) > 0 from pg_collation where collprovider = 'i')" postgres'' "^42\\|t\\|t$"}
      "$out/bin/pg_ctl" -D "$W/pgdata" -m fast -w stop >&2
    '';
  };
}
