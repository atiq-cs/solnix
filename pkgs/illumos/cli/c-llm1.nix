# cli/c-llm1.nix -- davros (llm1 lane, 2026-12-08): the maintainer's from-scratch C LLM inference engine on the
# libxtc runtime, as a solnix derivation.  One binary, no Python and no third-party runtime library but libxtc,
# which davros vendors as a git submodule (third_party/libxtc) and builds in-tree.  davros already builds and
# passes its tests on illumos (davros/docs/reports/platforms-2026-11-24.md: make test 139 binaries on lixi); this
# packages the CPU engine.  A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as
# c-gpuc1.nix.  Store-only build, with an in-build check that runs real CPU inference on a tiny model.
#
# Reproducibility: davros's `make dist` is the portable build (DIST_MARCH=-march=x86-64-v2 -mtune=generic, with
# AVX2/AVX-512 kernels compiled as separate objects and selected at run time via simd_dispatch), not `make release`
# (which is -march=native and host-specific).  DAVROS_VERSION is passed explicitly: the Makefile derives it from
# `git describe`, and a source tarball has no .git, so without it the binary would report "dev".  The libxtc
# submodule is fetched as its own pinned tarball and unpacked into third_party/libxtc, so the build reads no network.
{ base, mkSrcPkg, world, chk, hostTools, gtkMeson, ... }:
let
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # a Codeberg archive tarball, pinned by sha256 (the pattern c-app2 / c-recipes4 / rust-rl1 already use)
  cb = repo: rev: sha256: { url = "https://codeberg.org/${repo}/archive/${rev}.tar.gz"; inherit sha256; };

  davrosRev = "61658adb7ba29aa4a0f3c769dc926d87e464afd8";
  # the libxtc commit davros's submodule pins at davrosRev (git submodule status third_party/libxtc)
  libxtcRev = "66f7e02c80b7abfaaeb2ab1e7161cbe7f099a8cf";
  davrosVersion = "v0.2.0-1763-g61658adb7";  # the pinned rev's `git describe --tags`, baked into --version
  libxtc = fetch "https://codeberg.org/gregburd/libxtc/archive/${libxtcRev}.tar.gz"
    "f136e5117b479dc6123be433a056a29fd873be938dc142f9658763447d6ab802";
