# sparcv9/sv6-pkgs.nix -- the SV6 batch (arch1): the maintainer's CLI set and the installer tools the sparcv9 queue asks for, at
# the queue's versions, on the store-only stdenv as SV5 (./stdenv.nix's mkSrcPkg). Sources, patches and hashes are the served x86
# rows' for the same (pname, version); each recipe is x86's (file named per recipe) without the world and the x86-only flags.
# Inputs are only what sparcv9 serves (SV3..SV5, zlib); configure probes that would find a gate library outside the libc slice are
# pinned off, and mk-src-pkg's closure gate fails any build that still NEEDs one.
{ mkSrcPkg, sv3 }:
let
  inherit (sv3) ncurses;
  dropDocs = ''find "$out/share/doc" "$out/share/info" -delete 2>/dev/null || true'';
  # cli/default.nix's chk: fail the build unless <cmd> prints <regex>
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
in {
  # base-src.nix's less, on SV3's ncurses (its NEEDED check reads the dynamic section with the toolchain's readelf)
  less = mkSrcPkg {
    pname = "less"; version = "679";
    src = { url = "https://www.greenwoodsoftware.com/less/less-679.tar.gz";
            sha256 = "9b68820c34fa8a0af6b0e01b74f0298bcdd40a0489c61649b47058908a153d78"; };
    deps = [ ncurses ];
    build = ''
      ./configure --prefix="$out" --with-regex=posix
      gmake -j2; gmake install
      ${chk ''"$out/bin/less" --version'' "^less 679"}
    '';
  };
  # base-src.nix's jq without oniguruma, but no shared libjq: a libtool relink left bin/jq's RUNPATH naming the build tree's
  # .libs (publish-gate B8, sv9s SV5), and nothing on sparcv9 links libjq. decNumber needs DECLITEND=0 on big-endian (sv9s).
  jq = mkSrcPkg {
    pname = "jq"; version = "1.8.2";
    src = { url = "https://github.com/jqlang/jq/releases/download/jq-1.8.2/jq-1.8.2.tar.gz";
            sha256 = "71b8d6e8f5fe81f6c6d0d110e3892251f6ce76ed095abd315e26e6e1193af3af"; };
    build = ''
      CFLAGS="-O2 -DDECLITEND=0" MAKE=gmake ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-docs --disable-shared \
        --without-oniguruma
      gmake -j2; gmake install
      [ "$(echo '{"a":[1,2]}' | "$out/bin/jq" -c '.a|add')" = 3 ] || { echo "FATAL: jq self-check" >&2; exit 1; }
      [ "$(echo 1.5 | "$out/bin/jq" '. * 2')" = 3 ] || { echo "FATAL: jq decNumber (big-endian) check" >&2; exit 1; }
      ${dropDocs}
    '';
  };
}
