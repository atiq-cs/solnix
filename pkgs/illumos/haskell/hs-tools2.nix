# haskell/hs-tools2.nix -- nixfmt for the maintainer's floki home (lane tools2, 2026-12-02), as ./hs-dd1.nix: the Hackage
# libraries it needs beyond hs-dd1's set, on ../haskell/haskell-pkg-dd1.nix. Versions, sha256s and metadata revisions are
# nixpkgs 7f81d69's hackage-packages.nix; hsDeps are each package's library + executable Haskell deps there. Each library's
# check is that its package conf registered. A new file, so no served drv moves.
{ hsPkg, dd1, tools, diffutils, bash }:   # dd1: hs-dd1.nix's set; tools: hostfixTools (store coreutils on PATH for the
# wrapper's builder); diffutils, bash: nixfmt's test.sh runs on bash and `diff --color --unified` (GNU diff)
let
  conf = n: ''ls "$out"/lib/ghc-*/lib/package.conf.d/${n}-[0-9]*.conf > /dev/null'';
  inherit (dd1) hashable scientific prettyprinter prettyprinter-ansi-terminal optparse-applicative;
  hs = rec {
  parser-combinators = hsPkg { pname = "parser-combinators"; version = "1.3.1"; sha256 = "1gs0yz7qw5j4w06pfpaiaingr6873znkkrs2m4izrw4xiz1nql4w";
    check = conf "parser-combinators"; };
  cmdargs = hsPkg { pname = "cmdargs"; version = "0.10.22"; sha256 = "1vwvdszal6clkvsqd1amcap8wy3cp19x8qmhgc1i7kwmhxzjxcdq";
    check = conf "cmdargs"; };
  file-embed = hsPkg { pname = "file-embed"; version = "0.0.16.0"; sha256 = "05glld1cy9yx2g1xlbkl4bpdf18j8l2kj5nxgiamaqwkzwp6f62z";
    check = conf "file-embed"; };
  safe-exceptions = hsPkg { pname = "safe-exceptions"; version = "0.1.7.4"; sha256 = "1xhyljfvf1zpr7gpi9xgqmi9xsiv5vcjz52gz65zyq4v1kaxhl9w";
    revision = { r = 1; sha256 = "1laifqnsvli7x74asal5l4qhsvgvc6hycjqmrg7qmmabsldjddwb"; };
    check = conf "safe-exceptions"; };
  case-insensitive = hsPkg { pname = "case-insensitive"; version = "1.2.1.0"; sha256 = "01p40hfjyldfds5jg6vlvvn3ihs4ki63xn6fh8yzngaz1izc2v99";
    hsDeps = [ hashable ];
    check = conf "case-insensitive"; };
  megaparsec = hsPkg { pname = "megaparsec"; version = "9.7.0"; sha256 = "15zc66lplq5382wayigcw9kql08nvp9403a8f9xaw85z4lv45vdr";
    revision = { r = 1; sha256 = "0f3ys1k834924w5fhcixdxjlpzk3gvfn3j8wwnaliyvb2r5sdbsh"; };
    hsDeps = [ case-insensitive parser-combinators scientific ];
    check = conf "megaparsec"; };
  pretty-simple = hsPkg { pname = "pretty-simple"; version = "4.1.4.0"; sha256 = "07xf5nz14ra724c46ql1y5i7ifmwn8l4pcbmpk17kfkvk1fall9s";
    hsDeps = [ prettyprinter prettyprinter-ansi-terminal optparse-applicative ];
    check = conf "pretty-simple"; };
  };
  # nixfmt 1.4.0 (MPL-2.0), the official Nix formatter, from its GitHub release (nixpkgs' pkgs/by-name/ni/nixfmt: not on
  # Hackage at this version; nixpkgs' jailbreak, i.e., its bounds, are kept because they hold here). Built as a Hackage
  # package from the tag tarball (its unpacked tree's NAR hash = nixpkgs' src hash, measured). Check: upstream's own
  # test/test.sh, as upstream's CI runs it (the correct/, invalid/ and diff/ fixtures), less its shellcheck self-check.
  nixfmtLib = hsPkg { pname = "nixfmt"; version = "1.4.0"; sha256 = "adc9a3174fe18333b6de5829f4b663a2736d6d78450e1f19270fc994b38a49aa";
    url = "https://codeload.github.com/NixOS/nixfmt/tar.gz/refs/tags/v1.4.0";
    hsDeps = with hs; [ megaparsec parser-combinators pretty-simple scientific cmdargs file-embed safe-exceptions ];
    toolDeps = [ diffutils bash ];
    check = ''cd "$W/nixfmt-1.4.0" && [ "$(grep -c '^shellcheck "\$0"$' test/test.sh)" = 1 ] && sed -e '/^shellcheck "\$0"$/d' test/test.sh > test/t.sh &&
      PATH="$out/bin:$PATH" bash test/t.sh > "$W/test.log" 2>&1 || { tail -20 "$W/test.log" >&2; exit 1; }
      echo "TEST-OK: $(grep -c '^\[OK\]' "$W/test.log") cases" >&2
      "$out/bin/nixfmt" --version | grep -q "^nixfmt 1\.4\.0"''; };
  # nixfmt: nixpkgs' top-level attr, justStaticExecutables of the library package, as ./hs-dd1.nix's shellcheck: the
  # Haskell libraries are linked in statically, and the copy's Paths_nixfmt strings (data/lib dirs, unused) have the
  # library out's hash replaced, so the closure is only the C libraries.
  nixfmt = derivation { name = "nixfmt-1.4.0"; pname = "nixfmt"; version = "1.4.0"; system = "x86_64-solaris";
    builder = "/usr/bin/bash"; PATH = "${tools}/bin"; lib = nixfmtLib;
    args = [ "-c" ''set -eu; mkdir -p $out/bin; cp $lib/bin/nixfmt $out/bin/nixfmt; chmod u+w $out/bin/nixfmt
      h=$(basename $lib | cut -c1-32); LC_ALL=C sed -i "s/$h/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" $out/bin/nixfmt
      ! grep -q "$h" $out/bin/nixfmt || { echo "FATAL: nixfmt library reference left" >&2; exit 1; }
      "$out/bin/nixfmt" --version | grep -q "^nixfmt 1.4.0"
      printf '{a=1;b=[1 2];}\n' | "$out/bin/nixfmt" | grep -q "^  a = 1;$"'' ]; };
in hs // { inherit nixfmt; }
