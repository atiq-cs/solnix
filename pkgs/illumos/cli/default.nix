# cli/ -- the maintainer's headless CLI set (the maintainer's home.packages) as solnix
# derivations: C/autotools on mk-src-pkg (./c-*.nix), Rust on cargoPkg (../cargo.nix,
# ./rust.nix), Go on a from-source go1.4 -> current chain (./go.nix, ./go-tools.nix).
{ base, world, graphics, cargoPkg ? null, goChain ? null, shared ? { }, gtkMeson ? null, tinymesa ? null }:   # shared: one readline from the caller (aarch64 final)
# cargoPkg/goChain null (aarch64: no Rust or Go illumos/aarch64 target upstream) drops those tiers.
let
  # base = srcPkgs (base-src.nix): mkSrcPkg, zlib, openssl, ncurses, coreutils, ... and nixChain.
  args = { inherit base world graphics; inherit (base) mkSrcPkg zlib openssl ncurses libiconv pkgconf nixChain hostTools; };
  # remove-references-to for text files (Config.pm, _sysconfigdata, generated scripts): the
  # gate proto and the compiler are build-time only; a hash left in a text file would pull
  # ~400 MB into the runtime closure (the ELF guard in mk-src-pkg only sees ELFs).
  # Also: the builder's temporary cc/c++ wrappers ($W/cc64) recorded as CC become plain gcc/g++.
  scrub = ''
    grep -rlF "$W/c" "$out" 2>/dev/null | while read -r f; do
      [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] && continue
      chmod u+w "$f"; sed -i "s@$W/cc64@gcc@g; s@$W/c++64@g++@g" "$f"
    done
    for x in "$gate" "$gcc"; do h=$(basename "$x" | cut -c1-32)
      grep -rlF "$h" "$out" 2>/dev/null | while read -r f; do
        [ "$(od -An -tx1 -N4 "$f" | tr -d ' \n')" = 7f454c46 ] && continue
        chmod u+w "$f"; LC_ALL=C sed -i "s/$h/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" "$f"
      done
    done
  '';
  # gnulib in GNU tarballs declares getlocalename_l non-const (base-src.nix gnuTool).
  gnulibFix = ''
    for f in $(find . \( -name 'localename*.[ch]' -o -name 'getlocalename_l*.[ch]' -o -name 'setlocale_null*.c' \)); do
      sed -i 's/extern char \* *getlocalename_l/extern const char *getlocalename_l/;s/^char \* *getlocalename_l/const char *getlocalename_l/' "$f"
    done
  '';
  dropDocs = ''find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true'';
  # fail the build unless <cmd> prints <regex> (the brief's in-build --version check)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  # NixOS's autoreconfHook: `autoreconf -fi` on the served store autotools (autoconf, automake, libtool, m4, perl), ACLOCAL_PATH from every
  # PATH entry's and dep's share/aclocal (what NixOS's setup hooks collect), so no host /usr/share/aclocal is read. A recipe puts
  # autoreconfTools in nativeTools and runs ${autoreconf} before ./configure (a tag tarball without a generated configure).
  autoreconfTools = [ c4.autoconf c4.automake c4.libtool c1.gnum4 c4.perl ];
  autoreconf = ''
    _acl=""
    for _d in $(echo "$PATH" | tr ':' ' ') $depsArg $linkDepsArg; do _d=''${_d%/bin}; _d=''${_d%/sbin}
      if [ -d "$_d/share/aclocal" ]; then _acl="$_acl:$_d/share/aclocal"; fi
    done
    # main's served libtool 2.5.4 ships bin/libtoolize without its exec bit (mk-src-pkg's x86 de-bake rewrites text files with sed > f.btfix
    # && mv, a new 0644 file; WAVE7-NOTES "stdenv"): run it through the shell, as autoreconf's LIBTOOLIZE allows
    ACLOCAL_PATH="''${_acl#:}" LIBTOOLIZE="$BASH ${c4.libtool}/bin/libtoolize" autoreconf -fi >&2
  '';
  h = args // { inherit scrub gnulibFix dropDocs chk autoreconfTools autoreconf; };
  c1 = import ./c-base.nix (h // { inherit shared; inherit (c5) gnupatch; });   # gnupatch: flex's fae57c41b4 (gnupatch's closure has no flex)
  c2 = import ./c-net.nix (h // { inherit (c1) readline; }) // c15;   # c15: on this line, so the lines other lanes edit stay main's
  # qnew7: autotools/meson leaves of the x86 queue (a new file, so no served drv moves); x86 only, as c11
  c15 = if gtkMeson == null then { } else import ./c-qnew7.nix (h // { inherit (c5) gnupatch python3; inherit (c4) perl libtool;
    inherit (c1) gnum4 readline; inherit (c9) lzo; inherit (c3) bzip2-bin; inherit gtkMeson; });
  c3 = import ./c-gnupg.nix (h // { inherit (c1) readline; });
  c4 = import ./c-big.nix (h // { inherit (c1) readline gnum4; inherit (c2) sqlite; inherit (c5) gnupatch; });   # gnupatch: perl's no-sys-dirs (no perl in its closure)
  c5 = import ./c-dev.nix (h // { inherit (c1) readline gnum4; inherit (c2) sqlite; inherit (c4) perl; });
  c6 = import ./c-mail.nix (h // { inherit (c1) readline; inherit (c4) perl; inherit (c5) cmake gdbm; }) // c14;   # c14: on this line, so the `in` line other lanes edit stays main's
  # qnew8: cmake leaves of the x86 queue (a new file, so no served drv moves); x86 only, as c11
  c14 = if gtkMeson == null then { } else import ./c-qnew8.nix (h // { inherit (c5) cmake gnupatch; inherit (c4) perl;
    inherit (c1) flex bison; inherit (c9) utf8cpp gtest; inherit gtkMeson; });
  # recipes2: tools/libraries solnix lacked (a new file, so no served drv moves)
  c7 = import ./c-recipes2.nix (h // { inherit (c1) readline gnum4; inherit (c4) perl; inherit (c5) cmake python3; inherit (c3) libgpg-error libassuan bzip2-bin; });
  # libdb 2026.10.7.2 (+ the berkeleydb alias): Oracle Berkeley DB 5.3.28's replacement (libdb1, security)
  c8 = import ./c-libdb.nix (h // { inherit (c5) python3; inherit (c7) tcl; }) // cqd // c13;   # cqd, c13: on this line, so the `in` line other lanes edit stays main's
  # qnew6: idle1's ranked leaves #21-#40 (a new file, so no served drv moves); x86 only, as c11
  c13 = if gtkMeson == null then { } else import ./c-qnew6.nix (h // { inherit (c5) cmake python3 gnupatch; inherit (c4) perl libtool;
    inherit (c1) flex bison autoconf-archive; inherit (c9) libogg check gtest; inherit (c10) uthash netsurf-buildsystem libparserutils libzen;
    inherit gtkMeson; });
  # qdeps: the shared image/messaging/XSLT/Lua leaves the x86 queue's names wait on (a new file, so no served drv moves); x86 only, as c10
  cqd = if gtkMeson == null then { } else import ./c-qdeps.nix (h // { inherit (c5) cmake gnupatch; inherit (c9) libdeflate;
    inherit (c10) lerc; inherit (c7) giflib; inherit gtkMeson; });
  # recipes3: libraries the x86 queue has jobs for (a new file, so no served drv moves)
  c9 = import ./c-recipes3.nix (h // { inherit (c5) cmake gnupatch; inherit (c4) perl; }) // cpy // c16 // c17;   # cpy, c16, c17: on this line, so the lines other lanes edit stay main's
  # gpuc1: llama.cpp's Vulkan backend and its shader compiler (a new file, so no served drv moves); x86 only, as c11
  c16 = if gtkMeson == null then { } else import ./c-gpuc1.nix (h // { inherit (c5) cmake python3 gnupatch; inherit (c9) vulkan-headers;
    inherit (c10) spirv-headers vulkan-loader; inherit gtkMeson; });
  # llm1: davros, the maintainer's C LLM engine (a new file, so no served drv moves); x86 only, as c11
  c17 = if gtkMeson == null then { } else import ./c-llm1.nix (h // { inherit gtkMeson; });
  # py1: nixpkgs' Python packaging (../python.nix: the PyPA bootstrap set + buildPythonPackage) and the queue's Python leaves
  # (./py-leaves.nix). New files, so no served drv moves; x86 only, as c11.
  python = import ../python.nix { inherit (base) mkSrcPkg hostTools; inherit (c5) python3 gnupatch; inherit chk; };
  # the bootstrap set under its drv names (nixpkgs': python3.13-<pname>), so generic names (build, wheel) stay free at top level
  cpy = if gtkMeson == null then { } else builtins.listToAttrs (map (n: { name = "python3.13-${n}"; value = python.${n}; })
      [ "flit-core" "installer" "packaging" "pyproject-hooks" "build" "wheel" "setuptools" ])
    // import ./py-leaves.nix { inherit (python) buildPythonApplication setuptools; inherit chk; };
  # recipes4: tools/libraries the x86 queue has jobs for (a new file, so no served drv moves); gtkMeson: x86 only (null drops it)
  c10 = if gtkMeson == null then { } else import ./c-recipes4.nix (h // { inherit (c5) python3; inherit (c5) gnupatch; inherit (c9) libxau libxdmcp libpthread-stubs vulkan-headers libogg check libuv utf8cpp libdeflate libedit popt; inherit (c1) bison; inherit (data) tzdata; inherit (c7) tcl fmt; inherit (c3) bzip2-bin; inherit (c1) gnum4; inherit (c5) cmake; inherit (c4) perl; inherit gtkMeson; }) // cdd3;   # cdd3: on this line, so the lines other lanes edit stay main's
  # dd3: VA-API/VDPAU tools from the maintainer's nix-config (a new file, so no served drv moves); x86 only, as c10
  cdd3 = if gtkMeson == null then { } else import ./c-dd3.nix (h // { inherit (c5) python3 gnupatch; inherit (c3) bzip2-bin; inherit gtkMeson;
    inherit (c9) libxau libxdmcp; inherit (c10) libx11 libxext libxfixes libxcb libvdpau; });
  # qalias: the queue's nixpkgs variant attrs under their own pnames (a new file, so no served
  # drv moves; aarch64 gets them too, unused there)
  cqa = import ./c-qalias.nix (h // { inherit (c5) cmake gnupatch; inherit (c7) gmp6; inherit (c3) bzip2-bin; nasm = if gtkMeson == null then null else gtkMeson.nasm; });
  # qnew: new recipes for top-level x86 queue names (a new file, so no served drv moves); x86 only, as c10
  c11 = if gtkMeson == null then { } else import ./c-qnew.nix (h // { inherit (c5) cmake python3; inherit (c1) bison gnum4; inherit (c7) fmt;
    inherit (c10) spdlog; inherit (c2) sqlite; inherit gtkMeson; });
  rust = import ./rust.nix { inherit cargoPkg chk; extra = import ./rust-extra.nix h; }
    // import ./rust-rl1.nix { inherit cargoPkg chk; }   # rl1: Rust leaves of the x86 queue (a new file, so no served drv moves)
    // import ./rust-rl2.nix { inherit cargoPkg chk; }   # rl2: more Rust leaves of the x86 queue (a new file, as rl1)
    // import ./rust-nc1.nix { inherit cargoPkg chk; inherit (h) openssl; }   # nc1: Rust tools the maintainer's nix-config uses (a new file)
    // import ./rust-dd1.nix { inherit cargoPkg chk; }   # dd1: more Rust tools the maintainer's nix-config uses (a new file)
    // import ./rust-port1.nix { inherit cargoPkg chk; inherit (base.nixChain) nix; }   # port1: Rust tools of the maintainer's workstation (a new file)
    // import ./rust-maki1.nix { inherit cargoPkg chk; }   # maki1: maki, the maintainer's Rust TUI coding agent (a new file)
    // import ./rshyve.nix (h // { inherit cargoPkg; inherit (c5) gnupatch; });   # rshy1: rshyve + its libtpms (a new file)
  gotools = import ./go-tools.nix { inherit (goChain) goPkg go_1_27; inherit chk; inherit (c5) python3; } // import ./go-c1.nix { inherit (goChain) goPkg go_1_27; inherit chk; inherit (c5) python3; }
    // import ./go-recipes2.nix { inherit (goChain) goPkg; inherit chk; }
    // import ./go-recipes3.nix { inherit (goChain) goPkg; inherit chk; }   # recipes3 (a new file: no served drv moves)
    // import ./go-gl1.nix { inherit (goChain) goPkg go_1_27; inherit chk; }   # gl1: Go queue leaves (a new file: no served drv moves)
    // import ./go-gl2.nix { inherit (goChain) goPkg go_1_27; inherit chk; inherit (c5) python3; }   # gl2: more Go queue leaves (a new file)
    // import ./go-gl3.nix { inherit (goChain) goPkg go_1_27; inherit chk; inherit (c5) python3; }   # gl3: Go tier-B queue leaves (a new file)
    // import ./go-nc1.nix { inherit (goChain) goPkg go_1_27; inherit chk; inherit (c5) python3; }   # nc1: Go tools the maintainer's nix-config uses (a new file)
    // import ./go-zones2.nix { inherit (goChain) goPkg; inherit chk; }   # zones2: the docker CLI + solnix-dockerd (a new file)
    // import ./go-dd1.nix { inherit (goChain) goPkg go_1_27; inherit chk; }   # dd1: Go tools the maintainer's nix-config uses (a new file)
    // import ./go-lsp1.nix { inherit (goChain) goPkg go_1_27; inherit chk; }   # lsp1: sqls for the maintainer's neovim (a new file)
    // import ./go-tools2.nix { inherit (goChain) goPkg go_1_27; inherit chk; };   # tools2: home tools the laptop lacked (a new file)
  # qnew5: idle1's ranked leaves (a new file, so no served drv moves); x86 only, as c11
  c12 = if gtkMeson == null then { } else import ./c-qnew5.nix (h // { inherit (c5) cmake python3 gnupatch; inherit (c4) perl; inherit (ti) texinfo;
    inherit (c10) lzip; inherit (c7) groff; inherit gtkMeson; });
  data = import ./data.nix h // c11 // c12 // cdd1 // cdd1e // cdd1net // cdd1p // cborg1 // cddf1p // cdd1n // cdd1b // ca6 // cport1 // cport3 // crq2 // crq3;   # c11, c12, cdd1, cdd1e, cdd1net, cdd1p, cborg1, cddf1p, cdd1n, cdd1b, ca6, cport1, cport3, crq2, crq3: on this line, so the `in` line other lanes edit stays main's
  # rq2: the recipes2 lane's data/install leaves of the x86 queue (a new file, so no served drv moves); x86 only, as c11
  crq2 = if gtkMeson == null then { } else import ./c-rq2.nix (h // { inherit (c5) python3; inherit gtkMeson; });
  # rq3: the recipes2 lane's C/C++ tool leaves of the x86 queue (a new file, so no served drv moves); x86 only, as c11
  crq3 = if gtkMeson == null then { } else import ./c-rq3.nix (h // { inherit (c3) bzip2-bin; });
  # port1: C tools of the maintainer's workstation (a new file, so no served drv moves); x86 only, as c11
  cport1 = if gtkMeson == null then { } else import ./c-port1.nix (h // { inherit (c5) gnupatch; inherit (c4) perl; inherit (c1) readline bison gnum4;
    inherit (capp2) icu4c; inherit (ca6) lz4; inherit (import ./data.nix h) tzdata; inherit (cqd) lua5_4 libwebp libtiff; inherit (c10) unzip;
    inherit (c3) bzip2-bin; inherit gtkMeson; });
  # port3: OCaml and unison of the maintainer's workstation (a new file, so no served drv moves); x86 only, as c11
  cport3 = if gtkMeson == null then { } else import ./c-port3.nix (h // { inherit (c5) gnupatch; });
  # a6: small C leaves both the x86 and aarch64 queues have jobs for (a new file, so no served drv moves); x86 here, aarch64 through
  # its cliQ (non-null gtkMeson, for c10's lzip)
  ca6 = if gtkMeson == null then { } else import ./c-a6.nix (h // { inherit (c5) cmake gnupatch; inherit (c4) perl automake; inherit (c10) lzip;
    inherit (c3) bzip2-bin; });
  # dd1: more C tools (a new file, so no served drv moves); x86 only, as c11
  cdd1b = if gtkMeson == null then { } else import ./c-dd1b.nix (h // { inherit (c5) cmake gnupatch python3; inherit (c10) yyjson; });
  # dd1: neovim (a new file, so no served drv moves); x86 only, as c11
  cdd1n = if gtkMeson == null then { } else import ./c-dd1-nvim.nix (h // { inherit (c5) cmake gnupatch; inherit (c9) libuv; inherit (c10) utf8proc; });
  # dd1: Python applications + their libraries (a new file, so no served drv moves); x86 only, as cpy. Libraries under nixpkgs' drv names.
  pdd1 = import ./py-dd1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools flit-core packaging wheel; inherit chk;
    inherit (base.nixChain) cacert; };
  cdd1p = if gtkMeson == null then { } else let p = pdd1; apps = [ "git-filter-repo" "s3cmd" "tldr" "nixpkgs-review" "httpie" "pipx" "urlscan" ]; in
    builtins.listToAttrs (map (n: { name = if builtins.elem n apps then n else "python3.13-${n}"; value = p.${n}; }) (builtins.attrNames p))
    // ctg1 // cport1p;
  # clitools1: borgbackup + its Cython/msgpack (C-ext deps lz4/zstd/xxhash/openssl); a new file, so no served drv moves; x86 only, as cdd1p
  cborg1 = if gtkMeson == null then { } else let
      p = import ./py-borg1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools wheel packaging; inherit chk;
        inherit (pdd1) setuptools-scm; inherit (base) openssl; inherit (base.nixChain) zstd; inherit (ca6) lz4; inherit (c5) xxhash; };
    in builtins.listToAttrs (map (n: { name = if n == "borgbackup" then n else "python3.13-${n}"; value = p.${n}; }) (builtins.attrNames p));
  # ddf1: huggingface-hub (the `hf` CLI) + the pure-Python library tree it needs (httpx/typer/fsspec stacks; a new
  # file, so no served drv moves); x86 only, as cdd1p.  tqdm/pyyaml come from the py-tools2 library set, the rest from pdd1.
  cddf1p = if gtkMeson == null then { } else let
      ptools2 = import ./py-tools2.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools flit-core wheel; inherit chk;
        inherit (c5) python3; inherit world; inherit (cport1) postgresql;
        dd1 = pdd1; port1 = import ./py-port1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools packaging wheel;
          inherit chk world; inherit (c5) python3; dd1 = pdd1; inherit (c1) file; inherit (base) less; }; };
      p = import ./py-ddf1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools flit-core wheel packaging; inherit chk;
        inherit (pdd1) filelock typing-extensions hatchling hatch-vcs setuptools-scm click rich certifi idna; inherit (ptools2) tqdm pyyaml; };
    in builtins.listToAttrs (map (n: { name = if n == "huggingface-hub" then n else "python3.13-${n}"; value = p.${n}; }) (builtins.attrNames p));
  # port1: Python tools of the maintainer's workstation and their libraries (a new file, so no served drv moves); x86 only, as cdd1p
  cport1p = let p = import ./py-port1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools packaging wheel; inherit chk world;
      inherit (c5) python3; dd1 = pdd1; inherit (c1) file; inherit (base) less; }; apps = [ "trash-cli" "ranger" ]; in
    builtins.listToAttrs (map (n: { name = if builtins.elem n apps then n else "python3.13-${n}"; value = p.${n}; }) (builtins.attrNames p))
    // ctools2p;
  # tools2: sqlfluff, pgcli and their libraries (./py-tools2.nix, a new file)
  ctools2p = let p = import ./py-tools2.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools flit-core wheel; inherit chk;
      inherit (c5) python3; inherit world; inherit (cport1) postgresql;
      dd1 = pdd1; port1 = import ./py-port1.nix { inherit (python) buildPythonPackage buildPythonApplication setuptools packaging wheel;
        inherit chk world; inherit (c5) python3; dd1 = pdd1; inherit (c1) file; inherit (base) less; }; }; in
    builtins.listToAttrs (map (n: { name = if builtins.elem n [ "sqlfluff" "pgcli" ] then n else "python3.13-${n}"; value = p.${n}; }) (builtins.attrNames p));
  # tg1: tinygrad (a new file, so no served drv moves); x86 only, as cpy
  ctg1 = if tinymesa == null then { } else import ./py-tg1.nix { inherit (python) buildPythonPackage setuptools; inherit (c5) python3; inherit chk tinymesa; };
  # dd1: nettle (and later gnutls + emacs), a new file, so no served drv moves; x86 only, as c11
  cdd1e = if gtkMeson == null then { } else import ./c-dd1-emacs.nix (h // { inherit (c1) gnum4; inherit (c7) gmp6; inherit (c9) libtasn1 libidn2 libunistring;
    inherit (c2) sqlite; inherit (ti) texinfo; });
  # clitools1: mosh (its protobuf/abseil-cpp are c10, x86 only); a new file, so no served drv moves
  cdd1net = if gtkMeson == null then { } else import ./c-dd1-net.nix (h // { inherit (c1) autoconf-archive; inherit (c10) protobuf abseil-cpp; inherit (c4) perl; inherit (base) openssh; });
  # dd1: C and script tools of the maintainer's nix-config (a new file, so no served drv moves); x86 only, as c11
  cdd1 = if gtkMeson == null then { } else import ./c-dd1.nix (h // { inherit (c5) gnupatch; inherit (c4) perl; inherit (c1) readline flex file;
    inherit (cqd) libxslt; inherit (gtkMeson) libpng; inherit (c7) tcl; inherit (ti) texinfo; inherit (c9) jansson; inherit (c3) bzip2-bin; });
  ti = import ./texinfo.nix (h // { inherit (c1) gnum4; inherit (c4) perl; }) // cqa // capp2;   # cqa, capp2: on this line, so the `in` line other lanes edit stays main's
  # app2: the libraries under the COSMIC desktop apps (icu4c, libqalculate, libheif, MuPDF; a new file, so no served drv moves); x86 only, as c11
  capp2 = if gtkMeson == null then { } else import ./c-app2.nix (h // { inherit (c5) cmake python3 gnupatch; inherit (c4) perl;
    inherit (c7) gmp6 mpfr; inherit (c1) readline; inherit (c10) dav1d; inherit (cqd) lcms2 openjpeg; inherit gtkMeson; });
  # arch3: rshyve.nix's libtpms (a C library) without the Rust tier, for aarch64; x86 takes it from `rust` above, unchanged
  tpms = { inherit (import ./rshyve.nix (h // { inherit cargoPkg; inherit (c5) gnupatch; })) libtpms; };
in c1 // c2 // c3 // c4 // c5 // c6 // c7 // c8 // c9 // c10 // data // ti // (if cargoPkg == null then tpms else rust) // (if goChain == null then { } else gotools)
