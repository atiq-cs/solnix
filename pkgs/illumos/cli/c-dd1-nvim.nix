# cli/c-dd1-nvim.nix -- Neovim for the maintainer's nix-config (lane dd1, 2026-11-18): drv pname and version are the x86 queue job's.
# A new file, so no served drv moves; x86 only, as ./c-dd1.nix.
#
# How it departs from nixpkgs, and why. nixpkgs links a system LuaJIT (or Lua 5.1), lpeg, luv, unibilium and tree-sitter, and
# symlinks its seven bundled parsers. On illumos LuaJIT builds static only (its Makefile sets BUILDMODE=static for SunOS), which is
# how upstream's own cmake.deps super-build links it; so this builds neovim the way upstream ships its release tarballs: cmake.deps
# fetches nothing (USE_EXISTING_SRC_DIR, every source pinned here by the sha256 neovim's cmake.deps/deps.txt names) and builds
# luajit, lpeg, luv, lua-compat-5.3, unibilium, tree-sitter and the seven parsers into the build tree; libuv, utf8proc and gettext
# are solnix's served ones (USE_BUNDLED_LIBUV/UTF8PROC=OFF), as OmniOS does. OmniOS's illumos patches (omnios-extra build/neovim,
# pinned by commit) are carried as edits of their effect, rebased onto 0.12.6 and keyed on gcc's __illumos__:
#  - os_illumos.c: libumem with its mmap backend (_umem_options_init), so LuaJIT's low mmap()s cannot meet the brk heap (OmniOS
#    omnios-extra#1539: "E41: Out of memory" otherwise);
#  - LuaJIT links -lgcc_s (its unwinder), and builds its amalg target with PREFIX = the out (its package.path names no build dir);
#  - pty_proc_unix.c does not include <sys/stream.h>, whose struct queue clashes with nvim's (OmniOS: its own pty code);
#  - the translations use GNU gettext's xgettext/msgfmt (the world's xgettext is illumos's; OmniOS: gxgettext).
# Check: --version, a headless edit, the bundled lua parser, luajit and luv inside nvim, and :checkhealth's core part.
{ base, mkSrcPkg, world, chk, hostTools, cmake, gnupatch, libuv, utf8proc, ... }:
let
  inherit (base) ncurses pkgconf gettext;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # neovim 0.12.6's cmake.deps/deps.txt: ExternalProject name, deps.txt key, url, sha256 (the build reads deps.txt; these must equal it)
  dep = name: key: url: sha256: { inherit name key url sha256; src = fetch url sha256; };
  deps = [
    (dep "luajit" "LUAJIT" "https://github.com/luajit/luajit/archive/fbb36bb6bfa88716a47c58bcf9ce9f2ef752abac.tar.gz" "e60cd2f3057aa39d33d1c895a20087ab54494d9a1ca45aa488ff0378af42df48")
    (dep "unibilium" "UNIBILIUM" "https://github.com/neovim/unibilium/archive/v2.1.2.tar.gz" "370ecb07fbbc20d91d1b350c55f1c806b06bf86797e164081ccc977fc9b3af7a")
    (dep "luv" "LUV" "https://github.com/luvit/luv/archive/1.52.1-0.tar.gz" "e8b8774b31d24be4fcf2b021b90599ecccc8e476c61efcc59c3c10cab813a885")
    (dep "lpeg" "LPEG" "https://github.com/neovim/deps/raw/d495ee6f79e7962a53ad79670cb92488abe0b9b4/opt/lpeg-1.1.0.tar.gz" "4b155d67d2246c1ffa7ad7bc466c1ea899bbc40fef0257cc9c03cecbaed4352a")
    (dep "lua_compat53" "LUA_COMPAT53" "https://github.com/lunarmodules/lua-compat-5.3/archive/v0.13.tar.gz" "f5dc30e7b1fda856ee4d392be457642c1f0c259264a9b9bfbcb680302ce88fc2")
    (dep "treesitter" "TREESITTER" "https://github.com/tree-sitter/tree-sitter/archive/v0.26.13.tar.gz" "ece24c3c5e2a76384075e830c7139b59fce8fb01e4ef8436fab08bbe10444c89")
    (dep "treesitter_c" "TREESITTER_C" "https://github.com/tree-sitter/tree-sitter-c/archive/v0.24.1.tar.gz" "25dd4bb3dec770769a407e0fc803f424ce02c494a56ce95fedc525316dcf9b48")
    (dep "treesitter_lua" "TREESITTER_LUA" "https://github.com/tree-sitter-grammars/tree-sitter-lua/archive/v0.5.0.tar.gz" "cf01b93f4b61b96a6d27942cf28eeda4cbce7d503c3bef773a8930b3d778a2d9")
    (dep "treesitter_vim" "TREESITTER_VIM" "https://github.com/tree-sitter-grammars/tree-sitter-vim/archive/v0.8.1.tar.gz" "93cafb9a0269420362454ace725a118ff1c3e08dcdfdc228aa86334b54d53c2a")
    (dep "treesitter_vimdoc" "TREESITTER_VIMDOC" "https://github.com/neovim/tree-sitter-vimdoc/archive/v4.1.0.tar.gz" "020e8f117f648c8697fca967995c342e92dbd81dab137a115cc7555207fbc84f")
    (dep "treesitter_query" "TREESITTER_QUERY" "https://github.com/tree-sitter-grammars/tree-sitter-query/archive/v0.8.0.tar.gz" "c2b23b9a54cffcc999ded4a5d3949daf338bebb7945dece229f832332e6e6a7d")
    (dep "treesitter_markdown" "TREESITTER_MARKDOWN" "https://github.com/tree-sitter-grammars/tree-sitter-markdown/archive/v0.5.3.tar.gz" "df845b1ab7c7c163ec57d7fa17170c92b04be199bddab02523636efec5224ab6")
  ];
  # unpack each into _deps/build/src/<name> (ExternalProject's SOURCE_DIR with USE_EXISTING_SRC_DIR), after checking that deps.txt
  # still names this url + sha256 (a version bump that forgets one fails here, not at run time)
  unpackDeps = builtins.concatStringsSep "\n" (map (d: ''
    grep -qx '${d.key}_SHA256 ${d.sha256}' cmake.deps/deps.txt \
      || { echo "FATAL: deps.txt does not pin ${d.name} at ${d.sha256}" >&2; exit 1; }
    mkdir -p "_deps/build/src/${d.name}"; tar xf ${d.src} -C "_deps/build/src/${d.name}" --strip-components=1
  '') deps);
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
in {
  neovim = mkSrcPkg {
    pname = "neovim"; version = "0.12.6";
    src = { url = "https://codeload.github.com/neovim/neovim/tar.gz/refs/tags/v0.12.6"; sha256 = "8629fdc5eb951daf89a76f68cad12f2f1e03fab0d539150ba3fe6d177d254b7f"; };
    deps = [ world ncurses libuv utf8proc gettext ]; nativeTools = [ cmake pkgconf gettext gnupatch ] ++ hostTools;
    build = ''
      ${unpackDeps}
      # <sys/stream.h> (the __sun includes) defines struct queue, which nvim's lib/queue_defs.h also defines; the pty code needs only
      # <stropts.h>'s I_PUSH, which it includes itself (OmniOS replaces the whole arm with its own pty code for this)
      ${anchor "src/nvim/os/pty_proc_unix.c" 1 "# include <sys/stream.h>"}
      sed -i '/^# include <sys\/stream.h>$/d' src/nvim/os/pty_proc_unix.c
      # OmniOS's os_illumos.c umem workaround (see the header): umem's mmap backend, and nvim links libumem
      printf '%s\n' '#include <stddef.h>' 'const char *_umem_options_init(void);' 'const char *_umem_options_init(void) { return "backend=mmap"; }' \
        > src/nvim/os_illumos_umem.c
      ${anchor "src/nvim/CMakeLists.txt" 1 "target_link_libraries(nvim_bin PRIVATE -lsocket)"}
      sed -i 's@target_link_libraries(nvim_bin PRIVATE -lsocket)@target_link_libraries(nvim_bin PRIVATE -lsocket -lumem)@' src/nvim/CMakeLists.txt
      # LuaJIT (OmniOS link-gcc_s + path): -lgcc_s for its unwinder; amalg with PREFIX = the out, then install into the deps tree
      ${anchor "cmake.deps/cmake/BuildLuajit.cmake" 1 "  BuildLuajit(INSTALL_COMMAND \${BUILDCMD_UNIX}"}
      sed -i -e 's@^  set(AMD64_ABI "")$@  set(AMD64_ABI "LDFLAGS=-lgcc_s")@' \
        -e "s@^  BuildLuajit(INSTALL_COMMAND \''${BUILDCMD_UNIX}\$@  BuildLuajit(BUILD_COMMAND \''${BUILDCMD_UNIX} CC=\''${DEPS_C_COMPILER} PREFIX=$out amalg\\n    INSTALL_COMMAND \''${BUILDCMD_UNIX}@" \
        cmake.deps/cmake/BuildLuajit.cmake
      grep -q "PREFIX=$out amalg" cmake.deps/cmake/BuildLuajit.cmake && grep -q 'set(AMD64_ABI "LDFLAGS=-lgcc_s")' cmake.deps/cmake/BuildLuajit.cmake \
        || { echo "FATAL: BuildLuajit.cmake edits" >&2; exit 1; }
      # VTERM_TEST_FILE (config.h) is a debug-log path of the vterm test harness, compiled into nvim as the build dir's
      # test/vterm_test_output: name a path outside any build dir instead (it is only opened when that test hook runs)
      [ "$(grep -c '^set(VTERM_TEST_FILE .{PROJECT_BINARY_DIR}/test/vterm_test_output)$' CMakeLists.txt)" = 1 ] || { echo "FATAL: VTERM_TEST_FILE anchor" >&2; exit 1; }
      sed -i 's@^set(VTERM_TEST_FILE .*@set(VTERM_TEST_FILE /tmp/nvim_vterm_test_output)@' CMakeLists.txt
      # the version string names the compiler and every -I: those are build-only store paths; nixpkgs strips them the same way
      ${anchor "cmake.config/CMakeLists.txt" 1 "set(VERSION_STRING \"\${CMAKE_C_COMPILER} \${CMAKE_C_FLAGS} \")"}
      sed -i 's@^set(VERSION_STRING "''${CMAKE_C_COMPILER} ''${CMAKE_C_FLAGS} ")$@set(VERSION_STRING "gcc ")@' cmake.config/CMakeLists.txt
      ${anchor "cmake.config/CMakeLists.txt" 1 "append_target_expression(PREFIX \"-I\" PROPERTY INCLUDE_DIRECTORIES)"}
      sed -i '/^append_target_expression(PREFIX "-I" PROPERTY INCLUDE_DIRECTORIES)$/d' cmake.config/CMakeLists.txt
      # luv's FindLuaJIT searches CMAKE_PREFIX_PATH, which BuildLuv.cmake sets only for a bundled libuv: give it the deps prefix
      ${anchor "cmake.deps/cmake/BuildLuv.cmake" 2 "if(USE_BUNDLED_LIBUV)"}
      sed -i '0,/^if(USE_BUNDLED_LIBUV)$/s//if(TRUE)/' cmake.deps/cmake/BuildLuv.cmake
      export DEPS_BUILD_DIR="$PWD/_deps/build"
      # unibilium's terminfo search path: nixpkgs' answer (ncurses' own terminfo, from ncursesw6-config) plus the illumos base's
      # (a TERM with no entry there falls back to terminfo in the user's ~/.terminfo and $TERMINFO, as unibilium does anyway)
      [ "$(grep -c '^  CMAKE_ARGS .{DEPS_CMAKE_ARGS}$' cmake.deps/cmake/BuildUnibilium.cmake)" = 1 ] || { echo "FATAL: unibilium anchor" >&2; exit 1; }
      sed -i "s@^  CMAKE_ARGS .{DEPS_CMAKE_ARGS}\$@& -DTERMINFO_DIRS=${ncurses}/share/terminfo:/usr/share/lib/terminfo@" cmake.deps/cmake/BuildUnibilium.cmake
      grep -q "TERMINFO_DIRS=${ncurses}" cmake.deps/cmake/BuildUnibilium.cmake || { echo "FATAL: unibilium TERMINFO_DIRS edit" >&2; exit 1; }
      cmake -S cmake.deps -B _deps -DCMAKE_BUILD_TYPE=Release -DUSE_EXISTING_SRC_DIR=ON -DUSE_BUNDLED_LIBUV=OFF -DUSE_BUNDLED_UTF8PROC=OFF \
        -DUSE_BUNDLED_GETTEXT=OFF -DUSE_BUNDLED_LIBICONV=OFF -DCMAKE_C_COMPILER="$CC" >&2
      cmake --build _deps -j''${NIX_BUILD_CORES:-4} >&2
      # the build-time Lua (nixpkgs' codegenLua): a second LuaJIT from the same source with fixed string ids and PRNG seed, as both
      # LUA_GEN_PRG (the generators) and LUA_PRG (gen_char_blob.lua's string.dump of the embedded vim.* modules). Their output
      # follows table iteration order, which follows string ids and so the PRNG: with the stock LuaJIT, bin/nvim's .rodata
      # (vim_module.generated.h's bytecode) differed build to build (measured on dd1-b1). nvim's own LuaJIT stays stock.
      cp -R _deps/build/src/luajit "$W/lj-gen"
      for v in STRID PRNG; do
        [ "$(grep -c "^#define LUAJIT_SECURITY_$v.1$" "$W/lj-gen/src/lj_arch.h")" = 1 ] || { echo "FATAL: luajit $v anchor" >&2; exit 1; }
        sed -i "s@^#define LUAJIT_SECURITY_$v.1\$@#define LUAJIT_SECURITY_$v 0@" "$W/lj-gen/src/lj_arch.h"
      done
      gmake -C "$W/lj-gen" clean > /dev/null; gmake -C "$W/lj-gen" -j''${NIX_BUILD_CORES:-4} CC="$CC" BUILDMODE=static LDFLAGS=-lgcc_s amalg >&2
      cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DLUA_GEN_PRG="$W/lj-gen/src/luajit" -DLUA_PRG="$W/lj-gen/src/luajit" -DCMAKE_BUILD_TYPE=Release -DDEPS_PREFIX="$PWD/_deps/usr" \
        -DCMAKE_C_COMPILER="$CC" -DENABLE_TRANSLATIONS=ON -DICONV_INCLUDE_DIR="$gate/usr/include" \
        -DLIBINTL_INCLUDE_DIR="${gettext}/include" -DLIBINTL_LIBRARY="${gettext}/lib/amd64/libintl.so" \
        -DXGETTEXT_PRG="${gettext}/bin/xgettext" -DGETTEXT_MSGFMT_EXECUTABLE="${gettext}/bin/msgfmt" \
        -DGETTEXT_MSGMERGE_EXECUTABLE="${gettext}/bin/msgmerge" >&2   # iconv: libc's (the gate's header); GNU gettext, not the world's
      grep -q "^HAVE_WORKING_LIBINTL:INTERNAL=1$" _b/CMakeCache.txt || { echo "FATAL: neovim's libintl probe failed" >&2
        grep -A20 HAVE_WORKING_LIBINTL _b/CMakeFiles/CMakeConfigureLog.yaml | head -40 >&2; exit 1; }
      cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2
      cmake --install _b >&2
      ${chk ''"$out/bin/nvim" --version'' "^NVIM v0\\.12\\.6"}
      ${chk ''"$out/bin/nvim" --version'' "^LuaJIT 2\\.1"}
      printf 'hello\n' > "$W/e.txt"
      HOME="$W" XDG_RUNTIME_DIR="$W" "$out/bin/nvim" --clean --headless -c '%s/hello/solnix/' -c 'wq' "$W/e.txt"
      ${chk ''cat "$W/e.txt"'' "^solnix$"}
      ${chk ''HOME="$W" "$out/bin/nvim" --clean --headless -c 'lua io.write(vim.treesitter.get_string_parser("local x = 1", "lua"):parse()[1]:root():type(), " ", jit.version, " ", vim.uv.version_string(), "\n")' -c q'' "^chunk LuaJIT 2\\.1"}
    '';
  };
}
