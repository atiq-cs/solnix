# cli/c-gpuc1.nix -- the GPU LLM stack (gpuc1 lane, 2026-11-18): llama.cpp on its Vulkan backend (ggml-vulkan), for the Iris Xe through
# Mesa anv, and the shader compiler it builds with. Each attr's pname and version is an x86 queue job's (spirv-tools 1.4.363.0, shaderc
# 2026.1, llama-cpp-vulkan 0.7.0); glslang 16.6.0 is the one shaderc and nixpkgs f4a03c0 build on (Mesa keeps its own 14.3.0 build
# tool). A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-qnew8.nix. Store-only builds, each
# with an in-build check that runs it on real input. Sources pinned by sha256; where a recipe departs from nixpkgs, the comment says why.
{ base, mkSrcPkg, world, chk, hostTools, cmake, python3, gnupatch, spirv-headers, vulkan-headers, vulkan-loader, graphics, gtkMeson, ... }:
let
  inherit (base) openssl bash coreutils;
  inherit (graphics) mesa;
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  gh = repo: tag: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/refs/tags/${tag}"; inherit sha256; };
  # a file of nixpkgs f4a03c0's pkgs/by-name (a package's own patch), by its sha256
  npPatch = p: sha256: fetch "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/by-name/${p}" sha256;
  # cmake projects: the store cmake, store prefixes only, -j from --cores (c-qnew8.nix's cmakeB)
  cmakeB = extra: ''
    cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
      -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DCMAKE_IGNORE_PREFIX_PATH="/usr;/usr/local;/opt" \
      -DCMAKE_IGNORE_PATH="/usr/lib/64;/usr/lib/amd64;/lib/64" ${extra} >&2
    cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2; cmake --install _b >&2
  '';
  # fail unless <file> holds exactly <n> lines matching <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  # a compute shader every GLSL->SPIR-V compiler below must take: one storage buffer, one write
  testShader = ''
    cat > "$W/t.comp" <<'SHADER'
