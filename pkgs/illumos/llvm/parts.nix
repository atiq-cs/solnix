# llvm/parts.nix -- one LLVM release's parts (./default.nix has the shared settings, the per-version patches and says why).
# clangLldPatch: the clang driver + lld patch; clangFix: shell run on the clang tree after it; lldbPatch: the lldb port, or
# null (no lldb for that version: the attr is left out).
{ mkSrcPkg, version, src, nativeTools, deps, pre, common, runpath, ninjaInstall, noBuildDir, world, gate, gcc, ld, libc, hostTools,
  clangLldPatch, clangFix, lldbPatch }:
let parts = rec {
  # llvm: libLLVM.so, the tools, headers, static component libs and lib/cmake/llvm (what clang/lld/lldb build against).
  llvm = mkSrcPkg {
    pname = "llvm"; inherit version src nativeTools deps;
    build = ''
      ${pre}
      patch -p1 < ${./patches/llvm-config-no-build-dir.patch}   # the patch says why
      cmake -S llvm -B _b ${common} -DLLVM_BUILD_LLVM_DYLIB=ON -DLLVM_LINK_LLVM_DYLIB=ON -DLLVM_INSTALL_UTILS=ON \
        -DLLVM_ENABLE_BINDINGS=OFF -DLLVM_BUILD_TOOLS=ON
      ${ninjaInstall}
      # build-tree paths cmake records for in-tree use only: lit (not installed) and llvm-config's obj/src roots
      sed -i '/LLVM_DEFAULT_EXTERNAL_LIT/d' "$out/lib/cmake/llvm/LLVMConfig.cmake"
      ${noBuildDir}
      "$out/bin/llvm-config" --version | grep -qx ${version} || { echo "FATAL: llvm-config --version" >&2; exit 1; }
      printf 'define i32 @main() {\n  ret i32 0\n}\n' > "$TMPDIR/t.ll"
      "$out/bin/llc" -filetype=obj "$TMPDIR/t.ll" -o "$TMPDIR/t.o"
      [ "$(od -An -tx1 -N4 "$TMPDIR/t.o" | tr -d ' \n')" = 7f454c46 ] || { echo "FATAL: llc made no ELF object" >&2; exit 1; }
    '';
  };

  # clang (unwrapped, as nixpkgs' libclang/clang-unwrapped): a standalone build on llvm. The illumos driver patch makes
  # -fuse-ld=lld work (the Solaris driver knew only Solaris ld and GNU ld). libclang.so and libclang-cpp.so ship too.
  clang = mkSrcPkg {
    pname = "clang"; inherit version src nativeTools;
    deps = deps ++ [ llvm ];
    build = ''
      ${pre}
      patch -p1 < ${clangLldPatch}
      ${clangFix}
      cmake -S clang -B _b ${runpath [ llvm ]} -DLLVM_DIR=${llvm}/lib/cmake/llvm -DLLVM_TABLEGEN_EXE=${llvm}/bin/llvm-tblgen \
        -DCLANG_LINK_CLANG_DYLIB=ON -DCLANG_INCLUDE_TESTS=OFF -DCLANG_INCLUDE_DOCS=OFF -DCLANG_ENABLE_ARCMT=OFF \
        -DCLANG_DEFAULT_RTLIB=libgcc -DCLANG_DEFAULT_CXX_STDLIB=libstdc++
      ${ninjaInstall}
      ${noBuildDir}
      "$out/bin/clang" --version | grep -q "clang version ${version}" || { echo "FATAL: clang --version" >&2; exit 1; }
      for f in "$out"/lib/libclang*.so* "$out"/lib/libclangDriver.a; do
        [ -h "$f" ] || [ "$(tr '\000' '\n' < "$f" | grep -c -F /usr/gnu/)" = 0 ] || { echo "FATAL: $f names /usr/gnu/" >&2; exit 1; }
      done
      # the GNU link job runs the gld clang finds, not a fixed host path: an empty PATH leaves the bare name
      : > "$TMPDIR/t.o"
      "$out/bin/clang" -fuse-ld=gld -### -o "$TMPDIR/a" "$TMPDIR/t.o" > "$TMPDIR/gld.txt" 2>&1 || true
      grep -q '^ *"gld" ' "$TMPDIR/gld.txt" || { echo "FATAL: clang -fuse-ld=gld:" >&2; cat "$TMPDIR/gld.txt" >&2; exit 1; }
      printf '#include <stddef.h>\nstruct s { size_t n; int a[4]; };\n' > "$TMPDIR/t.h"
      "$out/bin/clang" --sysroot=${gate} -fsyntax-only -x c "$TMPDIR/t.h" || { echo "FATAL: clang cannot parse a header" >&2; exit 1; }
    '';
  };

  # lld: ld.lld (and the other flavours) on llvm. The same patch teaches it GNU ld's elf_x86_64_sol2 emulation name.
  lld = mkSrcPkg {
    pname = "lld"; inherit version src nativeTools;
    deps = deps ++ [ llvm ];
    build = ''
      ${pre}
      patch -p1 < ${clangLldPatch}
      patch -p1 < ${./patches/lld-tls-illumos.patch}
      cmake -S lld -B _b ${runpath [ llvm ]} -DLLVM_DIR=${llvm}/lib/cmake/llvm -DLLVM_TABLEGEN_EXE=${llvm}/bin/llvm-tblgen \
        -DLLD_BUILD_TOOLS=ON
      ${ninjaInstall}
      ${noBuildDir}
      "$out/bin/ld.lld" --version | grep -q "LLD ${version}" || { echo "FATAL: ld.lld --version" >&2; exit 1; }
    '';
  };

  # lldb: the illumos port (patch: host layer, host platform, core files with registers, threads and signals; no live
  # process plugin yet, docs/llvm-illumos.md). No Python/Lua/libedit/curses: no swig in solnix, and the batch and
  # command modes do not need them.
  lldb = mkSrcPkg {
    pname = "lldb"; inherit version src nativeTools;
    deps = deps ++ [ llvm clang ];
    build = ''
      ${pre}
      patch -p1 < ${lldbPatch}
      # standalone: clang's resource dir is found through Clang_DIR (LLDBStandalone.cmake) and symlinked beside liblldb
      cmake -S lldb -B _b ${runpath [ llvm clang ]} -DLLVM_DIR=${llvm}/lib/cmake/llvm -DClang_DIR=${clang}/lib/cmake/clang \
        -DLLVM_TABLEGEN_EXE=${llvm}/bin/llvm-tblgen -DLLDB_INCLUDE_TESTS=OFF -DLLDB_ENABLE_PYTHON=OFF -DLLDB_ENABLE_LUA=OFF \
        -DLLDB_ENABLE_LIBEDIT=OFF -DLLDB_ENABLE_CURSES=OFF -DLLDB_ENABLE_LZMA=OFF -DLLDB_ENABLE_LIBXML2=OFF \
        -DLLDB_CODESIGN_IDENTITY=
      ${ninjaInstall}
      ${noBuildDir}
      "$out/bin/lldb" --version | grep -qx "lldb version ${version}" || { echo "FATAL: lldb --version" >&2; exit 1; }
      "$out/bin/lldb" -b -o "platform status" 2>&1 | grep -q "Triple: x86_64-pc-solaris2.11" || { echo "FATAL: no host platform" >&2; exit 1; }
    '';
  };

  # clang-tools: clangd, clang-tidy and the rest of clang-tools-extra, as nixpkgs' llvmPackages.clang-tools.  nixpkgs builds
  # them inside clang's tree; here they are a standalone cmake build against the llvm and clang outputs
  # (./clang-tools-extra.cmake), so adding them moves neither.  They link libclang-cpp and libLLVM, and lib/clang is clang's
  # resource dir.  Unlike nixpkgs' wrapper, nothing here names a compiler, so the closure carries no toolchain or gate
  # proto: bin/clangd (./clang-tools-wrapper.sh) lets clangd query the compiler a compile command names for the system
  # headers, as on any distribution, and the other tools take them from -- <flags> or compile_commands.json.  clang's
  # own clang-* tools (clang-format, clang-check, ...) are linked in, as nixpkgs does.
  clang-tools = let major = builtins.head (builtins.splitVersion version); in mkSrcPkg {
    pname = "clang-tools"; inherit version src nativeTools;
    deps = deps ++ [ llvm clang ];
    build = ''
      ${pre}
      mkdir _cte; cp ${./clang-tools-extra.cmake} _cte/CMakeLists.txt
      cmake -S _cte -B _b ${runpath [ llvm clang ]} -DLLVM_DIR=${llvm}/lib/cmake/llvm -DClang_DIR=${clang}/lib/cmake/clang \
        -DCLANG_BUILD_TOOLS=ON -DLLVM_INSTALL_TOOLCHAIN_ONLY=ON -DCLANG_INCLUDE_TESTS=OFF -DCLANG_TOOLS_EXTRA_INCLUDE_DOCS=OFF
      ${ninjaInstall}
      ${noBuildDir}
      for f in ${clang}/bin/clang-*; do
        case "''${f##*/}" in clang-cl|clang-cpp|clang-[0-9]*) continue;; esac
        ln -s "$f" "$out/bin/''${f##*/}"
      done
      mv "$out/bin/clangd" "$out/bin/clangd-unwrapped"
      sed -e "s|@out@|$out|g" -e "s|@major@|${major}|" ${./clang-tools-wrapper.sh} > "$out/bin/clangd"
      chmod 755 "$out/bin/clangd"
      mkdir -p "$out/lib"; ln -s ${clang}/lib/clang "$out/lib/clang"
      [ -d "$out/lib/clang/${major}/include" ] || { echo "FATAL: no resource dir" >&2; exit 1; }
      "$out/bin/clangd" --version | grep -q "clangd version ${version}" || { echo "FATAL: clangd --version" >&2; exit 1; }
      "$out/bin/clang-tidy" --version | grep -q "LLVM version ${version}" || { echo "FATAL: clang-tidy --version" >&2; exit 1; }
      # clangd parses C and C++ with the system headers it queries from the compiler a compile_commands.json names
      # (the build's store gcc, which the wrapper's --query-driver allows), and finds none without that compiler
      cd "$TMPDIR"; mkdir ck; cd ck
      printf '#include <stdio.h>\nint main(void){puts("c");return 0;}\n' > t.c
      printf '#include <iostream>\nint main(){std::cout<<"c++";}\n' > t.cc
      printf '[{"directory":"%s","command":"%s -c t.c","file":"t.c"},{"directory":"%s","command":"%s -c t.cc","file":"t.cc"}]\n' \
        "$PWD" "${gcc}/bin/gcc" "$PWD" "${gcc}/bin/g++" > compile_commands.json
      for f in t.c t.cc; do
        "$out/bin/clangd" --check=$f > ck.$f 2>&1 || { echo "FATAL: clangd --check $f:" >&2; tail -5 ck.$f >&2; exit 1; }
      done
      printf '[{"directory":"%s","command":"/nonexistent/gcc -c t.c","file":"t.c"}]\n' "$PWD" > compile_commands.json
      ! "$out/bin/clangd" --check=t.c > ck.neg 2>&1 && grep -q "'stdio.h' file not found" ck.neg \
        || { echo "FATAL: clangd found stdio.h with no compiler to ask" >&2; exit 1; }
      # an LSP initialize request on stdin gets a result with capabilities
      b='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
      printf 'Content-Length: %d\r\n\r\n%s' "''${#b}" "$b" | "$out/bin/clangd" > lsp.out 2> lsp.err || true
      grep -q '"capabilities"' lsp.out || { echo "FATAL: clangd initialize:" >&2; tail -5 lsp.err >&2; exit 1; }
      cd "$TMPDIR"
    '';
  };

  # clang-wrapper: what nixpkgs' cc-wrapper gives llvmPackages.clang, reduced to what illumos needs (base-src.nix
  # gccWrapper is the gcc twin): the gate proto as sysroot (headers, crt objects, libc), the from-source gcc for
  # libstdc++/libgcc/crtbegin (--gcc-toolchain), the store Solaris ld (-fuse-ld=lld picks ld.lld from lld), and a
  # RUNPATH to gcc.lib so C++ programs find libstdc++ (nothing on the default search path has it).
  clang-wrapper = derivation {
    name = "clang-wrapper-${version}"; pname = "clang-wrapper"; inherit version; system = "x86_64-solaris";
    inherit clang lld gate gcc; gccLib = gcc.lib; ldBin = "${ld}/usr/bin/ld"; llvmBin = "${llvm}/bin";
    builder = "/usr/bin/bash";
    # store-only (wave6 glue drvs): store coreutils/findutils + the world's bins (mkdir chmod ln mktemp printf), gated.
    PATH = builtins.concatStringsSep ":" (map (t: "${t}/bin") hostTools);
    pathGate = ../path-gate.sh;
    args = [ "-c" ''
      set -eu; /usr/bin/bash "$pathGate"
      mkdir -p $out/bin
      for t in clang clang++ clang-cpp; do
        # #!/bin/sh, as base-src.nix gccWrapper (gate B9 rejects #!/usr/bin/bash): the script only execs with "$@"
        printf '#!/bin/sh\nexec %s/bin/%s --sysroot=%s --gcc-toolchain=%s -fuse-ld=%s -B%s/bin -Wl,-R,%s/lib/amd64:%s/lib "$@"\n' \
          "$clang" "$t" "$gate" "$gcc" "$ldBin" "$lld" "$gccLib" "$gccLib" > "$out/bin/$t"
        chmod +x "$out/bin/$t"; [ "$(head -1 "$out/bin/$t")" = "#!/bin/sh" ]
      done
      ln -s clang $out/bin/cc; ln -s clang++ $out/bin/c++
      for t in ld.lld llvm-ar llvm-nm llvm-objdump llvm-readelf llvm-strip llvm-objcopy; do
        [ -e "$lld/bin/$t" ] && ln -s "$lld/bin/$t" $out/bin/$t || ln -s "$llvmBin/$t" $out/bin/$t
      done
      # self-check: C and C++ compile, link and run, with ld and with ld.lld
      cd "$(mktemp -d "''${TMPDIR:-/var/tmp}/clangwrap.XXXXXX")"
      printf '#include <stdio.h>\nint main(void){puts("hello c");return 0;}\n' > h.c
      printf '#include <iostream>\nint main(){std::cout<<"hello c++"<<std::endl;}\n' > h.cc
      $out/bin/clang -o hc h.c; [ "$(./hc)" = "hello c" ]
      $out/bin/clang++ -o hcc h.cc; [ "$(./hcc)" = "hello c++" ]
      $out/bin/clang -fuse-ld=lld -o hcl h.c; [ "$(./hcl)" = "hello c" ]
      $out/bin/clang++ -fuse-ld=lld -o hccl h.cc; [ "$(./hccl)" = "hello c++" ]
      # local-exec TLS: ld.lld must place an executable's TLS block where ld.so.1 does (TP minus p_memsz rounded up
      # to 16), here with a p_memsz of 0x14.  Linux's layout reads a as the low half of b.
      printf '#include <stdio.h>\n__thread int a = 7; __thread long b = 0x1122334455667788; __thread int z;\n%s\n' \
        'int main(void){printf("%d %lx %d\n", a, b, z); return 0;}' > t.c
      $out/bin/clang -O2 -fuse-ld=lld -o tl t.c; [ "$(./tl)" = "7 1122334455667788 0" ]
      echo "=== clang-wrapper: C and C++ hello run, Solaris ld and ld.lld ===" >&2
    '' ];
  };
}; in if lldbPatch == null then removeAttrs parts [ "lldb" ] else parts
