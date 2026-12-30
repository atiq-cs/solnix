# cli/py-dd1.nix -- Python applications of the maintainer's nix-config (lane dd1, 2026-11-18) and the Python libraries they need, on
# ../python.nix's buildPythonPackage (nixpkgs' pypa build + installer shape), as ./py-leaves.nix. Versions, sources (pinned by
# sha256: each equals nixpkgs f4a03c0's flat or NAR hash, measured), build-systems and dependencies are nixpkgs'; libraries carry
# nixpkgs' drv name (python3.13-<pname>), applications their pname. A VCS-versioned project from a GitHub tarball has no .git: its
# version comes from SETUPTOOLS_SCM_PRETEND_VERSION, as nixpkgs' fetchFromGitHub sources do. New file: no served drv moves.
# Not here: trash-cli, whose psutil is a C extension linking libkstat: ../python.nix's buildPythonPackage passes no deps to
# mk-src-pkg, so the extension's RUNPATH lacks the world (libkstat resolved from /lib/64, the closure gate refuses it).
{ buildPythonPackage, buildPythonApplication, setuptools, flit-core, packaging, wheel, chk, cacert }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
  # a file of nixpkgs f4a03c0 (a package's own patch), by its sha256
  npFile = p: sha256: import <nix/fetchurl.nix> { url = "https://raw.githubusercontent.com/NixOS/nixpkgs/f4a03c008967841f2a0b3cb7c436fc6fc31671f6/pkgs/${p}"; inherit sha256; };
  # in-build check: <cmd> run from the out, its output must match <re>
  run = cmd: re: chk ''cd "$W" && ${cmd}'' re;
  lib = a: buildPythonPackage a;
