# cli/py-rq1.nix -- Python tools the build queue has user-request jobs for (lane recipes1, 2026-12-05), on ../python.nix's
# buildPythonApplication as ./py-dd1.nix's apps. pname and version are the queue job's; each source is pinned by its tarball sha256
# (its unpacked tree's NAR hash = nixpkgs' src hash, measured); build-system nixpkgs'. A setuptools-scm project's version comes from
# SETUPTOOLS_SCM_PRETEND_VERSION, as nixpkgs' fetchFromGitHub sources do. New file: no served drv moves.
{ buildPythonApplication, setuptools, dd1, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
  run = cmd: re: chk ''cd "$W" && ${cmd}'' re;
in {
  # codespell (GPL-2.0-only, its dictionary CC-BY-SA-3.0): finds common misspellings in source code. No runtime dependency (the
  # aspell and chardet extras stay out, as in nixpkgs' default). Check: a misspelling found and its fix printed.
  codespell = buildPythonApplication { pname = "codespell"; version = "2.4.3";
    src = gh "codespell-project/codespell" "refs/tags/v2.4.3" "69599db663cb031056dfa20b400904d9e69af430b1d6cb4b526385166f378826";
    prep = scm "2.4.3"; build-system = [ setuptools dd1.setuptools-scm ]; pythonImportsCheck = [ "codespell_lib" ];
    check = ''
      ${run ''"$out/bin/codespell" --version'' "^2\\.4\\.3$"}
      printf 'the teh word\n' > "$W/t.txt"
      ${run ''"$out/bin/codespell" t.txt'' "teh ==> the"}
    ''; };
  # nix-update (MIT): updates the version and hashes of a nixpkgs package. As nixpkgs (setuptools), less its makeWrapperArgs PATH
  # (nix, nix-prefetch-git, nixpkgs-review): ../python.nix adds no bash wrapper, so it runs them from the user's PATH, as
  # ./py-dd1.nix's nixpkgs-review does. Check: --help (nixpkgs' checkPhase).
  nix-update = buildPythonApplication { pname = "nix-update"; version = "1.16.0";
    src = gh "Mic92/nix-update" "refs/tags/v1.16.0" "8ff7be4c3d421dc6885c398330defd963d016a1ffb74b9c58091adf41a67282b";
    build-system = [ setuptools ]; pythonImportsCheck = [ "nix_update" ];
    check = run ''"$out/bin/nix-update" --help'' "usage: nix-update"; };
}
