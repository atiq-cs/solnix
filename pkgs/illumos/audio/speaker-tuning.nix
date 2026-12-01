# audio/speaker-tuning.nix -- the tools behind services.pipewire.speakerTuning: a laptop's Dolby DAX3 speaker tuning, read from
# the owner's own copy of the vendor driver, as a PipeWire filter-chain. A new file, so no served drv moves; x86 only, as speech.nix.
#
# Nothing here ships a tuning. The XML is Lenovo/Dolby data with no licence to redistribute it, so it never enters this repo, a
# derivation or the cache: the user extracts it from the vendor's download (innoextract) and the converter reads it at login.
#
# Licences: dax2pipewire.py is MIT (Lucacux/thinkpad-dolby-pipewire, copyright 2026 Luca Lombardi; the LICENSE ships in
# share/licenses). innoextract is zlib. Boost is BSL-1.0.
{ mkSrcPkg, world, hostTools, python3, gnupatch, cmake, bash, zlib, bzip2, xz, bzip2Bin }:
let
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in
rec {
  # dax2pipewire 0-unstable-2026-08-16 (MIT): the stdlib-only converter, from a DAX3 tuning XML to a filter-chain sink made of
  # PipeWire's builtin filters (linear, bq_peaking, bq_highpass/lowpass/lowshelf/highshelf). Upstream's script with
  # ./patches/dax2pipewire-1304887b-solnix.patch:
  #   * the 20-band target is the audio optimizer per channel (gain_l/gain_r or ch_00/ch_01; zero when audio-optimizer-enable is 0)
  #     plus the profile's IEQ voicing at ieq-amount percent (stte/speaker-tuning-to-easyeffects' reading). Upstream used the
  #     optimizer alone.
  #   * the band gains are solved so the cascade passes through the table at every band centre. Upstream set each band to its
  #     table value, and overlapping bands summed past it (its README: +8 dB in the table, +11.67 dB measured).
  #   * the speaker PEQ (bells, shelves, order-N high/low-pass as Butterworth sections) follows the bands. Upstream dropped it.
  #   * the sink names its target with target.object (WirePlumber 0.5's key) and sits above the hardware sink's priority, so
  #     it is the default sink until the user picks another.
  # and ./patches/dax2pipewire-solnix-loudness.patch: --loudness <so> (with --loudness-control name=value) ends the chain with
  # solnix's leveller and limiter (./solnix-loudness.nix), fed by both channels' last stage, for services.pipewire.loudness.
  # The check converts ./tests/synthetic-dax3.xml (every value invented) and compares the conf's band gains with the dump's.
  dax2pipewire = mkSrcPkg {
    pname = "dax2pipewire"; version = "0-unstable-2026-08-16";
    src = { url = "https://codeload.github.com/Lucacux/thinkpad-dolby-pipewire/tar.gz/1304887b762ab202d8f5a1d6ab847986e82a0889";
            sha256 = "be2d601bae14429938a1102c5805a6bc263928a4820e6689f56e366608e506e9"; };
    deps = [ world ]; nativeTools = [ python3 gnupatch bash ] ++ hostTools;
    build = ''
      patch -p1 < ${./patches/dax2pipewire-1304887b-solnix.patch}
      patch -p1 < ${./patches/dax2pipewire-solnix-loudness.patch}
      export PYTHONDONTWRITEBYTECODE=1
      mkdir -p "$out/bin" "$out/lib/dax2pipewire" "$out/share/licenses/dax2pipewire"
      cp scripts/dax2pipewire.py "$out/lib/dax2pipewire/"
      cp LICENSE "$out/share/licenses/dax2pipewire/"
      # a store bash that runs the store python (gate B9), as meson's wrapper (desktop/gtk/tools.nix)
      printf '#!${bash}/bin/bash\nexport PYTHONDONTWRITEBYTECODE=1\nexec ${python3}/bin/python3 %s/lib/dax2pipewire/dax2pipewire.py "$@"\n' \
        "$out" > "$out/bin/dax2pipewire"
      chmod +x "$out/bin/dax2pipewire"
      "$out/bin/dax2pipewire" ${./tests/synthetic-dax3.xml} --sink test_sink -o "$W/t.conf"
      ${chk ''grep -c "label = bq_" "$W/t.conf"'' "^46$"}
      ${chk ''grep -E "name = l_13 .*bq_peaking.*Freq. = 2500 " "$W/t.conf"'' "Gain. = 1\\.77"}
      ${chk ''grep -E "name = r_2[0-9] .*bq_highpass" "$W/t.conf" | wc -l'' "^ *2$"}
      ${chk ''"$out/bin/dax2pipewire" ${./tests/synthetic-dax3.xml} --profile game --dump'' "no profile .game.; file has: dynamic, music"}
      ${chk ''"$out/bin/dax2pipewire" "$W/none.xml" --dump'' "none.xml: cannot read the tuning: .Errno 2. No such file"}
      "$out/bin/dax2pipewire" ${./tests/synthetic-dax3.xml} --sink test_sink --loudness /l.so --loudness-control target=-16 \
        -o "$W/tl.conf"
      ${chk ''grep -c -E "output = .[lr]_22:Out. input = .loudness:In [LR]." "$W/tl.conf"'' "^2$"}
      ${chk ''grep -E "^ *outputs = " "$W/tl.conf"'' "outputs = \\[ .loudness:Out L. .loudness:Out R. \\]"}
      ${chk ''"$out/bin/dax2pipewire" ${./tests/synthetic-dax3.xml} --sink x --loudness /l.so --loudness-control target=x'' "wants NAME=NUMBER"}
    '';
  };

  # Boost 1.88.0 (BSL-1.0): the libraries innoextract links. nixpkgs pins innoextract to boost188 (1.89 dropped the cmake bits it
  # finds Boost with, dscharrer/innoextract#199). Solnix's other boosts lack its components: 1.86 has context only and 1.89 is
  # built without filesystem, program_options and iostreams' codecs. The b2 steps, the solaris SONAME edit and the out/dev split
  # (no cmake package: its files would name dev and out by relative paths) are nix234-deps.nix's boost189's; iostreams gets zlib
  # and bzip2 (innoextract's zlib and bzip2 chunks; lzma it reads with liblzma itself).
  boost188 = mkSrcPkg {
    pname = "boost"; version = "1.88.0"; docOutputs = [ "dev" ];
    src = { url = "https://archives.boost.io/release/1.88.0/source/boost_1_88_0.tar.bz2";
            sha256 = "46d9d2c06637b219270877c9e16155cbd015b6dc84349af064c088e9b5b12f7b"; };
    deps = [ zlib bzip2 ]; nativeTools = [ bzip2Bin ] ++ hostTools;
    build = ''
      f=tools/build/src/tools/gcc.jam
      a='    toolset.flags gcc.link OPTIONS <target-os>solaris : -mimpure-text ;'
      [ "$(grep -cxF -- "$a" $f)" = 1 ] || { echo "FATAL: gcc.jam solaris anchor" >&2; exit 1; }
      sed -i "s|^$a\$|&\n    toolset.flags gcc.link HAVE_SONAME <target-os>solaris : \"\" ;\n    toolset.flags gcc.link SONAME_OPTION <target-os>solaris : -h ;|" $f
      [ "$(grep -c 'SONAME_OPTION <target-os>solaris : -h' $f)" = 1 ] || { echo "FATAL: gcc.jam SONAME edit" >&2; exit 1; }
      # b2's engine build runs `g++` by name (nix-src.nix's boost says why): the builder's wrappers, for this step only.
      mkdir -p "$W/b2bin"; ln -sf "$(command -v $CXX)" "$W/b2bin/g++"; ln -sf "$(command -v $CC)" "$W/b2bin/gcc"
      L=iostreams,filesystem,date_time,system,program_options
      PATH="$W/b2bin:$PATH" ./bootstrap.sh --with-toolset=gcc --with-libraries=$L >&2
      echo "using gcc : solnix : $(command -v $CXX) ;" > user-config.jam
      ./b2 --user-config=user-config.jam toolset=gcc-solnix $(echo ,$L | sed 's/,/ --with-/g') \
        -sZLIB_INCLUDE=${zlib}/include -sZLIB_LIBPATH=${zlib}/lib/amd64 -sBZIP2_INCLUDE=${bzip2}/include \
        -sBZIP2_LIBPATH=${bzip2}/lib/amd64 -sNO_LZMA=1 -sNO_ZSTD=1 variant=release link=shared threading=multi \
        runtime-link=shared address-model=64 architecture=x86 abi=sysv binary-format=elf target-os=solaris \
        --prefix="$out" --libdir="$out/lib/amd64" --includedir="$dev/include" --no-cmake-config -j''${NIX_BUILD_CORES:-8} install >&2
      # every library names itself, and no NEEDED is a path (the defect the gcc.jam edit fixes)
      for l in "$out"/lib/amd64/libboost_*.so.1.88.0; do
        n=$(basename "$l")
        "$IB/elfdump" -d "$l" | awk '$2 == "SONAME" {print $4}' | grep -qx "$n" || { echo "FATAL: $n has no SONAME $n" >&2; exit 1; }
        ! "$IB/elfdump" -d "$l" | awk '$2 == "NEEDED" {print $4}' | grep / || { echo "FATAL: $n NEEDs a path" >&2; exit 1; }
      done
      for c in iostreams filesystem date_time system program_options; do
        [ -f "$out/lib/amd64/libboost_$c.so.1.88.0" ] || { echo "FATAL: no libboost_$c" >&2; exit 1; }
      done
      "$IB/elfdump" -d "$out/lib/amd64/libboost_iostreams.so.1.88.0" | grep -q "NEEDED.*libbz2" || { echo "FATAL: iostreams without bzip2" >&2; exit 1; }
    '';
  };

  # innoextract 1.9-unstable-2025-02-06 (zlib): unpacks Inno Setup installers, such as Lenovo's audio driver package, without
  # running them. nixpkgs' version and pin (its last release, 1.9, predates cmake 4), on boost188 and xz. Boost through cmake's
  # FindBoost (policy CMP0167 OLD, the switch innoextract's CMakeLists offers) and boost188's split dirs; the headers are build-only
  # and mapped out of the DWARF, as nix234.nix does. The checks: --version, and a non-installer is refused.
  innoextract = let boostH = boost188.dev; in mkSrcPkg {
    pname = "innoextract"; version = "1.9-unstable-2025-02-06";
    src = { url = "https://github.com/dscharrer/innoextract/archive/6e9e34ed0876014fdb46e684103ef8c3605e382e.tar.gz";
            sha256 = "4d885b27e452dcb137a9d97736b19478447f172bcfed1aa98d80138e9a4c08ae"; };
    deps = [ world boost188 xz zlib bzip2 ]; buildOnlyRefs = [ boostH ]; nativeTools = [ cmake ] ++ hostTools;
    build = ''
      export CXXFLAGS="-isystem ${boostH}/include -fmacro-prefix-map=${boostH}=/build/boost -fdebug-prefix-map=${boostH}=/build/boost"
      cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_C_COMPILER="$CC" -DCMAKE_CXX_COMPILER="$CXX" \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_SKIP_RPATH=ON -DUSE_LTO=OFF -DUSE_LDGOLD=OFF -DCMAKE_POLICY_DEFAULT_CMP0167=OLD \
        -DBOOST_INCLUDEDIR=${boostH}/include -DBOOST_LIBRARYDIR=${boost188}/lib/amd64 -DBoost_NO_SYSTEM_PATHS=ON >&2
      grep -q "^Boost_INCLUDE_DIR:PATH=${boostH}/include" _b/CMakeCache.txt || { echo "FATAL: not the store boost" >&2; exit 1; }
      cmake --build _b -j''${NIX_BUILD_CORES:-4} >&2; cmake --install _b >&2
      ${chk ''"$out/bin/innoextract" --version'' "innoextract 1\\.10-dev"}
      ${chk ''"$out/bin/innoextract" --list "$out/bin/innoextract"'' "Not a supported Inno Setup installer"}
    '';
  };
}