in rec {
  # --- the build-system libraries (hatch, poetry-core, setuptools-scm and theirs)
  vcs-versioning = lib { pname = "vcs-versioning"; version = "2.3.1";
    src = gh "pypa/setuptools-scm" "refs/tags/vcs-versioning-v2.3.1" "b0f79dbd6b634d5cb345ea8c9885b5ec395e0d6c481d76005325a6d8e1d52afd";
    prep = "cd vcs-versioning; ${scm "2.3.1"}"; build-system = [ setuptools ]; dependencies = [ packaging ];
    pythonImportsCheck = [ "vcs_versioning" ]; };
  setuptools-scm = lib { pname = "setuptools-scm"; version = "10.2.1";
    src = pypi "setuptools_scm" "10.2.1" "4fa7dd82cf8c800df59c9a288c90299b1657ff1ecfc3f5cc00287c5dbf5e27a9";
    build-system = [ setuptools vcs-versioning ]; dependencies = [ setuptools vcs-versioning ]; pythonImportsCheck = [ "setuptools_scm" ]; };
  pluggy = lib { pname = "pluggy"; version = "1.7.0"; src = gh "pytest-dev/pluggy" "refs/tags/1.7.0" "e46514f7995ac7e4f0ee351de4e7f55b23e7db66f484b7b1a5857beefbd09789";
    prep = scm "1.7.0"; build-system = [ setuptools setuptools-scm ]; pythonImportsCheck = [ "pluggy" ]; };
  pathspec = lib { pname = "pathspec"; version = "1.1.1"; src = pypi "pathspec" "1.1.1" "17db5ecd524104a120e173814c90367a96a98d07c45b2e10c2f3919fff91bf5a";
    build-system = [ flit-core ]; pythonImportsCheck = [ "pathspec" ]; };
  editables = lib { pname = "editables"; version = "0.6"; src = gh "pfmoore/editables" "refs/tags/0.6" "766d9b40616dbcf5cc920e9db26dd915de999cfab75768ff05b3ebf9c389acb2";
    build-system = [ flit-core ]; pythonImportsCheck = [ "editables" ]; };
  poetry-core = lib { pname = "poetry-core"; version = "2.5.0"; src = gh "python-poetry/poetry-core" "refs/tags/2.5.0" "e5a6fa94749ba460c56898d2b9649e3779b9f20f225d75be2fdff0ec43a3449d";
    pythonImportsCheck = [ "poetry.core" ]; };
  tomlkit = lib { pname = "tomlkit"; version = "0.15.2"; src = pypi "tomlkit" "0.15.2" "83e32755ba1d20d9340bd069ee97e9f6232ba2346b63ffcba425de01f7e327a6";
    build-system = [ poetry-core ]; pythonImportsCheck = [ "tomlkit" ]; };
  calver = lib { pname = "calver"; version = "2025.10.20"; src = gh "di/calver" "refs/tags/2025.10.20" "8378c74d31e7d04ab1fd00f0a0d128525941823134c1e79dbcd649d3c130fc03";
    prep = ''grep -q "version=calver_version(True)" setup.py || { echo "FATAL: calver anchor" >&2; exit 1; }
      sed -i "s/version=calver_version(True)/version=\"2025.10.20\"/" setup.py'';   # nixpkgs' postPatch
    build-system = [ setuptools ]; pythonImportsCheck = [ "calver" ]; };
  trove-classifiers = lib { pname = "trove-classifiers"; version = "2026.9.21.13";
    src = pypi "trove_classifiers" "2026.9.21.13" "0a9ebc8d4e2f3e8a22848c5258033035bec17a3012ac3fea16dbaa764489eb71";
    build-system = [ setuptools calver ]; pythonImportsCheck = [ "trove_classifiers" ]; };
  hatchling = lib { pname = "hatchling"; version = "1.32.0"; src = pypi "hatchling" "1.32.0" "0bdbde4a52b06c37e3eca395f85a762bf0ef06fe374fd8ae429dc6be10230f5f";
    dependencies = [ editables packaging pathspec pluggy tomlkit trove-classifiers ]; pythonImportsCheck = [ "hatchling" "hatchling.build" ]; };
  hatch-vcs = lib { pname = "hatch-vcs"; version = "0.5.0"; src = pypi "hatch_vcs" "0.5.0" "0395fa126940340215090c344a2bf4e2a77bcbe7daab16f41b37b98c95809ff9";
    build-system = [ hatchling ]; dependencies = [ hatchling setuptools-scm ]; pythonImportsCheck = [ "hatch_vcs" ]; };
  # --- runtime libraries
  termcolor = lib { pname = "termcolor"; version = "3.3.0"; src = pypi "termcolor" "3.3.0" "348871ca648ec6a9a983a13ab626c0acce02f515b9e1983332b17af7979521c5";
    prep = ''sed -i "/Programming Language :: Python :: 3.15/d" pyproject.toml'';   # nixpkgs' postPatch
    build-system = [ hatch-vcs hatchling ]; pythonImportsCheck = [ "termcolor" ]; };
  shtab = lib { pname = "shtab"; version = "1.11.0"; src = gh "tqdm/shtab" "refs/tags/v1.11.0" "e57d79308c648859e62582ffc4a9f2dbee6d3da05e1779553052da2e2672f502";
    prep = scm "1.11.0"; build-system = [ setuptools setuptools-scm ]; pythonImportsCheck = [ "shtab" ]; };
  six = lib { pname = "six"; version = "1.17.0"; src = gh "benjaminp/six" "refs/tags/1.17.0" "32f3ae8f39a23ff9458d84c90e00cf042e5432ccb61c8991a5e437e7eacd83c6";
    build-system = [ setuptools ]; pythonImportsCheck = [ "six" ]; };
  argcomplete = lib { pname = "argcomplete"; version = "3.7.2"; src = gh "kislyuk/argcomplete" "refs/tags/v3.7.2" "8a931ec1bcc0dfe910675c4091f0dd1d94ca8782b0d37ff2e08b9af007ef0534";
    prep = scm "3.7.2"; build-system = [ hatchling hatch-vcs ]; pythonImportsCheck = [ "argcomplete" ]; };
  python-dateutil = lib { pname = "python-dateutil"; version = "2.9.0.post0";
    src = pypi "python-dateutil" "2.9.0.post0" "37dd54208da7e1cd875388217d5e00ebd4179249f90fb72437e91a35459a0ad3";
    prep = ''grep -q "setuptools_scm<8.0" pyproject.toml && sed -i "s/setuptools_scm<8.0/setuptools_scm/" pyproject.toml'';   # nixpkgs'
    build-system = [ setuptools setuptools-scm wheel ]; dependencies = [ six ];
    pythonImportsCheck = [ "dateutil.parser" "dateutil.relativedelta" "dateutil.tz" ]; };
  python-magic = lib { pname = "python-magic"; version = "0.4.27"; src = gh "ahupp/python-magic" "refs/tags/0.4.27" "3978a25d43d9a7b8a89ae9d726bd4962fc90dc4f69ae852e399f3c56d4b0bd63";
    build-system = [ setuptools ]; pythonImportsCheck = [ ]; };

  # --- applications
  # git-filter-repo (MIT or GPL-2.0): rewrites git history; the man page as nixpkgs (the sdist's Documentation/ ships none: the
  # git-filter-repo.txt asciidoc source only, so no man page here).
  git-filter-repo = buildPythonApplication { pname = "git-filter-repo"; version = "2.47.0";
    src = pypi "git_filter_repo" "2.47.0" "411b27e68a080c07a69c233cb526dbc2d848b09a72f10477f4444dd0822cf290";
    build-system = [ setuptools setuptools-scm wheel ]; pythonImportsCheck = [ "git_filter_repo" ];
    check = run ''"$out/bin/git-filter-repo" --help'' "Rewrite \\(or analyze\\) repository history"; };
  # s3cmd (GPL-2.0-or-later): the S3 command-line client. Check: --version.
  s3cmd = buildPythonApplication { pname = "s3cmd"; version = "2.4.0"; src = gh "s3tools/s3cmd" "refs/tags/v2.4.0" "47b7f90469ffc2c195b557f15b9e2e89282f54e8b4e28decb47889bd9ad14d24";
    build-system = [ setuptools ]; dependencies = [ python-magic python-dateutil ];
    check = run ''"$out/bin/s3cmd" --version'' "^s3cmd version 2\\.4\\.0"; };
  # tldr (MIT): the tldr-pages client. Check: --version (no pages fetched: the build has no network).
  tldr = buildPythonApplication { pname = "tldr"; version = "3.4.4"; src = gh "tldr-pages/tldr-python-client" "refs/tags/3.4.4" "374e01c62148bb7142fdf79a8756dbd08408b3db2117b9f8c51e1ccab5f75d06";
    build-system = [ hatchling ]; dependencies = [ termcolor shtab ];
    check = run ''"$out/bin/tldr" --version'' "3\\.4\\.4"; };
  # nixpkgs-review (MIT): review nixpkgs pull requests. Check: --help (it runs nix and git at use time, from the user's PATH).
  nixpkgs-review = buildPythonApplication { pname = "nixpkgs-review"; version = "4.0.0"; src = gh "Mic92/nixpkgs-review" "refs/tags/4.0.0" "4c1d0d2af1363af264ec4b8c6c16c499ee71fb3af8ed4c65206fa61ab893a1bd";
    build-system = [ setuptools ]; dependencies = [ argcomplete ];
    check = run ''"$out/bin/nixpkgs-review" --help'' "usage: nixpkgs-review"; };
  # --- httpie, pipx, urlscan and their libraries
  pip = lib { pname = "pip"; version = "26.2.2"; src = gh "pypa/pip" "refs/tags/26.2.2" "b505949bb27827b32f54c9f1f5ca660a6fae3fde61cbe0a971975a3ed34a7ee1";
    prep = "find . -type f -name '*.exe' -delete"; build-system = [ flit-core ]; pythonImportsCheck = [ "pip" ];   # nixpkgs' postPatch
    check = chk ''PYTHONPATH="$out/lib/python3.13/site-packages" "$out/bin/pip" --version'' "^pip 26\\.2\\.2 "; };
  # certifi: nixpkgs' system bundle (its cacert.pem is the store CA bundle) and its NIX_SSL_CERT_FILE patch
  certifi = lib { pname = "certifi"; version = "2026.10.23"; src = gh "certifi/python-certifi" "refs/tags/2026.10.23" "2780dc8e8ee06a835e0f0285d9e234edc56dbabdfbc0ec2195b9ee93dc0f8ff8";
    prep = ''patch -p1 < ${npFile "development/python-modules/certifi/env.patch" "d1463a9c01a6f799a1af7ada5e488b6136834945c5f5977cf922b48af11edfbe"}
      rm certifi/cacert.pem; ln -s ${cacert}/etc/ssl/certs/ca-bundle.crt certifi/cacert.pem'';
    build-system = [ setuptools ]; pythonImportsCheck = [ "certifi" ]; };
  idna = lib { pname = "idna"; version = "3.20"; src = gh "kjd/idna" "refs/tags/v3.20" "3b64b9833de055ddf182017c01761a57a2d9756b3c234ce5cae5007255d7368f";
    build-system = [ flit-core ]; pythonImportsCheck = [ "idna" ]; };
  urllib3 = lib { pname = "urllib3"; version = "2.7.0"; src = gh "urllib3/urllib3" "refs/tags/2.7.0" "74317bc088603618b7bd9a57d7f3a043cef29123b672a5c280d373f5b3a8c317";
    prep = scm "2.7.0"; build-system = [ hatchling hatch-vcs ]; pythonImportsCheck = [ "urllib3" ]; };
  # charset-normalizer: pure Python (nixpkgs compiles it with mypyc, which needs mypy and a Rust ast-serialize; the pure build is
  # upstream's default and gives the same API)
  charset-normalizer = lib { pname = "charset-normalizer"; version = "3.5.1"; src = gh "jawah/charset_normalizer" "refs/tags/3.5.1" "2cd0eac49a78e250f728c9f9d33de206e8137571c3a4cc4dada5c677840d031d";
    build-system = [ setuptools ]; pythonImportsCheck = [ "charset_normalizer" ]; };
  pysocks = lib { pname = "pysocks"; version = "1.7.1"; src = pypi "PySocks" "1.7.1" "3f8804571ebe159c380ac6de37643bb4685970655d3bba243530d6558b799aa0";
    build-system = [ setuptools ]; pythonImportsCheck = [ "socks" ]; };
  requests = lib { pname = "requests"; version = "2.34.2"; src = gh "psf/requests" "refs/tags/v2.34.2" "d3c132d905099fa3468bb5cb273c2bdf5a7a92dce987c93b198820b3a7b57228";
    build-system = [ setuptools ]; dependencies = [ certifi charset-normalizer idna urllib3 ]; pythonImportsCheck = [ "requests" ]; };
  requests-toolbelt = lib { pname = "requests-toolbelt"; version = "1.0.0"; src = pypi "requests-toolbelt" "1.0.0" "7681a0a3d047012b5bdc0ee37d7f8f07ebe76ab08caeccfc3921ce23c88d5bc6";
    build-system = [ setuptools ]; dependencies = [ requests ]; pythonImportsCheck = [ "requests_toolbelt" ]; };
  defusedxml = lib { pname = "defusedxml"; version = "0.8.0rc2"; src = gh "tiran/defusedxml" "refs/tags/v0.8.0rc2" "ee13724320fd175fdbc1f6f89380d6fde4e981ab1108a17c0bee7000e9359dcb";
    build-system = [ setuptools ]; pythonImportsCheck = [ "defusedxml" ]; };
  # multidict: its pure-Python implementation (MULTIDICT_NO_EXTENSIONS, upstream's switch), as on PyPy; nixpkgs builds the C one
  multidict = lib { pname = "multidict"; version = "6.7.1"; src = gh "aio-libs/multidict" "refs/tags/v6.7.1" "a4a9c8c0142652469cc7a00e45913b8127335896a7b634472717859968e3382c";
    prep = "export MULTIDICT_NO_EXTENSIONS=1"; build-system = [ setuptools ]; pythonImportsCheck = [ "multidict" ]; };
  pygments = lib { pname = "pygments"; version = "2.21.0"; src = pypi "pygments" "2.21.0" "610ca751c9bc2492b38eb9a38a7fbc93edbbb2d7182edaf34e66ae493dee5c8c";
    build-system = [ hatchling ]; pythonImportsCheck = [ "pygments" ]; };
  mdurl = lib { pname = "mdurl"; version = "0.1.2"; src = gh "executablebooks/mdurl" "refs/tags/0.1.2" "99d4fabddab7ee4a05fa458deb1a6f0d009966e4631c50d1b875767a1cd3896d";
    build-system = [ flit-core ]; pythonImportsCheck = [ "mdurl" ]; };
  markdown-it-py = lib { pname = "markdown-it-py"; version = "4.2.0"; src = gh "executablebooks/markdown-it-py" "refs/tags/v4.2.0" "cf51d7a4b162bcf185e423a287031d24cca0bffe6c1980e7b578faf8de34df18";
    build-system = [ flit-core ]; dependencies = [ mdurl ]; pythonImportsCheck = [ "markdown_it" ]; };
  # rich: nixpkgs' Update-to-pygments-2.21.0 patch (its pyproject's pygments bound)
  rich = lib { pname = "rich"; version = "15.0.0"; src = gh "Textualize/rich" "refs/tags/v15.0.0" "5e79a8738b4e4e552291253c69e32c695de38f24400b137b119d54385234526a";
    prep = "patch -p1 < ${npFile "development/python-modules/rich/Update-to-pygments-2.21.0.patch" "5bee8416e4bb5b5cd9831a1dcfeab75c304c97d30fde1db58186c6b710aa18b4"}";
    build-system = [ poetry-core ]; dependencies = [ markdown-it-py pygments ]; pythonImportsCheck = [ "rich" ]; };
  # httpie (BSD-3-Clause): the human-friendly HTTP client (http, https, httpie), with nixpkgs' bash completion. Check: an offline
  # request (--offline prints the request it would send) through the full stack.
  httpie = buildPythonApplication { pname = "httpie"; version = "3.2.4"; src = gh "httpie/cli" "refs/tags/3.2.4" "b185cd8d81325f97c773582e50f1c5e047c2d8575b53d676469c9daf2a52f341";
    build-system = [ setuptools ];
    dependencies = [ charset-normalizer defusedxml multidict pygments requests requests-toolbelt setuptools rich pysocks pip ];
    postInstall = ''mkdir -p "$out/share/bash-completion/completions"; cp extras/httpie-completion.bash "$out/share/bash-completion/completions/http"'';
    pythonImportsCheck = [ "httpie" ];
    check = run ''HOME="$W" "$out/bin/http" --offline --ignore-stdin POST example.org/x a=1'' "^POST /x HTTP/1\\.1"; };
  typing-extensions = lib { pname = "typing-extensions"; version = "4.16.0"; src = gh "python/typing_extensions" "refs/tags/4.16.0" "4d569f4d4bcd3d26345e0d92cfd14ce1f1302cac2f62a5a7e337c06fb0fdc1ea";
    build-system = [ flit-core ]; pythonImportsCheck = [ "typing_extensions" ]; };
  click = lib { pname = "click"; version = "8.4.2"; src = gh "pallets/click" "refs/tags/8.4.2" "d5635f9b7999806a02bd323fc7a9f8c4b1cb5f600b2967d4e7e5dbb106b1c216";
    build-system = [ flit-core ]; pythonImportsCheck = [ "click" ]; };
  colorama = lib { pname = "colorama"; version = "0.4.6"; src = pypi "colorama" "0.4.6" "08695f5cb7ed6e0531a20572697297273c47b8cae5a63ffc6d6ed5c201be6e44";
    build-system = [ hatchling ]; pythonImportsCheck = [ "colorama" ]; };
  docutils = lib { pname = "docutils"; version = "0.23";
    src = { url = "https://downloads.sourceforge.net/docutils/docutils-0.23.tar.gz"; sha256 = "746f5060322511280a1e50eb76846ed6bf2342984b2ac04dc42caa1a8d78799e"; };
    build-system = [ flit-core ]; pythonImportsCheck = [ "docutils" ]; };
  filelock = lib { pname = "filelock"; version = "4.2.4"; src = gh "tox-dev/filelock" "refs/tags/4.2.4" "55aec1093f4db483d73340efc9f9b0ceaaa2726f9d63c9c42e4342bd9266526d";
    prep = scm "4.2.4"; build-system = [ hatchling hatch-vcs ]; pythonImportsCheck = [ "filelock" ]; };
  platformdirs = lib { pname = "platformdirs"; version = "4.11.3"; src = gh "tox-dev/platformdirs" "refs/tags/4.11.3" "8172825d8938b067266909f9097f29dce4641e616be281e00d143a8180f11d3f";
    prep = scm "4.11.3"; build-system = [ hatchling hatch-vcs ]; pythonImportsCheck = [ "platformdirs" ]; };
  userpath = lib { pname = "userpath"; version = "1.9.2"; src = pypi "userpath" "1.9.2" "6c52288dab069257cc831846d15d48133522455d4677ee69a9781f11dbefd815";
    build-system = [ hatchling ]; dependencies = [ click ]; pythonImportsCheck = [ "userpath" ]; };
  # pipx (MIT): installs Python applications in isolated venvs, with its man page (built by its hatch hook with docutils) and,
  # as nixpkgs, bash/zsh/fish completions from argcomplete. Check: --version, and `pipx environment` naming a $HOME venv dir.
  pipx = buildPythonApplication { pname = "pipx"; version = "1.16.6"; src = gh "pypa/pipx" "refs/tags/1.16.6" "297fafcaec90d12deee8fed86d17c017cb51fd68abc600d489f3d46ecb3270a4";
    prep = scm "1.16.6"; build-system = [ docutils hatchling hatch-vcs ];
    dependencies = [ argcomplete colorama filelock packaging platformdirs userpath ];
    postInstall = ''
      mkdir -p "$out/share/bash-completion/completions" "$out/share/zsh/site-functions" "$out/share/fish/vendor_completions.d"
      rpa="${argcomplete}/bin/register-python-argcomplete"
      "$rpa" pipx --shell bash > "$out/share/bash-completion/completions/pipx"
      "$rpa" pipx --shell zsh > "$out/share/zsh/site-functions/_pipx"
      "$rpa" pipx --shell fish > "$out/share/fish/vendor_completions.d/pipx.fish"
    '';
    pythonImportsCheck = [ "pipx" ];
    check = run ''"$out/bin/pipx" --version && HOME="$W" "$out/bin/pipx" environment --value PIPX_HOME'' "^/.*pipx"; };
  # wcwidth: its pure-Python wheel (WCWIDTH_NO_EXTENSION, upstream's switch); its optional C accelerator _wcwidth_c.abi3.so came
  # out different build to build (--check DIFFERS on dd1-b1, that file alone), and the pure module has the same API
  wcwidth = lib { pname = "wcwidth"; version = "0.9.2"; src = gh "jquast/wcwidth" "refs/tags/0.9.2" "350cf4bdb1181ccbe94f7ef2f188134a892ab3bdf156f6e872f60487e0b19b8a";
    prep = "export WCWIDTH_NO_EXTENSION=1"; build-system = [ setuptools ]; pythonImportsCheck = [ "wcwidth" ]; };
  # urwid: nixpkgs' postPatch (pytest addopts off) is for its tests, which this does not run
  urwid = lib { pname = "urwid"; version = "4.0.11"; src = gh "urwid/urwid" "refs/tags/4.0.11" "6dfa70d083817e719b63d061344fdbda3a4551cef0ccb9dce00b8f3e0db2c343";
    prep = scm "4.0.11"; build-system = [ setuptools setuptools-scm ]; dependencies = [ typing-extensions wcwidth ]; pythonImportsCheck = [ "urwid" ]; };
  # urlscan (GPL-2.0-or-later): extracts URLs from a mail message for a terminal browser (neomutt's urlview). Check: -n (no UI)
  # lists a sample message's URL.
  urlscan = buildPythonApplication { pname = "urlscan"; version = "1.0.9"; src = gh "firecat53/urlscan" "refs/tags/1.0.9" "24ec5d86a32abc960e183afbaad7ae6dbb5333b09a18a9406a3f73fb6bd7d6f9";
    prep = scm "1.0.9"; build-system = [ hatchling hatch-vcs ]; dependencies = [ urwid ];
    postInstall = ''mkdir -p "$out/share/man/man1"; cp urlscan.1 "$out/share/man/man1/"'';
    pythonImportsCheck = [ "urlscan" ];
    check = run ''printf 'From: a@b\nSubject: t\n\nsee https://solnix.io/x now\n' > m && "$out/bin/urlscan" -n m'' "^https://solnix\\.io/x$"; };
}
