# cli/c-dd1-net.nix -- networking C/C++ tools of the maintainer's nix-config (lane clitools1): mosh.
# A new file, so no served drv moves; x86 only, as ./c-dd1.nix (its deps protobuf/abseil-cpp live
# in c-recipes4, which is gtkMeson-gated = x86).  mkSrcPkg on a store-only PATH, autoreconf from
# the tag tarball (no shipped configure), each with an in-build check.
{ mkSrcPkg, world, zlib, openssl, ncurses, chk, hostTools, autoreconfTools, autoreconf,
  protobuf, abseil-cpp, perl, openssh, pkgconf, autoconf-archive, ... }:
{
  # mosh (GPL-3.0-or-later): the mobile shell (mosh-client, mosh-server, the mosh perl wrapper).
  # C++ on protobuf + ncurses + zlib + openssl.  illumos portability is upstream in mosh 1.4.0:
  #   - forkpty()/cfmakeraw() are absent from illumos libc; configure leaves HAVE_FORKPTY and
  #     HAVE_CFMAKERAW undefined (no -lutil/-lbsd here), so src/util/pty_compat.cc's /dev/ptmx
  #     my_forkpty/my_cfmakeraw are used.
  #   - IP_MTU_DISCOVER and IP_RECVTOS are Linux-only; AC_CHECK_DECL leaves them undefined on
  #     illumos and network.cc #ifdefs them out.
  #   - AC_SEARCH_LIBS finds socket()/inet_addr()/clock_gettime() in -lsocket/-lnsl/-lrt.
  # -D__EXTENSIONS__: CMSG_*/msg_control in <sys/socket.h> and the XPG getaddrinfo are
  # __EXTENSIONS__-gated.  Built WITHOUT utempter (illumos has no libutempter and no utmp
  # session accounting for mosh to touch); the core client/server do not need it.  The mosh perl
  # wrapper's ssh and mosh-client paths are substituted to the store openssh and this out, as
  # nixpkgs.  gcc's default dialect is gnu++17, which protobuf 36.2's abseil headers require;
  # mosh's AX_CXX_COMPILE_STDCXX([11]) only raises the floor, so the default is kept.
  mosh = mkSrcPkg {
    pname = "mosh"; version = "1.4.0";
    src = { url = "https://codeload.github.com/mobile-shell/mosh/tar.gz/refs/tags/mosh-1.4.0";
            sha256 = "ae581fbddf038730af9eee4d319a483288395a0722d0c94c7efb7fdbdbb0dbac"; };
    deps = [ world zlib openssl ncurses protobuf abseil-cpp perl ];
    nativeTools = autoreconfTools ++ [ autoconf-archive pkgconf ] ++ hostTools;
    build = ''
      # the bundled m4/ holds ancient autoconf-archive macros; drop it so autoreconf collects the
      # store copies via ACLOCAL_PATH (as nixpkgs does, for a modern C++ standard under gcc 14)
      find m4 -mindepth 1 -delete 2>/dev/null || true
      ${autoreconf}
      # the perl wrapper's hard-coded ssh and mosh-client paths (nixpkgs' ssh_path/mosh-client_path patches)
      sed -i "s@'ssh'@'${openssh}/bin/ssh'@; s@mosh-client @$out/bin/mosh-client @" scripts/mosh.pl
      CXXFLAGS="-O2 -D__EXTENSIONS__" CFLAGS="-O2 -D__EXTENSIONS__" \
        PROTOBUF_CFLAGS="$(PKG_CONFIG_PATH=${protobuf}/lib/amd64/pkgconfig:${abseil-cpp}/lib/amd64/pkgconfig pkg-config --cflags protobuf)" \
        PROTOBUF_LIBS="$(PKG_CONFIG_PATH=${protobuf}/lib/amd64/pkgconfig:${abseil-cpp}/lib/amd64/pkgconfig pkg-config --libs protobuf)" \
        PROTOC="${protobuf}/bin/protoc" \
        ./configure --prefix="$out" --enable-completion --without-utempter
      gmake -j''${NIX_BUILD_CORES:-4}; gmake install
      ${chk ''"$out/bin/mosh-server" --version 2>&1'' "mosh-server \\(mosh 1\\.4\\.0\\)"}
      ${chk ''"$out/bin/mosh-client" --version 2>&1'' "mosh-client \\(mosh 1\\.4\\.0\\)"}
      # the client/server link protobuf (the serialised transport) and ncurses (the terminal)
      /usr/bin/elfdump -d "$out/bin/mosh-server" | grep -q 'NEEDED.*libprotobuf' || { echo "FATAL: mosh-server without protobuf" >&2; exit 1; }
    '';
  };
}
