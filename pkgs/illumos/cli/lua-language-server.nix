# cli/lua-language-server.nix -- lua-language-server, the Lua language server the maintainer's neovim starts as lua_ls (lane lsp2,
# 2026-11-28).  A new file, so no served drv moves; x86 only.
#
# nixpkgs 7f81d69's package.nix, on illumos.  Upstream builds with its own luamake (a Lua build tool over ninja, on the bee.lua
# runtime), which knows Linux, macOS, Windows and three BSDs but not illumos: its uname table stops at OpenBSD, and bee.lua's
# platform headers #error on anything else.  illumos libc has the Linux epoll and inotify calls (the lx brand's, declared in the
# gate's headers), so both luamake and lua-language-server build here as `-os linux`, with what is Linux-only in bee.lua fixed
# (each edit below in both bee.lua copies, the server's and luamake's):
#  - filewatch.h and bpoll.h take their inotify and epoll arms on __sun; socket.cpp and endpoint.cpp include <sys/socket.h> and
#    <netinet/in.h> there, as on FreeBSD; every link adds -lsocket -lnsl (illumos keeps the socket calls out of libc).
#  - path_linux.cpp reads the executable's path from /proc/self/path/a.out, and file_handle_linux.cpp a descriptor's path from
#    /proc/self/path/<fd> (illumos procfs).  illumos has no O_PATH, so open_link opens O_RDONLY, as bee's own BSD arm does.
#  - simplethread_posix.cpp casts pthread_t (an unsigned int on illumos, a pointer-sized handle in bee) through uintptr_t.
#  - no -Wl,-E: illumos ld rejects it (measured).  The server's own link keeps gcc's -rdynamic, which links.
# File watching: the server's bee.lua gets an event-port backend, ./c-fixups/bee-filewatch-eventports.patch (lane small3): a
# PORT_SOURCE_FILE association per watched file and directory, re-associated after each event, with each directory's entries
# diffed to name what was created, deleted or renamed, as inotify reports it.  The inotify arm would build here too, but
# inotify_init1 needs /dev/inotify, which a solnix host has only with the lx brand's drivers (solnix.lxDrivers), so without it the
# server missed every change made outside the editor (a git checkout, a .luarc.json edit).  luamake's bee.lua keeps the inotify
# arm: luamake watches nothing.  bee's filewatch.test_2 is skipped: it creates, renames and deletes a file before it reads one
# event, which only a backend with an event journal can report (inotify does; event ports report what is there when read).
# As nixpkgs: solnix's fmt in place of bee's two vendored copies, luamake's filewatch test and the server's load-relative-library
# test dropped, the same install layout and wrapper (log and meta under the XDG cache).  Departures: libstdc++ links dynamically
# from gcc.lib, as every C++ package here does (upstream links it statically on Linux), and no -s, so mk-src-pkg splits the DWARF
# into $debug.
# Source: the tag tarball, plus each submodule at the commit the tag records (nixpkgs' fetchSubmodules tree, without json.lua,
# love-api and lovr-api, which only upstream's maintainer scripts in tools/ read).
# Check: luamake's and bee.lua's test suites (the server's keeps bee's filewatch tests, plus the patch's step-by-step one), the
# server's own unit tests, --version, and an LSP initialize over stdin.
{ mkSrcPkg, hostTools, world, fmt, ninja, gnupatch }:
let
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # path in the tree, GitHub repo, commit (3.18.2's gitlinks), sha256 of codeload's tarball of that commit
  sub = path: repo: rev: sha256: { inherit path; src = fetch "https://codeload.github.com/${repo}/tar.gz/${rev}" sha256; };
  subs = [
    (sub "3rd/bee.lua" "actboy168/bee.lua" "f55b6988e8d9564816a555118b0e76564ef9a283" "61f25750910fce54f8e4dc1e3118e831a479bb1f654573e8cee57de4403bb2f4")
    (sub "3rd/luamake" "actboy168/luamake" "4c4bd16c9b0c1d773402fc15c76367f7899a1f91" "f25cacf5c4bdebe22a3ab4ada15a21c33313fcbde6d58f6fa1b2fdc3208c0c91")
    (sub "3rd/luamake/bee.lua" "actboy168/bee.lua" "466c4f071a17ab7c31e402383b0a2097b03535ba" "9616e4967d25f06142dd47af8cbec36b4ecd5c590d7bd19c5635ee1f38e54f1c")
    (sub "3rd/lpeglabel" "sqmedeiros/lpeglabel" "912b0b9e8641074408ffc2259e069b188e0c717b" "f30f8039b89a571bdf450d1b82727ddbb3905e58b205ddd0421fad50983b991f")
    (sub "3rd/EmmyLuaCodeStyle" "CppCXY/EmmyLuaCodeStyle" "8c4289b7617ccdb0b247a6171f111f28ac7ae969" "a1797006d6a17fc81ea950cc75ce2e318c166ce90244d16428609a6c541224bc")
    (sub "meta/3rd/Cocos4.0" "LuaCATS/cocos4.0" "c0b2259e0d367561fd4563ae114b029b4dfe3a8f" "58a294ac140beb502ead76806fd2348d43a739f1b57197f47fef06dff89e5770")
    (sub "meta/3rd/Defold" "LuaCATS/defold" "05379b40fb3084d82f7270475e42da8d521c4dae" "179100330f0e1df99dcfd2488e49b7a9c712d459c26cc991eb2b4169ef8afd44")
    (sub "meta/3rd/Jass" "LuaCATS/jass" "80d85cbbfd8ae2473fb39c7df4be814602f5bc4f" "81feffce58c836ff10b2aebb54d16144115906072d50b9db870c344f8b79c58f")
    (sub "meta/3rd/OpenResty" "LuaCATS/openresty" "3bec36f0f645bb38b3c8208990d5c36feb66ce3d" "fb9c62a5030fdfced1e0a3d49258234f5360eba02a7f3003d8c43602e7e2826f")
    (sub "meta/3rd/bee" "LuaCATS/bee" "c8ce19fd5536a7e98ef186d1d75825f0bb8c9216" "8bd5af2b8bff50265a1a71a7e5bf9ca9eb10437bd1f73c996cd27e8c4ce662c4")
    (sub "meta/3rd/busted" "LuaCATS/busted" "5ed85d0e016a5eb5eca097aa52905eedf1b180f1" "c33499e7be61511ac48f4815777c3df55322d0ee61fd92c223921999e5543ce8")
    (sub "meta/3rd/ffi-reflect" "LuaCATS/ffi-reflect" "e9037efca4021a15552b281f5e91418afd370d8f" "375d9e310c135b279ac099a56bde86f6d8fc65a0c69a7393319fc93f017c4484")
    (sub "meta/3rd/lfs" "LuaCATS/luafilesystem" "9b5cfc15be744c829c66519cb11e49669ae7e39b" "949d62f95cefe91a1c509dbf6144912438a5697adb6eb6f397af20124a815551")
    (sub "meta/3rd/love2d" "LuaCATS/love2d" "98f7684525a6e866ffa6df449b7aef406a807dae" "04317610bce2c5600bfb7a6b435eadd3a92de469e151e92e6acf0f4525d5c191")
    (sub "meta/3rd/lovr" "LuaCATS/lovr" "3ba215f98e1647111b50b311d45c31338fdc615f" "541b202d2033764bc0eedb0c799bccb0355950962be088e7943305d5a294d44f")
    (sub "meta/3rd/luaecs" "LuaCATS/luaecs" "21192fbdccc0f140dae2f74f7c3ec7d74e2aadd0" "9b09f663f70044324af316577bcaf53b60c19f3f0a2f93167b13e3047b26e16f")
    (sub "meta/3rd/luassert" "LuaCATS/luassert" "d3528bb679302cbfdedefabb37064515ab95f7b9" "236ee34400c553924803a0ce155d3b7d6f0fe4e5577f5eb34b91f96e9f42cea5")
    (sub "meta/3rd/luv" "LuaCATS/luv" "3615eb12c94a7cfa7184b8488cf908abb5e94c9c" "0631e73045be8fa37042df1eef6617d82e1f9786b8bd4191f1ed479fb738458f")
    (sub "meta/3rd/skynet" "LuaCATS/skynet" "afa6717ac4f71e42012fa2ebf4b410d04db647ae" "7709d8a59679acc91966d87a14dd318d8a2ea8935ad1b8602302cd6e0e3860c4")
  ];
  # unpack each into its (empty) gitlink dir of the tag tarball
  unpackSubs = builtins.concatStringsSep "\n" (map (s: ''
    mkdir -p "${s.path}"; [ -z "$(ls -A "${s.path}")" ] || { echo "FATAL: submodule dir ${s.path} is not empty" >&2; exit 1; }
    tar xf ${s.src} -C "${s.path}" --strip-components=1
  '') subs);
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  share = "$out/share/lua-language-server";
in {
  lua-language-server = mkSrcPkg {
    pname = "lua-language-server"; version = "3.18.2";
    src = { url = "https://codeload.github.com/LuaLS/lua-language-server/tar.gz/refs/tags/3.18.2";
            sha256 = "fa561fad84fe44f6e0fda2eabef6b133464a324a67a57a7d5a9a89dcb7722519"; };
    deps = [ world fmt ]; nativeTools = [ ninja gnupatch ] ++ hostTools;
    build = ''
      ${unpackSubs}
      # rep <file> <count> <old> <new>: replace a fixed string, which must sit on exactly <count> lines
      rep() {
        [ "$(grep -cF -- "$3" "$1")" = "$2" ] || { echo "FATAL: anchor $1 ($2 lines): $3" >&2; exit 1; }
        d=$'\001'; o=$(printf '%s' "$3" | sed 's/[][\.*^$]/\\&/g'); n=$(printf '%s' "$4" | sed 's/[\&]/\\&/g')
        sed -i "s$d$o$d$n''${d}g" "$1"
      }
      patch -d 3rd/bee.lua -p1 < ${./c-fixups/bee-filewatch-eventports.patch} >&2
      for b in 3rd/bee.lua 3rd/luamake/bee.lua; do
        rep $b/bee/net/bpoll.h 2 '#if defined(__linux__)' '#if defined(__linux__) || defined(__sun)'
        rep $b/bee/net/socket.cpp 1 '#    elif defined(__FreeBSD__) || defined(__OpenBSD__)' '#    elif defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__sun)'
        rep $b/bee/net/endpoint.cpp 1 '#    if defined(__FreeBSD__) || defined(__OpenBSD__)' '#    if defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__sun)'
        rep $b/bee/sys/path_linux.cpp 1 '"/proc/self/exe"' '"/proc/self/path/a.out"'
        rep $b/bee/sys/file_handle_linux.cpp 1 'O_PATH | O_NOFOLLOW' 'O_RDONLY | O_NOFOLLOW'
        rep $b/bee/sys/file_handle_linux.cpp 1 '"/proc/self/fd/{}"' '"/proc/self/path/{}"'
        rep $b/bee/thread/simplethread_posix.cpp 1 'return (thread_handle)id;' 'return (thread_handle)(uintptr_t)id;'
        rep $b/bee/thread/simplethread_posix.cpp 1 'pthread_t pid = (pthread_t)handle;' 'pthread_t pid = (pthread_t)(uintptr_t)handle;'
        rep $b/compile/common.lua 1 '            "-Wl,-E",' ""
        rep $b/compile/common.lua 1 '            "stdc++fs",' '            "stdc++fs", "fmt", "socket", "nsl",'
        sed -i '/^    linux = {$/,/^    },$/s/^        crt = "static",$/        crt = "dynamic",/' $b/compile/common.lua
        [ "$(grep -c '^        crt = "dynamic",$' $b/compile/common.lua)" = 1 ] || { echo "FATAL: $b common.lua crt edit" >&2; exit 1; }
        # nixpkgs: the system fmt, not the vendored one
        rm -r $b/3rd/fmt/*; touch $b/3rd/fmt/format.cc
        for f in format.h print.h; do rep $b/bee/nonstd/$f 2 'include <3rd/fmt/fmt' 'include <fmt'; done
      done
      # the server builds as -os linux: the event-port backend in place of inotify's
      rep 3rd/bee.lua/compile/common.lua 1 '            "!bee/crash/linux/**/",' '            "!bee/crash/linux/**/", "!bee/filewatch/filewatch_linux.cpp",'
      printf 'SKIP "filewatch.test_2"\n' >> 3rd/bee.lua/test/test_skip.lua
      L='defined(__linux__) || defined(__FreeBSD__) || defined(__NetBSD__) || defined(__OpenBSD__)'
      rep 3rd/luamake/bee.lua/bee/filewatch/filewatch.h 3 "$L" "$L || defined(__sun)"
      rep 3rd/luamake/bee.lua/test/test.lua 1 'require "test_filewatch"' ""
      rep make.lua 1 '        crt = "static",' '        crt = "dynamic",'
      rep 3rd/luamake/scripts/compiler/gcc.lua 1 '        ldflags[#ldflags+1] = "-s"' ""
      rep test/tclient/init.lua 1 "require 'tclient.tests.load-relative-library'" ""
      # luamake hands every source and link to one $cc: C++ goes to $CXX, since the C wrapper pins -std=gnu17, which g++ warns
      # about and the code formatter's -Werror then fails on
      cat > "$W/lmcc" <<EOF
      #!/usr/bin/bash
      for a in "\$@"; do case "\$a" in *.cpp|*.cc) exec $CXX "\$@";; esac; done
      exec $CC "\$@"
      EOF
      chmod +x "$W/lmcc"
      rep 3rd/luamake/compile/ninja/linux.ninja 1 'cc = gcc' "cc = $W/lmcc"
      rep 3rd/luamake/compile/ninja/linux.ninja 1 ' -Wl,-E ' ' '
      rep 3rd/luamake/compile/ninja/linux.ninja 2 '-lstdc++fs -pthread -lm' '-lstdc++fs -lfmt -lsocket -lnsl -pthread -lm'
      # bee's socket and filewatch tests write under the temp dir; the server's under its tree
      export TMPDIR="$W/tmp" HOME="$W/home"; mkdir -p "$TMPDIR" "$HOME"
      # luamake itself (its default target runs its bee.lua tests), then the server, then its install as nixpkgs
      ninja -C 3rd/luamake -f compile/ninja/linux.ninja -j''${NIX_BUILD_CORES:-4} >&2
      ./3rd/luamake/luamake rebuild -os linux -cc "$W/lmcc" -notest -j ''${NIX_BUILD_CORES:-4} >&2
      install -Dm755 -t "${share}/bin" bin/lua-language-server
      install -m644 -t "${share}/bin" bin/main.lua
      install -m644 -t "${share}" debugger.lua main.lua changelog.md
      cp -r locale meta script "${share}"
      # after the install, so what the tests write into the tree does not ship: bee.lua's suite, then the server's unit tests
      ./3rd/luamake/luamake -os linux -cc "$W/lmcc" -j ''${NIX_BUILD_CORES:-4} >&2
      mkdir -p "$out/bin"
      cat > "$out/bin/lua-language-server" <<EOF
      #!/bin/sh
      exec ${share}/bin/lua-language-server -E ${share}/main.lua \\
        --logpath="\''${XDG_CACHE_HOME:-\$HOME/.cache}/lua-language-server/log" \\
        --metapath="\''${XDG_CACHE_HOME:-\$HOME/.cache}/lua-language-server/meta" "\$@"
      EOF
      chmod 755 "$out/bin/lua-language-server"
      ${chk ''"$out/bin/lua-language-server" --version'' "^3\\.18\\.2"}
      # nixpkgs' tests.smoke: an initialize request on stdin gets the server's capabilities (. for each " in the JSON: chk quotes its regex)
      REQ='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":"file:///tmp","workspaceFolders":[{"uri":"file:///tmp","name":"test"}],"capabilities":{}}}'
      { printf 'Content-Length: %d\r\n\r\n%s' "''${#REQ}" "$REQ"; sleep 3; } \
        | XDG_CACHE_HOME="$W/xdg" timeout 30 "$out/bin/lua-language-server" --stdio > "$W/init.out" 2>&1 || true
      ${chk ''cat "$W/init.out"'' ".capabilities.:"}
      ${chk ''cat "$W/init.out"'' ".name.:.sumneko\\.lua.,.version.:.3\\.18\\.2"}
    '';
  };
}