in {
  # davros (MIT): the CPU inference engine.  gmake drives the vendored libxtc's dist/configure (event-ports I/O
  # backend on illumos, --with-accel=no as davros's Makefile sets for SunOS) and then davros itself.  TLS=0 keeps
  # the closure to libc: davros's HTTPS server is optional and would pull OpenSSL.  The in-build check runs
  # `davros --version` (the pinned build id) and a deterministic CPU completion on a 1.2 MB model.
  davros = mkSrcPkg {
    pname = "davros"; version = "0.2.0-unstable-2026-12-08";
    src = cb "gregburd/davros" davrosRev "50a5d836997d82419bdd6ab49bc7dfa7f9ba14877123d8eb0938284271948af3";
    deps = [ world ]; nativeTools = hostTools;
    build = let
      # stories260K (MIT, Andrej Karpathy's tinyllamas, ggml-org/models at a fixed revision): a 1.2 MB llama-arch
      # GGUF.  davros loads it and runs a forward pass (the same model and the same continuation the llama.cpp
      # recipe checks); it is the one c-gpuc1.nix fetches.
      model = fetch "https://huggingface.co/ggml-org/models/resolve/499bc8821c6b12b4e53c5bffcb21ec206f212d81/tinyllamas/stories260K.gguf"
        "270cba1bd5109f42d03350f60406024560464db173c0e387d91f0426d3bd256d";
    in ''
      # davros expects the vendored runtime at third_party/libxtc (its Makefile fails if dist/configure is absent).
      # The tarball's submodule placeholder is an empty directory; unpack libxtc's own tarball into it.
      rmdir third_party/libxtc 2>/dev/null || { echo "FATAL: third_party/libxtc is not the empty submodule dir" >&2; exit 1; }
      mkdir -p third_party/libxtc
      tar xf ${libxtc} -C third_party/libxtc --strip-components=1
      [ -x third_party/libxtc/dist/configure ] || { echo "FATAL: libxtc dist/configure missing after unpack" >&2; exit 1; }

      # Reproducible object order.  The Makefile builds the source list with `find`, whose order follows the
      # filesystem, so the objects reach the final link in an unstable order and the binary's symbol and section
      # layout differs run to run (nix --check fails).  Wrap the two find invocations in make's $(sort ...) so the
      # link input is deterministic.  The sed matches the single quotes around the glob with . to keep this Nix
      # string free of nested single quotes.
      [ "$(grep -cE 'shell find src -name .[*].c. 2>/dev/null' Makefile)" = 1 ] || { echo "FATAL: davros .c find anchor changed" >&2; exit 1; }
      [ "$(grep -cE 'shell find src -name .[*].cpp. 2>/dev/null' Makefile)" = 1 ] || { echo "FATAL: davros .cpp find anchor changed" >&2; exit 1; }
      sed -i -E 's|[$][(]shell find src -name (.[*][.]c.) 2>/dev/null[)]|$(sort $(shell find src -name \1 2>/dev/null))|' Makefile
      sed -i -E 's|[$][(]shell find src -name (.[*][.]cpp.) 2>/dev/null[)]|$(sort $(shell find src -name \1 2>/dev/null))|' Makefile
      [ "$(grep -cE 'sort [$][(]shell find src -name' Makefile)" = 2 ] || { echo "FATAL: davros find-sort patch did not apply to both lines" >&2; exit 1; }

      # The portable build.  CC and CXX are mk-src-pkg's store-gcc wrappers; davros's Makefile detects SunOS and
      # adds -lrt -lsocket -lnsl and __EXTENSIONS__ itself.  TLS=0 so pkg-config is not consulted and OpenSSL stays
      # out of the closure.  DAVROS_VERSION is pinned (no .git in the tarball).
      #
      # UNAME_M=x86_64: illumos `uname -m` reports i86pc, which the Makefile's x86 gate (ISA flag groups, the
      # isa_check TU) tests with `$(filter x86_64 i686,$(UNAME_M))`, so on illumos the AVX2/AVX-512 ISA flags come out
      # empty and the per-ISA kernel TUs (softmax_avx512, vec_dot_avx2, ...) compile to empty objects.  The `dist` build
      # compiles simd_dispatch.c with -DTN_FORCE_DISPATCH_ALL, which references every kernel, so the link then fails
      # with undefined symbols.  (A `release`/`test` build hides this: -march=native makes the compiler predefine
      # __AVX512F__ regardless of the ISA flags.)  Naming the arch x86_64 turns the flags back on.  The override is safe
      # because the Makefile assigns UNAME_M with := and does not mark it override.
      gmake dist -j''${NIX_BUILD_CORES:-4} CC="$CC" CXX="$CXX" TLS=0 DIST_TLS=0 UNAME_M=x86_64 DAVROS_VERSION=${davrosVersion} >&2

      install -d "$out/bin"
      install -m755 davros "$out/bin/davros"

      # The dist binary links no C++ runtime (LDFLAGS_DIST is -static-libstdc++ -static-libgcc), so its closure is
      # libc and friends only.  A libgcc_s/libstdc++ NEEDED would mean the static-link flags did not take.
      /usr/bin/elfdump -d "$out/bin/davros" | grep -qE 'NEEDED.*(libstdc\+\+|libgcc_s)' && { echo "FATAL: davros links a C++ runtime (static-link flags did not take)" >&2; exit 1; }

      # The build id the pinned rev produces.
      ${chk ''"$out/bin/davros" --version'' "^davros ${builtins.replaceStrings [ "." ] [ "\\." ] davrosVersion}$"}

      # A real CPU forward pass on the tiny model.  HOME is the build dir: davros's first-run calibration writes
      # $HOME/.davros and is discarded with the build.  --simd scalar --threads 4 fixes the backend (deterministic
      # independent of the calibration sweep); --temperature 0 is greedy, so the continuation is fixed.  The story
      # goes to stdout; the log and the calibration banner go to stderr, so the text check reads stdout alone.
      export HOME="$W/davros-home"; mkdir -p "$HOME"
      "$out/bin/davros" --model ${model} --prompt "Once upon a time" --max-tokens 16 --temperature 0 \
        --simd scalar --threads 4 --no-update-check > "$W/run.out" 2> "$W/run.err" \
        || { echo "FATAL: davros completion run failed" >&2; tail -8 "$W/run.err" >&2; exit 1; }
      grep -Eq "there was a little girl named Lily" "$W/run.out" \
        || { echo "FATAL: davros: expected story continuation not on stdout" >&2; head -c 400 "$W/run.out" >&2; exit 1; }
      echo "CHECK-OK: davros ran stories260K on the CPU backend: $(grep -Eo 'there was a little girl named Lily[^\"]*' "$W/run.out" | head -c 80)" >&2
    '';
  };
}
