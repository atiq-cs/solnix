# cli/py-ddf1.nix -- huggingface-hub (the `hf` CLI) for the maintainer's home (lane ddfinish1), on ../python.nix's
# buildPythonPackage/buildPythonApplication, as ./py-dd1.nix.  Versions, sources (pinned by sha256, each equal to
# nixpkgs 7f81d69's flat or NAR hash), build-systems and dependencies are nixpkgs'; the new libraries carry nixpkgs'
# drv name (python3.13-<pname>), the application its pname.  A new file: no served drv moves.
#
# huggingface-hub (Apache-2.0): the Hugging Face Hub client and its `hf` CLI (download/upload/auth over the Hub's
# HTTP API).  nixpkgs lists hf-xet in its dependencies; hf-xet is a Rust/maturin extension (the Xet content-defined
# chunking transport) with no illumos build.  It is NOT required here: install_requires gates hf-xet on
# `platform_machine in {x86_64, amd64, AMD64, arm64, aarch64}`, and solnix's platform.machine() is 'i86pc', so the
# marker is false and the runtime-deps check does not demand it.  huggingface-hub imports hf_xet lazily and falls
# back to ordinary HTTP range downloads when it is absent, so the `hf` CLI is complete on solnix; only
# Xet-accelerated transfers are unavailable.
#
# The dependency tree this brings in is all PURE PYTHON (no C, no Rust once hf-xet is dropped): the httpx stack
# (httpx -> httpcore -> h11, plus anyio -> sniffio), the typer stack (typer -> annotated-doc/shellingham, with
# click/rich already served) and fsspec.  click, rich, certifi, idna, filelock, requests, typing-extensions,
# packaging, tqdm, pyyaml come from the existing solnix library set (py-dd1, py-tools2, python.nix).
{ buildPythonPackage, buildPythonApplication, setuptools, flit-core, wheel, packaging, chk
, filelock, typing-extensions, tqdm, pyyaml, hatchling, hatch-vcs, setuptools-scm, click, rich, certifi, idna }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
  lib = a: buildPythonPackage a;
