# haskell/hs-dd1.nix -- ShellCheck 0.11.0 for the maintainer's nix-config (lane dd1, 2026-11-18) and its Hackage library closure (51
# packages), on ../haskell/haskell-pkg.nix, as default.nix's haskellLeaves. Versions, sha256s and metadata revisions are nixpkgs
# f4a03c0's hackage-packages.nix (its haskellPackages set); hsDeps are each package's library + executable Haskell deps there (no
# test or benchmark deps; vector's library itself depends on tasty). Each library's check is that its package conf registered.
# A new file, so no served drv moves.
{ hsPkg, tools }:   # tools: hostfixTools (store coreutils on PATH for the wrapper's builder)
let
  # the library registered in its out's package db (haskell-pkg-build.sh's layout)
  conf = n: ''ls "$out"/lib/ghc-*/lib/package.conf.d/${n}-[0-9]*.conf > /dev/null'';
  hs = rec {
  character-ps = hsPkg { pname = "character-ps"; version = "0.1"; sha256 = "172jq74b9cs7yyyng1h2yjs1ypg7w6sk5a38j4z6s8wbwgyp3pi2";
    check = conf "character-ps"; };
  hashable = hsPkg { pname = "hashable"; version = "1.5.1.0"; sha256 = "04mig5gzgjbwaq9zycrnzy3b97fkqqwdrni0akjgzjcjrq87q2zd";
    check = conf "hashable"; };
  data-fix = hsPkg { pname = "data-fix"; version = "0.3.4"; sha256 = "0dxb2s2bxdl4fcd0kfybprz9kwsskdwshdh543lvjyh4ik8m5w4d";
    revision = { r = 2; sha256 = "04yk077mzip7ly0b159kkp8gygz0mvaayjfzpfwgh768kk2600r0"; };
    hsDeps = [ hashable ];
    check = conf "data-fix"; };
  dlist = hsPkg { pname = "dlist"; version = "1.0"; sha256 = "0581a60xw4gw7pmqlmg5w2hr4hm9yjgx4c2z6v63y5xv51rn6g8p";
    revision = { r = 2; sha256 = "1lk1ladz44chpfi1gx8yglzrxbzd9yyb258gs6rnm0as9icjfiw5"; };
    check = conf "dlist"; };
  indexed-traversable = hsPkg { pname = "indexed-traversable"; version = "0.1.4"; sha256 = "08ivs1shxnvw5fzklvg7yh4xy0nnh3gsglm059fa5m9svyphkgjq";
    revision = { r = 2; sha256 = "1khvjcdhl9i26r7nmzsrg3vacmrp778m081iswwr0j4m4yww1fla"; };
    check = conf "indexed-traversable"; };
  primitive = hsPkg { pname = "primitive"; version = "0.9.1.0"; sha256 = "0xixplp2b5sh2sx6hqllhr8bcsd028v7ry2pibdwayrwh50xxd24";
    revision = { r = 1; sha256 = "1w1rsak97k5sp1sg25kgxcxwbi90mbdrr9hzm1dyzijvf4n24svm"; };
    check = conf "primitive"; };
  integer-conversion = hsPkg { pname = "integer-conversion"; version = "0.1.1"; sha256 = "0nhm487gdg17w02wwqwr56wa8lkv0g4n9g1y6pv10cq792h690f1";
    revision = { r = 2; sha256 = "17vw8kq3glpb5bihhmff10ly78lajw2q33f601jrgw04hh41ng8j"; };
    hsDeps = [ primitive ];
    check = conf "integer-conversion"; };
  integer-logarithms = hsPkg { pname = "integer-logarithms"; version = "1.0.5"; sha256 = "0nclcr82rypaj7453iil6xj9asjfrljy37qki731xzkqyzqzdpv6";
    check = conf "integer-logarithms"; };
  th-compat = hsPkg { pname = "th-compat"; version = "0.1.7"; sha256 = "1zym9yia0is8wxfd6d1ldwvvghwxg4ww3y4lrxnyb2nk60ig29ly";
    check = conf "th-compat"; };
  network-uri = hsPkg { pname = "network-uri"; version = "2.6.4.2"; sha256 = "0a3jg6aykwm1yw32nh137hi6r86w2640xwl1p18352bf29rqj64w";
    revision = { r = 1; sha256 = "12350bi5sqamk1mdgkm757q3p2q96bvhm2yvl98mcawnfdrvbzvg"; };
    hsDeps = [ th-compat ];
    check = conf "network-uri"; };
  "OneTuple" = hsPkg { pname = "OneTuple"; version = "0.4.2.1"; sha256 = "0gp06vc9pg80jkslmjxhk3dg826j3szxbj68wspzbj79a4ji6165";
    check = conf "OneTuple"; };
  splitmix = hsPkg { pname = "splitmix"; version = "0.1.3.2"; sha256 = "136yjj3vsqrks5h80dvz43928ydffjv724fkswk6b8gm625lw7d6";
    check = conf "splitmix"; };
  random = hsPkg { pname = "random"; version = "1.2.1.3"; sha256 = "1p2i636bk1q62dzrlrl92mirrz0ynf93bxs5yql07r6ilwk1kj79";
    hsDeps = [ splitmix ];
    check = conf "random"; };
  "QuickCheck" = hsPkg { pname = "QuickCheck"; version = "2.15.0.1"; sha256 = "0zvfydg44ibs1br522rzvdlxj9mpz0h62js1hay1sj5gvdnj3cm3";
    revision = { r = 1; sha256 = "0cgfp4s51cjphsn9cls6rndisvqmi94vn95xan9g1yz6p5xk7z8c"; };
    hsDeps = [ random splitmix ];
    check = conf "QuickCheck"; };
  scientific = hsPkg { pname = "scientific"; version = "0.3.8.1"; sha256 = "1znwribsk6rdyv91dbjdbfcfkl6yg2nw7f9fwqv7kz4x2jz82dxd";
    hsDeps = [ hashable integer-logarithms primitive ];
    check = conf "scientific"; };
  tagged = hsPkg { pname = "tagged"; version = "0.8.9"; sha256 = "1137jm5zbnirv7padqqhc0ky8l3npqn8v2fjasjscjs1pf7diakd";
    check = conf "tagged"; };
  unordered-containers = hsPkg { pname = "unordered-containers"; version = "0.2.20.1"; sha256 = "1as6abrhpdn34wm4fhsvkf43lw5g0rhli6hbnq4ix9kd7m8n12kh";
    hsDeps = [ hashable ];
    check = conf "unordered-containers"; };
  colour = hsPkg { pname = "colour"; version = "2.3.7"; sha256 = "104nprq14qajna16q7qsybyjvfdrgazwj340c8rlxgjscxai0fqz";
    check = conf "colour"; };
  ansi-terminal-types = hsPkg { pname = "ansi-terminal-types"; version = "1.1.3"; sha256 = "12d625xa33qwwzpw75zpw05mk2a5qvqwj8jdkbcrp27iawhwxjcz";
    hsDeps = [ colour ];
    check = conf "ansi-terminal-types"; };
  ansi-terminal = hsPkg { pname = "ansi-terminal"; version = "1.1.5"; sha256 = "0wrhwaicx3vz06r350n3n2s1x4zs5flchcpi4nj8ifp2yb787w4w";
    hsDeps = [ ansi-terminal-types colour ];
    check = conf "ansi-terminal"; };
  prettyprinter = hsPkg { pname = "prettyprinter"; version = "1.7.1"; sha256 = "0i8b3wjjpdvp5b857j065jwyrpgcnzgk75imrj7i3yhl668acvjy";
    check = conf "prettyprinter"; };
  prettyprinter-ansi-terminal = hsPkg { pname = "prettyprinter-ansi-terminal"; version = "1.1.3"; sha256 = "1cqxbcmy9ykk4pssq5hp6h51g2h547zfz549awh0c1fni8q3jdw1";
    hsDeps = [ ansi-terminal prettyprinter ];
    check = conf "prettyprinter-ansi-terminal"; };
  transformers-compat = hsPkg { pname = "transformers-compat"; version = "0.7.2"; sha256 = "0slxrkxi8xa1bmi9saq9x8bz52clrf2slf877m3ckjzkr4276b5n";
    check = conf "transformers-compat"; };
  optparse-applicative = hsPkg { pname = "optparse-applicative"; version = "0.18.1.0"; sha256 = "14f4xihvklrdbc0banwzh5wwqfmyi1d34r43hsw2ks16zns1m0b3";
    revision = { r = 1; sha256 = "10kd3gn961kb20acrqah70gkla2d3qypr37z0pzypry73a3762gk"; };
    hsDeps = [ prettyprinter prettyprinter-ansi-terminal transformers-compat ];
    check = conf "optparse-applicative"; };
  tasty = hsPkg { pname = "tasty"; version = "1.5.4"; sha256 = "1iy6aagi6813anzdf4pygka8ch89wdgzqppdncc4876n3ca20qf7";
    hsDeps = [ ansi-terminal optparse-applicative tagged ];
    check = conf "tasty"; };
  vector-stream = hsPkg { pname = "vector-stream"; version = "0.1.0.1"; sha256 = "0z5z88flyassdpgga412qci6brr9gyljbx875wd479fy9crhgxfh";
    revision = { r = 4; sha256 = "17i8x8vsnb853pagq4zsm6zfgv4zdxk8j1b42ylnj8f72ggycfs8"; };
    check = conf "vector-stream"; };
  vector = hsPkg { pname = "vector"; version = "0.13.2.0"; sha256 = "08y4j6nii17wc3fs3d2za0yifd3gqf73g8zyqdnsry6bhv3h7wi8";
    revision = { r = 2; sha256 = "1d3ma9zldfwlz7s41hmaz6jcxwpyh12cld44n1ys7n2jvb43ihws"; };
    hsDeps = [ primitive random tasty vector-stream ];
    check = conf "vector"; };
  indexed-traversable-instances = hsPkg { pname = "indexed-traversable-instances"; version = "0.1.2.1"; sha256 = "1v0z86lwri4r2hjvwdgjgcpwg2gllis37q5f0cp3qilm7br437g6";
    hsDeps = [ indexed-traversable hs."OneTuple" tagged unordered-containers vector ];
    check = conf "indexed-traversable-instances"; };
  base-orphans = hsPkg { pname = "base-orphans"; version = "0.9.4"; sha256 = "0ay7ai4xswlvk4i74gixb7r3gqryd6pk2p9aig97n3rm64x2ik08";
    check = conf "base-orphans"; };
  assoc = hsPkg { pname = "assoc"; version = "1.1.1"; sha256 = "1xhg7fqs8i067q2wmpma1yynsa9vbrhjh4pmbbcmv7zhzsvlj493";
    revision = { r = 2; sha256 = "1r0as5s5a0xv2pcpxj1a1snxc3kdq1crh6hfy7y5n9d5xm010svn"; };
    check = conf "assoc"; };
  distributive = hsPkg { pname = "distributive"; version = "0.6.3"; sha256 = "1ajb4vljfv196fzhcys05f6dbfbrddvbv9i47q3rp7yv4f505sxf";
    hsDeps = [ tagged ];
    check = conf "distributive"; };
  comonad = hsPkg { pname = "comonad"; version = "5.0.10"; sha256 = "1hgrjgwynnzhyznl82gfkj3w0ddzwfyp7sm4ca09ai2rpzr9swz9";
    hsDeps = [ distributive indexed-traversable tagged ];
    check = conf "comonad"; };
  th-abstraction = hsPkg { pname = "th-abstraction"; version = "0.7.2.0"; sha256 = "08knffg6ffx5rz9r437jvndbx668m1hih1jq01yzybgav2y58rll";
    check = conf "th-abstraction"; };
  bifunctors = hsPkg { pname = "bifunctors"; version = "5.6.3"; sha256 = "0p0iv1akpmxv4dhsn2sagdlzv9063hzxfh2ha067hk1g09zkaymd";
    revision = { r = 1; sha256 = "0vj6crkqj6nf57bvzdb9795kaabbk2ha3b4fciqdvn8ynxnxdwaq"; };
    hsDeps = [ assoc comonad tagged th-abstraction ];
    check = conf "bifunctors"; };
  "StateVar" = hsPkg { pname = "StateVar"; version = "1.2.2"; sha256 = "098q4lk60najzpbfal4bg4sh7izxm840aa5h4ycaamjn77d3jjsy";
    check = conf "StateVar"; };
  contravariant = hsPkg { pname = "contravariant"; version = "1.5.6"; sha256 = "1qzgwqh7ilwsjws3f1ag4m67jayjk7zlrigzqzrd2pzfah1jdwv5";
    hsDeps = [ hs."StateVar" ];
    check = conf "contravariant"; };
  semigroupoids = hsPkg { pname = "semigroupoids"; version = "6.0.2"; sha256 = "0bm1ma6h8z4cbhxjrn8kn28splfihfd42zwdqpv5w922jpj5i0p4";
    revision = { r = 1; sha256 = "0b1f40hfsbwf9ngg1pxvim4pi47gi54pizv7ixhq0hzpzm3a7iaj"; };
    hsDeps = [ base-orphans bifunctors comonad contravariant hashable tagged transformers-compat unordered-containers ];
    check = conf "semigroupoids"; };
  these = hsPkg { pname = "these"; version = "1.2.1"; sha256 = "1pp44amwvpl0m762zahg632prlxx0ca2r10n3a0bznjy6qrxkmhp";
    revision = { r = 3; sha256 = "0h16r51m20y7vpij90vykddlwg4a8qhg8m7j1vwv7cifa2dfq6ms"; };
    hsDeps = [ assoc hashable ];
    check = conf "these"; };
  semialign = hsPkg { pname = "semialign"; version = "1.3.1.1"; sha256 = "023sc13r86spp82r1bcch9lmsjnaaqk6x6bjmz1j5515gwpggqcc";
    hsDeps = [ hashable indexed-traversable indexed-traversable-instances semigroupoids tagged these unordered-containers vector ];
    check = conf "semialign"; };
  strict = hsPkg { pname = "strict"; version = "0.5.1"; sha256 = "12rgzrxb1dz5qb1sqmwdyiyhxbpa5rrzlyr293ki4qx8qa094wbp";
    revision = { r = 1; sha256 = "1wh1p76sahrzqd58kdlvk85c38cr7w3ib33cb95bp33lqyvp7hsq"; };
    hsDeps = [ assoc hashable these ];
    check = conf "strict"; };
  time-compat = hsPkg { pname = "time-compat"; version = "1.9.9"; sha256 = "09bwvzxd41mmr3vq4az301fziy3aaglhky7bbs2ib76gagnxvylh";
    revision = { r = 1; sha256 = "1q1javzrcyphpm9kn846vi0a00mi04lvc1via6r0ivl77h61wa8c"; };
    hsDeps = [ base-orphans hashable ];
    check = conf "time-compat"; };
  text-iso8601 = hsPkg { pname = "text-iso8601"; version = "0.1.1.1"; sha256 = "0glbxcn2cix6p2rc328iq7zg3f96l8z9j2n2ybnp74sy2g8nhfv0";
    hsDeps = [ integer-conversion time-compat ];
    check = conf "text-iso8601"; };
  text-short = hsPkg { pname = "text-short"; version = "0.1.6.1"; sha256 = "05klm26sx1kd1hngflg4anwnfckkmx1n84kmvjy4y9sl4d09yrl3";
    hsDeps = [ hashable ];
    check = conf "text-short"; };
  uuid-types = hsPkg { pname = "uuid-types"; version = "1.0.6.1"; sha256 = "091h1ifc1srv803rrkw794xiiha51nglsh61mjv084bip5wg404z";
    hsDeps = [ hashable random ];
    check = conf "uuid-types"; };
  witherable = hsPkg { pname = "witherable"; version = "0.5"; sha256 = "1lccj7s6b2x3w1zq15fffwxwj9yqq0z0ra9k06y3rcb5wk0lqhs8";
    revision = { r = 2; sha256 = "0xb29mh29piqm0i21fz0mm24x06f5sy7yb1jih4pyaaxvwqh8q55"; };
    hsDeps = [ base-orphans hashable indexed-traversable indexed-traversable-instances unordered-containers vector ];
    check = conf "witherable"; };
  aeson = hsPkg { pname = "aeson"; version = "2.2.4.1"; sha256 = "0q7s09y0nqnf2rb06jwr2i0p9cjpplpys93xi34fdyzlgjmg2wa0";
    hsDeps = [ character-ps data-fix dlist hashable indexed-traversable integer-conversion integer-logarithms network-uri hs."OneTuple" primitive hs."QuickCheck" scientific semialign strict tagged text-iso8601 text-short th-abstraction these time-compat unordered-containers uuid-types vector witherable ];
    check = conf "aeson"; };
  "Diff" = hsPkg { pname = "Diff"; version = "1.0.2"; sha256 = "11ad6ng3pqjb9dixnqk35bpgzjzva7ifnnjjlz0z5xzbsp9jcznd";
    check = conf "Diff"; };
  fgl = hsPkg { pname = "fgl"; version = "5.8.3.0"; sha256 = "1hb3mgqqz67qwfw2893bslj4mkhs4g0y51c6zpc6r2h6caqibjm4";
    revision = { r = 2; sha256 = "1syrd35vp1cas3x8hfss2mwskbhn0j97mzf97ab8aszc4m9asa59"; };
    check = conf "fgl"; };
  regex-base = hsPkg { pname = "regex-base"; version = "0.94.0.3"; sha256 = "1gs76xbda39gq8wzb8as3y49npa93vfrndf4q78hsyccb7p2vjp8";
    check = conf "regex-base"; };
  regex-tdfa = hsPkg { pname = "regex-tdfa"; version = "1.3.2.5"; sha256 = "0y4a0bgyviad013jl67kqhkbwf8b0jqs3qmlsgvq912lk92gng9f";
    hsDeps = [ regex-base ];
    check = conf "regex-tdfa"; };
  "ShellCheck" = hsPkg { pname = "ShellCheck"; version = "0.11.0"; sha256 = "003lhhmaqbzvddw2im4ki5vz6v4imd8f5cp470gk122p36f2x9w1";
    hsDeps = [ aeson hs."Diff" fgl hs."QuickCheck" regex-tdfa ];
    check = ''printf '#!/bin/sh\necho $1\n' > "$W/t.sh"; "$out/bin/shellcheck" --version | grep -q "^version: 0\\.11\\.0$" &&
      { "$out/bin/shellcheck" -f gcc "$W/t.sh" || :; } | grep -q "SC2086"''; };
  };
  # shellcheck: nixpkgs' top-level attr, a drv (pname shellcheck) holding the executable of justStaticExecutables ShellCheck:
  # GHC links the Haskell libraries into the executable statically, so bin/shellcheck needs only the C libraries on its RUNPATH.
  # The copy's Paths_ShellCheck strings name ShellCheck's out (its data/lib dirs, unused by shellcheck): that hash becomes e's, as
  # nixpkgs' remove-references-to does, so the closure is not the 51 Haskell library outs and ghc (nixpkgs: disallowGhcReference).
  # Departs from nixpkgs: no man page or README (nixpkgs renders shellcheck.1.md with pandoc, which solnix does not serve).
  shellcheck = derivation { name = "shellcheck-0.11.0"; pname = "shellcheck"; version = "0.11.0"; system = "x86_64-solaris";
    builder = "/usr/bin/bash"; PATH = "${tools}/bin"; sc = hs.ShellCheck;
    args = [ "-c" ''set -eu; mkdir -p $out/bin; cp $sc/bin/shellcheck $out/bin/shellcheck; chmod u+w $out/bin/shellcheck
      h=$(basename $sc | cut -c1-32); LC_ALL=C sed -i "s/$h/eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee/g" $out/bin/shellcheck
      ! grep -q "$h" $out/bin/shellcheck || { echo "FATAL: ShellCheck reference left" >&2; exit 1; }
      printf '#!/bin/sh\necho $1\n' > t.sh; "$out/bin/shellcheck" --version | grep -q "^version: 0.11.0$"
      { "$out/bin/shellcheck" -f gcc t.sh || :; } | grep -q SC2086'' ]; };
in hs // { inherit shellcheck; }
