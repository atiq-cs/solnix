# cli/c-app2.nix -- the C/C++ libraries under the COSMIC desktop apps solnix lacked (app2 lane, 2026-11-22), starting with
# icu4c. A new file, so no served drv moves; x86 only (null gtkMeson on aarch64 drops it), as c-qnew.nix. Store-only builds
# (nativeTools), each with an in-build check that runs it on real input. Versions, sources, patches and flags are nixpkgs
# f4a03c0's, pinned by sha256 (equal to nixpkgs' flat hash); where a recipe departs from nixpkgs, the comment says why.
{ mkSrcPkg, world, chk, hostTools, python3, ... }:
let
  # a C (or C++: <compiler> <ext>) test program against the just-installed library: <src> <link flags> (c-qnew5.nix's tprogX)
  tprogX = cc: ext: src: libs: ''
    cat > "$W/t.${ext}" <<'TPROG'
${src}
TPROG
    ${cc} -I"$out/include" "$W/t.${ext}" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
  tprogxx = tprogX ''"$CXX"'' "cc";
  # <file> must hold exactly <n> lines with <fixed string> (the anchor of a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  noBuildDir = ''! grep -rlF "$W/" "$out" 2>/dev/null | grep . || { echo "FATAL: build dir in a shipped file" >&2; exit 1; }'';
in rec {
  # icu4c (Unicode-3.0): ICU 78.3, nixpkgs' `icu` (icu78), autotools from source/, its flags (--disable-debug, no --enable-rpath
  # on illumos) and its postInstall (install-sh/mkinstalldirs out of share/icu). One output: icu-config
  # and the .pc files name $out, as every solnix recipe. config/mh-solaris-gcc is ICU's own illumos/gcc fragment. Python on
  # PATH: configure regenerates data/rules.mk with it (the source tarball's data/in/icudt78l.dat is used, nothing downloads).
  icu4c = mkSrcPkg {
    pname = "icu4c"; version = "78.3";
    src = { url = "https://github.com/unicode-org/icu/releases/download/release-78.3/icu4c-78.3-sources.tgz";
            sha256 = "3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0"; };
    deps = [ world ]; nativeTools = [ python3 ] ++ hostTools;
    build = ''
      cd source
      export PYTHONDONTWRITEBYTECODE=1
      sed -i -e "s|/bin/sh|$BASH|" configure
      # genccode's assembly choice keys on i*86-*-solaris* only, so x86_64-pc-solaris2.11 got none and pkgdata packed the data
      # as C (libicudata then failed to load: genrb "can not initialize ICU", U_INVALID_FORMAT_ERROR, measured). The gcc here
      # uses GNU as (the store binutils), the case ICU's own arm answers with "-a gcc", as on Linux.
      ${anchor "configure" 1 "i*86-*-solaris*)"}
      sed -i 's/^i\*86-\*-solaris\*)$/i*86-*-solaris*|x86_64-*-solaris*)/' configure
      sed -i -e 's|^\(CPPFLAGS = .*\) -I\$(prefix)/include|\1 -I$(includedir)|' config/Makefile.inc.in
      # libicudata links -nodefaultlibs -nostdlib (no crt objects): illumos ld then lays out an ELF whose program headers GNU
      # strip cannot rewrite ("not enough room for program headers", measured; the builder's split-debug strips every ELF).
      # The data library linked as a normal shared object, as nixpkgs does on aarch32 (sed on config/mh-linux there).
      ${anchor "config/mh-solaris-gcc" 1 "LDFLAGSICUDT=-nodefaultlibs -nostdlib"}
      sed -i 's/^LDFLAGSICUDT=-nodefaultlibs -nostdlib$/LDFLAGSICUDT=/' config/mh-solaris-gcc
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-debug --disable-static --disable-samples --disable-tests >&2
      grep -q "^GENCCODE_ASSEMBLY = -a gcc$" icudefs.mk || { echo "FATAL: icu: genccode assembly is not -a gcc" >&2; grep GENCCODE icudefs.mk >&2; exit 1; }
      gmake -j''${NIX_BUILD_CORES} >&2; gmake install >&2
      v=78.3; rm -f "$out/share/icu/$v/install-sh" "$out/share/icu/$v/mkinstalldirs"
      # icu-config is #!/bin/sh but configure measured its ECHO_N (-n) under bash: illumos' sh echo prints "-n 78.3" (measured).
      # Made #!/bin/bash, which the builder's patchShebangs (patch-shebangs.sh) then points at the PATH's store bash, as NixOS.
      ${anchor "\"$out/bin/icu-config\"" 1 "#!/bin/sh"}
      sed -i "1s|^#!/bin/sh$|#!/bin/bash|" "$out/bin/icu-config"
      ${chk ''"$BASH" "$out/bin/icu-config" --version'' "^78\\.3$"}
      [ -f "$out/lib/amd64/libicuuc.so.78" ] && [ -f "$out/lib/amd64/pkgconfig/icu-uc.pc" ] || { echo "FATAL: icu: no libicuuc/icu-uc.pc" >&2; exit 1; }
      ${chk ''"$out/bin/uconv" -f utf-8 -t utf-16be < /dev/null && printf 'Stra\303\237e' | "$out/bin/uconv" -f utf-8 -t utf-8 -x Any-Upper'' "^STRASSE$"}
      ${chk ''printf '\316\261\316\262\316\263' | "$out/bin/uconv" -f utf-8 -t utf-8 -x Greek-Latin'' "^abg$"}
      ${chk ''"$out/bin/icuinfo"'' "name=\"version\">78\\.3<"}
      ${tprogxx ''#include <unicode/unistr.h>
#include <unicode/uversion.h>
#include <iostream>
int main() { icu::UnicodeString s = icu::UnicodeString::fromUTF8("\xc3\x89t\xc3\xa9"); std::string o; s.foldCase().toUTF8String(o);
std::cout << "ok " << U_ICU_VERSION << " " << o << " " << s.length() << std::endl; return 0; }'' "-licuuc -licudata"}
      ${chk ''"$W/t"'' "^ok 78\\.3 été 3$"}
      ${noBuildDir}
    '';
  };
}