#version 450
layout(local_size_x = 1) in;
layout(binding = 0) buffer B { uint v[]; } b;
void main() { b.v[gl_GlobalInvocationID.x] = 42u; }
SHADER
  '';

  # SPIRV-Tools (Apache-2.0): the SPIR-V assembler, disassembler, validator and optimizer (libSPIRV-Tools*, spirv-*), as nixpkgs: its
  # pkg-config patch, the store spirv-headers, tests off (they need effcee/re2/abseil sources). Shared and static, as upstream's
  # default; glslang and shaderc link the static -opt.
  spirv-tools = mkSrcPkg {
    pname = "spirv-tools"; version = "1.4.363.0";
    src = gh "KhronosGroup/SPIRV-Tools" "vulkan-sdk-1.4.363.0" "e6c83a215538fbfd265ccf398d3877985055df1273dbed73912bd05307664688";
    deps = [ world ]; linkDeps = [ spirv-headers ]; nativeTools = [ cmake python3 gnupatch ] ++ hostTools;
    build = ''
      patch -p1 < ${npPatch "sp/spirv-tools/0001-Fix-generated-pkg-config-modules-with-absolute-insta.patch" "b357a0d210f55fc68e6d500a2ea0dfeb548bd5b5a6bab4371f8dcc64201193ff"}
      ${cmakeB "-DSPIRV-Headers_SOURCE_DIR=${spirv-headers} -DSPIRV_WERROR=OFF -DSPIRV_SKIP_TESTS=ON -DPython3_EXECUTABLE=${python3}/bin/python3"}
      for b in spirv-as spirv-dis spirv-val spirv-opt; do [ -x "$out/bin/$b" ] || { echo "FATAL: no $b" >&2; exit 1; }; done
      grep -q "^libdir=\''${exec_prefix}/lib/amd64$" "$out/lib/amd64/pkgconfig/SPIRV-Tools.pc" || { echo "FATAL: SPIRV-Tools.pc libdir" >&2; exit 1; }
      # assemble a module, validate it, optimise it and disassemble the result: the four tools on one real module
      printf '%s\n' 'OpCapability Shader' 'OpMemoryModel Logical GLSL450' 'OpEntryPoint GLCompute %m "main"' 'OpExecutionMode %m LocalSize 1 1 1' \
        '%v = OpTypeVoid' '%f = OpTypeFunction %v' '%m = OpFunction %v None %f' '%l = OpLabel' 'OpReturn' 'OpFunctionEnd' > "$W/t.spvasm"
      "$out/bin/spirv-as" "$W/t.spvasm" -o "$W/t.spv"
      "$out/bin/spirv-val" "$W/t.spv"
      "$out/bin/spirv-opt" -O "$W/t.spv" -o "$W/o.spv"
      ${chk ''"$out/bin/spirv-dis" "$W/o.spv"'' "OpEntryPoint GLCompute %[a-z0-9]+ .main."}
    '';
  };

  # glslang (BSD-3-Clause and others, LICENSE.txt): the Khronos GLSL/HLSL front end and glslang(Validator), as nixpkgs: shared, on the
  # external SPIRV-Tools (ALLOW_EXTERNAL_SPIRV_TOOLS, so spirv-opt is in), tests off (gtest), the glslangValidator name. Its
  # -Wl,--no-undefined is a GNU ld option illumos ld spells -z defs: upstream skips it on OpenBSD; SunOS joins that case.
  glslang = mkSrcPkg {
    pname = "glslang"; version = "16.6.0";
    src = gh "KhronosGroup/glslang" "16.6.0" "9c09b901149c729df745057dafa815278aaa101b84d2b6e14f16a42de52f97f2";
    deps = [ world spirv-tools ]; linkDeps = [ spirv-headers ]; nativeTools = [ cmake python3 ] ++ hostTools;
    build = ''
      ${anchor "CMakeLists.txt" 1 ''if(NOT (CMAKE_SYSTEM_NAME STREQUAL "OpenBSD"))''}
      sed -i 's/if(NOT (CMAKE_SYSTEM_NAME STREQUAL "OpenBSD"))/if(NOT (CMAKE_SYSTEM_NAME MATCHES "OpenBSD|SunOS"))/' CMakeLists.txt
      ${cmakeB "-DBUILD_SHARED_LIBS=ON -DBUILD_EXTERNAL=OFF -DALLOW_EXTERNAL_SPIRV_TOOLS=ON -DGLSLANG_TESTS=OFF -DPython3_EXECUTABLE=${python3}/bin/python3"}
      grep -q '^ENABLE_OPT:BOOL=ON$' _b/CMakeCache.txt || { echo "FATAL: glslang without spirv-opt" >&2; exit 1; }
      [ -L "$out/bin/glslangValidator" ] || ln -s glslang "$out/bin/glslangValidator"
      ${testShader}
      "$out/bin/glslangValidator" -V --target-env vulkan1.2 -Os "$W/t.comp" -o "$W/t.spv"
      ${chk ''"${spirv-tools}/bin/spirv-dis" "$W/t.spv"'' "OpEntryPoint GLCompute %[a-z0-9]+ .main."}
    '';
  };

  # shaderc (Apache-2.0): Google's glslc, the GLSL compiler llama.cpp's Vulkan shaders build with, on the store glslang and SPIRV-Tools,
  # as nixpkgs: its unvendor patch (the version strings it fills in: replaceVars, here sed), its pkg-config fix, tests and the copyright
  # check off. Upstream skips examples by default. libshaderc_combined.a merges the objects of every static dependency, and illumos ar
  # asserts on that archive (sgs file.c write_member_header: "!is_elf || pad(...)", measured), so GNU ar from the store binutils.
  shaderc = mkSrcPkg {
    pname = "shaderc"; version = "2026.1";
    src = gh "google/shaderc" "v2026.1" "245002feccbe7f8361b223545a5654cea69780745886872d7efff50a38d96c66";
    deps = [ world glslang spirv-tools ]; linkDeps = [ spirv-headers ]; nativeTools = [ cmake python3 gnupatch ] ++ hostTools;
    build = ''
      sed -e 's/@shaderc-version@/2026.1/; s/@spirv-tools-version@/1.4.363.0/; s/@glslang-version@/16.6.0/' \
        ${npPatch "sh/shaderc/unvendor-glslang.patch" "e649206ff84872ea99cb8756090bd295d859f41c3b8dc4f6915ed0ef41b134ad"} > "$W/unvendor.patch"
      ! grep -n '@[a-z-]*-version@' "$W/unvendor.patch" || { echo "FATAL: shaderc patch placeholder left" >&2; exit 1; }
      patch -p1 < "$W/unvendor.patch"
      patch -p1 < ${npPatch "sh/shaderc/fix-pc-file-generation.patch" "08802a7cbb736c757ecb1438fd621786c328d5073f401205bc93f2f00b7e65fc"}
      ${cmakeB "-DSHADERC_SKIP_TESTS=ON -DSHADERC_SKIP_COPYRIGHT_CHECK=ON -DSPIRV-Headers_SOURCE_DIR=${spirv-headers} -DPython_EXECUTABLE=${python3}/bin/python3 -DCMAKE_AR=${base.binutils}/bin/gar -DCMAKE_RANLIB=${base.binutils}/bin/granlib"}
      ${chk ''"$out/bin/glslc" --version'' "^shaderc v2026\\.1"}
      ${testShader}
      "$out/bin/glslc" -fshader-stage=compute --target-env=vulkan1.2 -O "$W/t.comp" -o "$W/t.spv"
      ${chk ''"${spirv-tools}/bin/spirv-dis" "$W/t.spv"'' "OpEntryPoint GLCompute %[a-z0-9]+ .main."}
    '';
  };
