# cli/py-dd1.nix -- Python applications of the maintainer's nix-config (lane dd1, 2026-11-18) and the Python libraries they need, on
# ../python.nix's buildPythonPackage (nixpkgs' pypa build + installer shape), as ./py-leaves.nix. Versions, sources (pinned by
# sha256: each equals nixpkgs f4a03c0's flat or NAR hash, measured), build-systems and dependencies are nixpkgs'; libraries carry
# nixpkgs' drv name (python3.13-<pname>), applications their pname. A VCS-versioned project from a GitHub tarball has no .git: its
# version comes from SETUPTOOLS_SCM_PRETEND_VERSION, as nixpkgs' fetchFromGitHub sources do. New file: no served drv moves.
# Not here: trash-cli, whose psutil is a C extension linking libkstat: ../python.nix's buildPythonPackage passes no deps to
# mk-src-pkg, so the extension's RUNPATH lacks the world (libkstat resolved from /lib/64, the closure gate refuses it).
{ buildPythonPackage, buildPythonApplication, setuptools, flit-core, packaging, wheel, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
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
}
