# pkgs.solnix.bhyve-firmware -- bhyve's UEFI firmware (BHYVE_RELEASE.fd, BHYVE_VARS.fd), built from illumos/uefi-edk2
# il-edk2-stable202608-1 (EDK II with the illumos bhyve platform, OvmfPkg/Bhyve/BhyveX64.dsc; BSD-2-Clause-Patent) by its own
# ./build script, with store tools only: gcc 15 (EDK II's ILLGCC toolchain), binutils-ld (GNU ld: EDK II links with
# -melf_x86_64_sol2 and its own linker scripts, which the illumos ld does not take), nasm, GNU make, gnupatch, python3 and bash (BaseTools' #!/usr/bin/env bash wrappers),
# and the world's iasl (ACPICA, the gate's). The source is the release tarball, which carries the submodules (openssl, brotli, ...).
# No prebuilt blobs: the .fd files are the build's own output. FIRMWARE_VER/DATE are pinned (the release's), so the output does
# not depend on the build day. Installed as $out/share/bhyve/firmware/ (the gate's /usr/share/bhyve/firmware layout, bhyve -l).
{ gccWrapper, binutils-ld, nasm, gnumake, gnupatch, python3, bash, coreutils, findutils, gnused, gnugrep, gnutar, xz, world
, system ? "x86_64-solaris" }:
let
  v = "il-edk2-stable202608-1";
  src = import <nix/fetchurl.nix> {
    url = "https://github.com/illumos/uefi-edk2/releases/download/${v}/uefi-edk2-${v}.tar.xz";
    sha256 = "05a5bccb1a6e579bfe9f4c58ec54871d376438b3bc815669a24cedfd17aa8e48"; };
in derivation {
  name = "bhyve-firmware-${v}"; pname = "bhyve-firmware"; version = v;
  inherit system src world;
  builder = "/usr/bin/bash";
  pathGate = ./path-gate.sh;
  PATH = builtins.concatStringsSep ":" ((map (p: "${p}/bin") [ gccWrapper binutils-ld nasm gnumake gnupatch python3 bash coreutils findutils
    gnused gnugrep gnutar xz ]) ++ [ "${world}/usr/sbin" "${world}/usr/bin" ]);
  inherit gccWrapper gnumake gnupatch nasm python3; binutilsLd = binutils-ld;   # a bash name: $binutils-ld would be ${binutils}-ld
  args = [ "-c" ''
    set -eu
    /usr/bin/bash "$pathGate"
    W=$NIX_BUILD_TOP; cd "$W"
    xz -dc "$src" | tar xf -
    cd uefi-edk2-${v}
    # the ILLGCC toolchain names its tools by GCCPATH (ILLGCC_BIN = $GCCPATH/bin/) and G* variables
    mkdir -p "$W/gcc/bin"
    for t in gcc g++ cpp; do ln -s "$gccWrapper/bin/$t" "$W/gcc/bin/$t"; done
    for t in as ar ld objcopy; do ln -s "$binutilsLd/bin/g$t" "$W/gcc/bin/$t"; done
    ln -s "$gnumake/bin/make" "$W/gcc/bin/gmake"
    export PATH="$W/gcc/bin:$PATH" HOME="$W" GCCPATH="$W/gcc" GCC="$W/gcc/bin/gcc" GXX="$W/gcc/bin/g++" GMAKE="$gnumake/bin/make"
    export GPATCH="$gnupatch/bin/patch" GAS="$W/gcc/bin/as" GAR="$W/gcc/bin/ar" GLD="$W/gcc/bin/ld" GOBJCOPY="$W/gcc/bin/objcopy"
    export NASM_PREFIX="$nasm/bin/" PYTHON_COMMAND="$python3/bin/python3" FIRMWARE_VER=${v} FIRMWARE_DATE=10/12/2026
    command -v iasl > /dev/null || { echo "FATAL: no iasl on PATH (the world's usr/sbin)" >&2; exit 1; }
    JOBS=''${NIX_BUILD_CORES:-4}; [ "$JOBS" -gt 0 ] 2>/dev/null || JOBS=4
    JOBS=$JOBS bash ./build RELEASE > "$W/build.log" 2>&1 || { grep -n -e 'error' -e 'Error' "$W/build.log" | head -20 >&2; tail -20 "$W/build.log" >&2; exit 1; }
    F=Build/BhyveX64/RELEASE_ILLGCC/FV
    mkdir -p "$out/share/bhyve/firmware" "$out/share/doc/bhyve-firmware"
    # OmniOS' system/bhyve/firmware names (omnios-build build/bhyve-fw): the code image as BHYVE_RELEASE.fd (bhyve -l
    # bootrom,<it>[,<vars>]), the variable store template as BHYVE_VARS.fd
    for f in BHYVE_CODE.fd BHYVE_VARS.fd; do [ -s "$F/$f" ] || { echo "FATAL: no $F/$f" >&2; exit 1; }; done
    cp "$F/BHYVE_CODE.fd" "$out/share/bhyve/firmware/BHYVE_RELEASE.fd"; cp "$F/BHYVE_VARS.fd" "$out/share/bhyve/firmware/BHYVE_VARS.fd"
    # a firmware volume, not an ELF: the code image starts with the EFI_FIRMWARE_VOLUME_HEADER signature _FVH at offset 40
    [ "$(dd if="$out/share/bhyve/firmware/BHYVE_RELEASE.fd" bs=1 skip=40 count=4 2> /dev/null)" = _FVH ] \
      || { echo "FATAL: BHYVE_RELEASE.fd has no _FVH signature" >&2; exit 1; }
    cp License.txt OvmfPkg/Bhyve/License.txt "$out/share/doc/bhyve-firmware/" 2> /dev/null || cp License.txt "$out/share/doc/bhyve-firmware/"
    echo "bhyve-firmware: $(ls -l "$out"/share/bhyve/firmware | awk 'NR>1 {print $NF, $5}' | tr '\n' ' ')" >&2
  '' ];
}