in {
  inherit spirv-tools glslang shaderc;

  # llama-cpp-vulkan (MIT): llama.cpp with its Vulkan backend (ggml-vulkan), so a GGUF model runs on any Vulkan GPU: here the Iris Xe
  # through Mesa anv (the test laptop's VK_DRIVER_FILES). nixpkgs' llama-cpp.override { vulkanSupport = true; } at its 0.7.0 (eda2525): the
  # server, tools, OpenSSL, shared libs, GGML_NATIVE off, its build number and commit. Departures, each measured or forced by illumos:
  # - no web UI: nixpkgs builds tools/ui with npm, which solnix lacks, and upstream's fallback downloads a prebuilt one: off, so
  #   llama-server serves the API only (its own "building without an embedded UI" path);
  # - no GGML_CPU_ALL_VARIANTS/GGML_BACKEND_DL: ggml refuses them on SunOS ("not yet supported", whisper-cpp), so one CPU backend at
  #   whisper-cpp's fixed x86-64 + AVX2/FMA/F16C baseline, and ggml's arch probe learns that a 64-bit SunOS i386 is x86;
  # - the illumos ports whisper-cpp and src/drm-port/ggml-vulkan/GGML-VULKAN-STATUS.md measured: no RLIMIT_MEMLOCK (the skip guard),
  #   PATH_MAX in <limits.h> (no <sys/syslimits.h>), miniaudio's C11 branch kept out of C++ (g++ predefines __STDC_VERSION__),
  #   sockets in -lsocket -lnsl, host dirs out of cmake's program search (no host git).
  # Tests off (nixpkgs runs ctest; several need the network or a GPU). The in-build check runs a real model on the CPU backend and the
  # Vulkan backend's device scan, which a build host without a GPU answers with no device.
  #
  # Env-independent GPU: ggml-vulkan is linked into llama-cli (a NEEDED libggml-vulkan.so, not a dlopen plugin), so the only thing that
  # gates the iGPU is whether the Vulkan loader can find an ICD.  Outside a desktop session nothing exports VK_DRIVER_FILES, so the loader
  # finds no driver and llama runs on the CPU.  The user-facing binaries are therefore wrapped to name mesa's Intel (anv) and lavapipe ICDs
  # by default, so `llama-cli -m M -ngl 99` reaches the Iris Xe over a plain ssh shell or an SMF service, not only in COSMIC.  The wrapper
  # only sets VK_DRIVER_FILES when the caller has not: a desktop session's value wins, and VK_DRIVER_FILES=/nonexistent forces the CPU.
  # lavapipe (lvp) rides along so a host with no usable GPU still has a Vulkan software device; nouveau is left out (the dGPU is the
  # separate supervised NVK path).  The ggml "failed to enumerate" line is harmless: ggml also probes for a dynamic backend directory
  # (GGML_BACKEND_DL is off here), finds none, and proceeds with the linked-in backends.
  llama-cpp-vulkan = mkSrcPkg {
    pname = "llama-cpp-vulkan"; version = "0.7.0";
    hostPathAllow = "^[0-9]+:CMAKE_SYSTEM_IGNORE_PATH:UNINITIALIZED=/bin;/usr/bin;/sbin;/usr/sbin;/usr/gnu/bin$";
    src = gh "ggml-org/llama.cpp" "v0.7.0" "55d67acf3ad2ad747a9bbeb75f9f0e173dbcc0d1753a471038a90c819421c5e1";
    deps = [ world vulkan-loader openssl mesa ]; linkDeps = [ vulkan-headers spirv-headers ];
    nativeTools = [ cmake python3 shaderc ] ++ hostTools;
    build = let
      # stories260K (MIT, Andrej Karpathy's tinyllamas, ggml-org/models at a fixed revision): a 1.2 MB story model for the check
      model = fetch "https://huggingface.co/ggml-org/models/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf"
        "270cba1bd5109f42d03350f60406024560464db173c0e387d91f0426d3bd256d";
    in ''
      ${anchor "ggml/cmake/common.cmake" 1 ''            CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|i686|AMD64|amd64)$"))''}
      sed -i 's/^\(            \)CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|i686|AMD64|amd64)\$"))$/\1(CMAKE_SYSTEM_PROCESSOR MATCHES "^(x86_64|i686|AMD64|amd64)$" OR (CMAKE_SYSTEM_NAME STREQUAL "SunOS" AND CMAKE_SIZEOF_VOID_P EQUAL 8 AND CMAKE_SYSTEM_PROCESSOR STREQUAL "i386"))))/' ggml/cmake/common.cmake
      ${anchor "src/llama-mmap.cpp" 1 "#if defined(TARGET_OS_VISION) || defined(TARGET_OS_TV) || defined(_AIX) || defined(__HAIKU__)"}
      sed -i 's/^#if defined(TARGET_OS_VISION) || defined(TARGET_OS_TV) || defined(_AIX) || defined(__HAIKU__)$/& || defined(__sun)/' src/llama-mmap.cpp
      for f in common/arg.cpp common/download.cpp; do
        ${anchor "$f" 1 "#elif defined(_AIX)"}
        sed -i 's/^#elif defined(_AIX)$/#elif defined(_AIX) || defined(__sun)/' $f
      done
      ${anchor "vendor/miniaudio/miniaudio.h" 1 "#if !defined(_MSC_VER) && defined (__STDC_VERSION__) && (__STDC_VERSION__ >= 201112L)"}
      sed -i 's/^#if !defined(_MSC_VER) \&\& defined (__STDC_VERSION__) \&\& (__STDC_VERSION__ >= 201112L)$/#if !defined(_MSC_VER) \&\& !defined(__cplusplus) \&\& defined (__STDC_VERSION__) \&\& (__STDC_VERSION__ >= 201112L)/' vendor/miniaudio/miniaudio.h
      ${cmakeB ''"-DCMAKE_SYSTEM_IGNORE_PATH=/bin;/usr/bin;/sbin;/usr/sbin;/usr/gnu/bin" -DCMAKE_DISABLE_FIND_PACKAGE_Git=TRUE \
        -DGGML_NATIVE=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_SERVER=ON -DLLAMA_BUILD_TESTS=OFF -DLLAMA_TESTS_INSTALL=OFF \
        -DLLAMA_BUILD_IS_DEV=OFF -DLLAMA_OPENSSL=ON -DBUILD_SHARED_LIBS=ON -DGGML_VULKAN=ON -DGGML_BLAS=OFF -DGGML_OPENMP=OFF \
        -DGGML_CCACHE=OFF -DGGML_LTO=OFF -DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=OFF -DLLAMA_BUILD_NUMBER=11669 -DLLAMA_BUILD_COMMIT=620d222 \
        -DGGML_SSE42=ON -DGGML_AVX=ON -DGGML_AVX2=ON -DGGML_FMA=ON -DGGML_F16C=ON -DGGML_BMI2=ON \
        -DOPENSSL_ROOT_DIR=${openssl} -DVulkan_GLSLC_EXECUTABLE=${shaderc}/bin/glslc \
        "-DCMAKE_EXE_LINKER_FLAGS=-L$gccLib/amd64 -lsocket -lnsl" "-DCMAKE_SHARED_LINKER_FLAGS=-L$gccLib/amd64 -lsocket -lnsl"''}
      # checks that can fail: no host git, the store glslc, the x86 CPU backend, every Vulkan shader compiled, the binaries in place
      ! grep -E '^GIT_(EXECUTABLE|EXE):[A-Z]+=/' _b/CMakeCache.txt || { echo "FATAL: llama.cpp cmake found a host git" >&2; exit 1; }
      grep -q "^Vulkan_GLSLC_EXECUTABLE:FILEPATH=${shaderc}/bin/glslc$" _b/CMakeCache.txt || { echo "FATAL: not the store glslc" >&2; exit 1; }
      n=$(find _b/ggml -name 'quants.c.o' -path '*arch/x86*' | wc -l); g=$(find _b/ggml -name '*.o' -path '*arch/*' ! -path '*arch/x86*' | wc -l)
      [ "$n" -ge 1 ] && [ "$g" = 0 ] || { echo "FATAL: ggml CPU backend is not x86 (x86 objs $n, other-arch objs $g)" >&2; exit 1; }
      s=$(find _b/ggml/src/ggml-vulkan/vulkan-shaders.spv -name '*.spv' | wc -l)
      [ "$s" -ge 500 ] || { echo "FATAL: only $s Vulkan shaders compiled" >&2; exit 1; }
      for b in llama-cli llama-completion llama-server llama-bench llama-quantize; do [ -x "$out/bin/$b" ] || { echo "FATAL: no $b" >&2; exit 1; }; done
      [ -f "$out/lib/amd64/libggml-vulkan.so" ] || { echo "FATAL: no libggml-vulkan.so" >&2; exit 1; }
      /usr/bin/elfdump -d "$out/lib/amd64/libggml-vulkan.so" | grep -q 'NEEDED.*libvulkan\.so\.1' || { echo "FATAL: ggml-vulkan does not link the loader" >&2; exit 1; }
      ${chk ''"$out/bin/llama-cli" --version'' "^version: 0\\.7\\.0 .build 11669, commit 620d222."}
      # the Vulkan backend's device scan through the store loader: no ICD here, so no device (on the test laptop it lists the Iris Xe)
      E="XDG_CONFIG_HOME=$W XDG_DATA_HOME=$W XDG_DATA_DIRS=$W HOME=$W VK_DRIVER_FILES=$W/none.json"
      ${chk ''env $E "$out/bin/llama-cli" --list-devices'' "^Available devices:"}
      # a real model end to end on the CPU backend: load, tokenize, 16 tokens greedy, the timing line
      # The story goes to stdout, the log to stderr: the text is checked on stdout alone, so a log line cannot stand in for it.
      # Greedy sampling is deterministic: these are the words llama.cpp b4991 produced on solnix in August (design-desktop-and-local-ai.md);
      # stdout starts with the tokenizer's leading space.
      env $E "$out/bin/llama-completion" -m ${model} -p "Once upon a time" -n 16 --temp 0 -s 1 -t 4 -no-cnv -ngl 0 > "$W/run.out" 2> "$W/run.err" \
        || { echo "FATAL: llama-completion run failed" >&2; tail -8 "$W/run.err" >&2; exit 1; }
      grep -Eq "^ *Once upon a time, there was a little girl named Lily" "$W/run.out" || { echo "FATAL: llama-completion: no story on stdout" >&2; head -c 300 "$W/run.out" >&2; exit 1; }
      grep -Eq " eval time = .* / +15 runs .* tokens per second" "$W/run.err" || { echo "FATAL: llama-completion: no eval timing" >&2; tail -8 "$W/run.err" >&2; exit 1; }
      echo "CHECK-OK: llama-completion ran stories260K on the CPU backend: $(head -c 80 "$W/run.out" | tr '\n' ' ')" >&2

      # Wrap the user-facing binaries so the iGPU is reachable without a desktop session.  Move each real binary to libexec and put a
      # wrapper of the same name on bin.  The wrapper sets VK_DRIVER_FILES to mesa's Intel (anv) and lavapipe ICDs only when the caller
      # has not set it, then execs the real binary with the original arguments.  No store path is hardcoded in a moving location: it is
      # mesa's own (a build dep), baked once at build time.
      icdIntel=${mesa}/share/vulkan/icd.d/intel_icd.x86_64.json
      icdLvp=${mesa}/share/vulkan/icd.d/lvp_icd.x86_64.json
      [ -f "$icdIntel" ] || { echo "FATAL: no mesa Intel ICD at $icdIntel" >&2; exit 1; }
      [ -f "$icdLvp" ] || { echo "FATAL: no mesa lavapipe ICD at $icdLvp" >&2; exit 1; }
      install -d "$out/libexec"
      for b in llama-cli llama-completion llama-server llama-bench llama-quantize; do
        ${coreutils}/bin/mv "$out/bin/$b" "$out/libexec/$b"
        ${coreutils}/bin/cat > "$out/bin/$b" <<WRAPPER
#!${bash}/bin/bash
# Default the Vulkan ICD to mesa's anv (Iris Xe) plus lavapipe, unless the caller already chose one.
if [ -z "\''${VK_DRIVER_FILES:-}" ] && [ -z "\''${VK_ICD_FILENAMES:-}" ]; then
  export VK_DRIVER_FILES="$icdIntel:$icdLvp"
fi
exec "$out/libexec/$b" "\$@"
WRAPPER
        chmod 0555 "$out/bin/$b"
      done
      # The wrapper must set VK_DRIVER_FILES when the caller set neither VK var, and must leave a caller's choice alone.  Prove the guard
      # on a throwaway wrapper whose target just prints the variable, so the check does not depend on llama-cli's own startup.
      cat > "$W/echovk" <<ECHO
#!${bash}/bin/bash
echo "\''${VK_DRIVER_FILES:-UNSET}"
ECHO
      chmod 0555 "$W/echovk"
      cat > "$W/wrap" <<WRAP
#!${bash}/bin/bash
if [ -z "\''${VK_DRIVER_FILES:-}" ] && [ -z "\''${VK_ICD_FILENAMES:-}" ]; then
  export VK_DRIVER_FILES="$icdIntel:$icdLvp"
fi
exec "$W/echovk" "\$@"
WRAP
      chmod 0555 "$W/wrap"
      v=$(${bash}/bin/bash -c 'unset VK_DRIVER_FILES VK_ICD_FILENAMES; exec "$1"' _ "$W/wrap")
      [ "$v" = "$icdIntel:$icdLvp" ] || { echo "FATAL: wrapper did not default VK_DRIVER_FILES (got [$v])" >&2; exit 1; }
      keep=$(VK_DRIVER_FILES=/keep/this.json "$W/wrap")
      [ "$keep" = /keep/this.json ] || { echo "FATAL: wrapper overrode a caller's VK_DRIVER_FILES (got [$keep])" >&2; exit 1; }
      # The installed wrappers name the real binary in libexec and the mesa ICDs.
      for b in llama-cli llama-completion llama-server llama-bench llama-quantize; do
        [ -x "$out/libexec/$b" ] || { echo "FATAL: real $b not in libexec" >&2; exit 1; }
        grep -q "exec .$out/libexec/$b" "$out/bin/$b" || { echo "FATAL: $b wrapper does not exec the real binary" >&2; exit 1; }
        grep -q "$icdIntel:$icdLvp" "$out/bin/$b" || { echo "FATAL: $b wrapper lacks the mesa ICD default" >&2; exit 1; }
      done
      echo "CHECK-OK: llama-* wrapped to default VK_DRIVER_FILES to mesa anv+lvp" >&2
    '';
  };
}