in rec {
  # pdm-backend (MIT): the PDM PEP-517 build backend typer and annotated-doc build with.  setuptools build, its own
  # version from PDM_BUILD_SCM_VERSION (a GitHub tarball has no .git).
  pdm-backend = lib {
    pname = "pdm-backend"; version = "2.4.9";
    src = gh "pdm-project/pdm-backend" "refs/tags/2.4.9" "5a412c4985577f349ff26aaa586a9ee5e91b453f1e92a9fd6d5daa0f6e280e03";
    prep = "export PDM_BUILD_SCM_VERSION=2.4.9";
    build-system = [ setuptools ];
    pythonImportsCheck = [ "pdm.backend" ];
  };

  # annotated-doc (MIT): typer's Doc() annotation helper.  pdm-backend build.
  annotated-doc = lib {
    pname = "annotated-doc"; version = "0.0.4";
    src = gh "fastapi/annotated-doc" "refs/tags/0.0.4" "f23767d1df005c26f25a1fc203d89b5d46b75a120227c97dd1094d1e16733336";
    prep = "export PDM_BUILD_SCM_VERSION=0.0.4";
    build-system = [ pdm-backend ];
    pythonImportsCheck = [ "annotated_doc" ];
  };

  # sniffio (MIT/Apache-2.0): detect which async library is running.  setuptools + setuptools-scm.
  sniffio = lib {
    pname = "sniffio"; version = "1.3.1";
    src = pypi "sniffio" "1.3.1" "f4324edc670a0f49750a81b895f35c3adb843cca46f0530f79fc1babb23789dc";
    build-system = [ setuptools setuptools-scm ];
    pythonImportsCheck = [ "sniffio" ];
  };

  # h11 (MIT): a pure-Python HTTP/1.1 state machine.  setuptools.
  h11 = lib {
    pname = "h11"; version = "0.16.0";
    src = pypi "h11" "0.16.0" "4e35b956cf45792e4caa5885e69fba00bdbc6ffafbfa020300e549b208ee5ff1";
    build-system = [ setuptools ];
    pythonImportsCheck = [ "h11" ];
  };

  # anyio (MIT): the async compatibility layer httpx uses.  setuptools-scm; deps idna + sniffio (on py>=3.13 it needs
  # no typing-extensions).  A GitHub tarball has no .git, so the version is a pretend SCM version.
  anyio = lib {
    pname = "anyio"; version = "4.14.2";
    src = gh "agronholm/anyio" "refs/tags/4.14.2" "676a1119f6610b8196646d3b6958a8d8b860ec671ef9f45947e3579668df5543";
    prep = scm "4.14.2";
    build-system = [ setuptools-scm setuptools ];
    dependencies = [ idna sniffio ];
    pythonImportsCheck = [ "anyio" ];
  };

  # hatch-fancy-pypi-readme (MIT): the hatchling plugin httpx and httpcore use to assemble their PyPI readme at
  # build time.  hatchling build; it is a hatchling plugin, so hatchling is a runtime dependency too.
  hatch-fancy-pypi-readme = lib {
    pname = "hatch-fancy-pypi-readme"; version = "25.1.0";
    src = pypi "hatch_fancy_pypi_readme" "25.1.0" "9c58ed3dff90d51f43414ce37009ad1d5b0f08ffc9fc216998a06380f01c0045";
    build-system = [ hatchling ];
    dependencies = [ hatchling ];
    pythonImportsCheck = [ "hatch_fancy_pypi_readme" ];
  };

  # httpcore (BSD-3-Clause): httpx's transport core.  hatchling + hatch-fancy-pypi-readme; deps certifi + h11.
  httpcore = lib {
    pname = "httpcore"; version = "1.0.9";
    src = gh "encode/httpcore" "refs/tags/1.0.9" "eb542a99b37a2d6307dcbbd8b3da3b798ef9c20e82ce2e976d8ec7444cd0472c";
    build-system = [ hatchling hatch-fancy-pypi-readme ];
    dependencies = [ certifi h11 ];
    pythonImportsCheck = [ "httpcore" ];
  };

  # httpx (BSD-3-Clause): the HTTP client huggingface-hub uses.  hatchling + hatch-fancy-pypi-readme; deps anyio +
  # certifi + httpcore + idna.
  httpx = lib {
    pname = "httpx"; version = "0.28.1";
    src = gh "encode/httpx" "refs/tags/0.28.1" "61fe412dd34b6d95197feb9dbfb6a6e2c749197b67287b2f75925ec257bb41ae";
    build-system = [ hatchling hatch-fancy-pypi-readme ];
    dependencies = [ anyio certifi httpcore idna ];
    pythonImportsCheck = [ "httpx" ];
  };

  # shellingham (ISC): detect the user's shell, for typer's completion install.  setuptools + wheel.
  shellingham = lib {
    pname = "shellingham"; version = "1.5.4";
    src = gh "sarugaku/shellingham" "refs/tags/1.5.4" "9efba7106b6192be290b6ea1e92f6b2fb04d8059ff364cabf9c08fba1e4dae71";
    build-system = [ setuptools wheel ];
    pythonImportsCheck = [ "shellingham" ];
  };

  # typer (MIT): the CLI framework huggingface-hub's `hf` command is built with.  pdm-backend; deps annotated-doc +
  # click + rich + shellingham.
  typer = lib {
    pname = "typer"; version = "0.25.1";
    src = gh "fastapi/typer" "refs/tags/0.25.1" "c9702138141913216ecb8715cc5486d397c435929e14daa77f825e9bc8cc2556";
    prep = "export PDM_BUILD_SCM_VERSION=0.25.1";
    build-system = [ pdm-backend ];
    dependencies = [ annotated-doc click rich shellingham ];
    pythonImportsCheck = [ "typer" ];
  };

  # fsspec (BSD-3-Clause): the filesystem_spec abstraction huggingface-hub's HfFileSystem uses.  hatchling + hatch-vcs
  # (VCS-versioned, so a pretend SCM version), no runtime dependencies.
  fsspec = lib {
    pname = "fsspec"; version = "2026.6.0";
    src = gh "fsspec/filesystem_spec" "refs/tags/2026.6.0" "22bf4df50243bc7b1f724e6adf3831f6f7c7932e975e982c00903aba1a07ae01";
    prep = scm "2026.6.0";
    build-system = [ hatchling hatch-vcs ];
    pythonImportsCheck = [ "fsspec" ];
  };

  huggingface-hub = buildPythonApplication {
    pname = "huggingface-hub"; version = "1.16.0";
    src = gh "huggingface/huggingface_hub" "refs/tags/v1.16.0" "2e976c81f5179d8ee43359d71b36d36b4564918517f36312ec7c69f1f3b35779";
    build-system = [ setuptools ];
    # nixpkgs' dependencies less hf-xet: its install_requires marker (platform_machine in {x86_64,...}) is false on
    # solnix (platform.machine() = 'i86pc'), so the runtime-deps check does not require it (see the header).
    dependencies = [ filelock fsspec httpx packaging pyyaml tqdm typer typing-extensions ];
    pythonImportsCheck = [ "huggingface_hub" ];
    # The CLI reports its version without network or auth.
    check = chk ''HOME="$W" "$out/bin/hf" version'' "1\\.16\\.0";
  };
}
