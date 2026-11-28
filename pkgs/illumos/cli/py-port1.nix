# cli/py-port1.nix -- Python applications of the maintainer's workstation (lane port1, 2026-11-25: trash-cli, pytest, ranger) and the
# libraries they need, on ../python.nix's buildPythonPackage, as ./py-dd1.nix: versions, sources (pinned by sha256, each equal to
# nixpkgs f4a03c0's flat or NAR hash, measured), build-systems and dependencies are nixpkgs'; libraries carry nixpkgs' drv name
# (python3.13-<pname>), applications their pname. The shared build-system libraries are py-dd1.nix's. A new file: no served drv moves.
{ buildPythonPackage, buildPythonApplication, setuptools, packaging, wheel, chk, world, python3, dd1, file, less }:
let
  # py-dd1.nix's set (its libraries by their bare names)
  inherit (dd1) setuptools-scm six shtab pluggy pygments hatchling hatch-vcs;
  py = "${python3}/bin/python3";
  site = "lib/python3.13/site-packages";
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
  # in-build check: <cmd> run from the build dir, its output must match <re>
  run = cmd: re: chk ''cd "$W" && ${cmd}'' re;
  lib = a: buildPythonPackage a;
in rec {
  # psutil (BSD-3-Clause): process and system information. Its native SunOS backend (psutil/_psutil_sunos.c, libkstat, libnsl,
  # libsocket), linked against the world (deps), so the extension's RUNPATH names the world's libraries.
  psutil = lib { pname = "psutil"; version = "7.2.2"; src = gh "giampaolo/psutil" "refs/tags/release-7.2.2" "38f406bf21acc67e45f414b7980463b2e6e6270ba3616ffd41995d997078cbe6";
    build-system = [ setuptools ]; deps = [ world ]; pythonImportsCheck = [ "psutil" ];
    check = chk ''cd "$W" && PYTHONPATH="$out/${site}" ${py} -c "import psutil, os; p = psutil.Process(os.getpid()); print(psutil.__version__, p.pid == os.getpid(), psutil.cpu_count() > 0, len(psutil.disk_partitions(all=True)) > 0)"'' "^7\\.2\\.2 True True True$"; };
  iniconfig = lib { pname = "iniconfig"; version = "2.3.0"; src = pypi "iniconfig" "2.3.0" "c76315c77db068650d49c5b56314774a7804df16fee4402c1f19d6d15d8c4730";
    prep = scm "2.3.0"; build-system = [ setuptools setuptools-scm ]; pythonImportsCheck = [ "iniconfig" ]; };
  chardet = lib { pname = "chardet"; version = "6.0.0.post1"; src = gh "chardet/chardet" "refs/tags/6.0.0.post1" "d7fb0b75f3b2e579fb04d94639b93737356a83b9473a4442079fc203d607e4ee";
    prep = scm "6.0.0.post1"; build-system = [ hatchling hatch-vcs ]; pythonImportsCheck = [ "chardet" ]; };

  # trash-cli (GPL-2.0-or-later): the freedesktop.org trash can from the command line (trash, trash-put, trash-list, trash-restore,
  # trash-empty, trash-rm), as nixpkgs: setuptools + shtab, psutil and six, its man pages, and nixpkgs' installCheck (a file
  # trashed, listed, and the trash emptied) with a scratch HOME. Completions as nixpkgs' postInstall (--print-completion).
  trash-cli = buildPythonApplication { pname = "trash-cli"; version = "0.26.9.29";
    src = gh "andreafrancia/trash-cli" "refs/tags/0.26.9.29" "33ec648238d291f1fd247bea9a260ab158528e184b3f83c9da10ea792bd4cdd2";
    # wheel: its pyproject's build-system lists it (pyproject-build checks; nixpkgs' hook does not)
    prep = "sed -i '/typing/d' setup.cfg"; build-system = [ setuptools wheel shtab ]; dependencies = [ psutil six ];
    postInstall = ''
      mkdir -p "$out/share/bash-completion/completions" "$out/share/zsh/site-functions"
      for b in trash-empty trash-list trash-restore trash-put trash; do
        for sh in bash zsh; do f="$out/share/bash-completion/completions/$b"; [ $sh = zsh ] && f="$out/share/zsh/site-functions/_$b"
          PYTHONPATH="${shtab}/${site}:${psutil}/${site}:${six}/${site}:$out/${site}" ${py} "$out/bin/$b" --print-completion $sh > "$f"
          [ -s "$f" ] || { echo "FATAL: trash-cli $sh completion for $b" >&2; exit 1; }
        done
      done
    '';
    pythonImportsCheck = [ "trashcli" ];
    check = run ''mkdir -p h && touch h/deleteme && export HOME="$W/h" XDG_DATA_HOME="$W/h/.local/share" && "$out/bin/trash" "$W/h/deleteme" &&
      "$out/bin/trash-list" | grep -q " $W/h/deleteme$" && [ ! -e "$W/h/deleteme" ] && "$out/bin/trash-empty" && [ -z "$("$out/bin/trash-list")" ] &&
      "$out/bin/trash-put" --version'' "^0\\.26\\.9\\.29$"; };

  # pytest (MIT): the test framework (bin/pytest), as nixpkgs' python3Packages.pytest (iniconfig packaging pluggy pygments), by its
  # drv name python3.13-pytest; nixpkgs' testout output (its own suite, for other packages' checks) is not ported. Check: a two-test
  # file, one pass and one expected fail.
  pytest = lib { pname = "pytest"; version = "9.1.1"; src = pypi "pytest" "9.1.1" "1088fbde8f2b49d95a549a195707afa7a76a3ce9bcadc26b6d71f0ffda5fe313";
    prep = scm "9.1.1"; build-system = [ setuptools setuptools-scm ]; dependencies = [ iniconfig packaging pluggy pygments ];
    pythonImportsCheck = [ "pytest" "_pytest" ];
    check = run ''printf 'import pytest\ndef test_a():\n    assert 6 * 7 == 42\n@pytest.mark.xfail\ndef test_b():\n    assert 0\n' > test_x.py && "$out/bin/pytest" -q -p no:cacheprovider test_x.py'' "1 passed, 1 xfailed"; };

  # ranger (GPL-3.0-only): the vim-like console file manager, nixpkgs' unstable revision, with its postPatch: the store less as the
  # pager, scope.sh as the preview script; image previews (w3m) and nixpkgs' pillow/pynvim/sixel extras are not ported (chardet,
  # the encoding detection, is). `file` (mime types) goes on PATH as nixpkgs' makeWrapperArgs, after the launcher's `import sys`.
  # The rc.conf edits name $out, so they run after install and the wheel RECORD lists both rc.conf copies without a hash: a hash
  # over $out differs under `nix-store --check`, which builds at another path and rewrites it (hard1 POLICY (a), measured here).
  # Check: --version, and --copy-config writing the rc.conf that names scope.sh.
  ranger = buildPythonApplication { pname = "ranger"; version = "1.9.4-unstable-2026-09-09";
    src = gh "ranger/ranger" "46e957af9762dd2fcaabfbef4d3c45c16edd1184" "138bcf82ada2b1b21b2e2cac48a81b9d2e87a3e055ce9d6b86773022f155297f";
    prep = ''
      grep -q "^DEFAULT_PAGER = 'less'$" ranger/__init__.py || { echo "FATAL: ranger pager anchor" >&2; exit 1; }
      sed -i "s|^DEFAULT_PAGER = 'less'$|DEFAULT_PAGER = '${less}/bin/less'|" ranger/__init__.py
    '';
    build-system = [ setuptools ]; dependencies = [ chardet ];
    # bin/ranger and bin/rifle: `file` first on PATH, after the launcher's own `import sys` (FAILs if that line is gone)
    postInstall = ''
      for c in "$out/${site}/ranger/config/rc.conf" "$out/share/doc/ranger/config/rc.conf"; do
        grep -q "^#set preview_script ~/.config/ranger/scope.sh$" "$c" || { echo "FATAL: ranger rc.conf anchor $c" >&2; exit 1; }
        sed -i -e "s|/usr/share|$out/share|" -e "s|^#set preview_script ~/.config/ranger/scope.sh$|set preview_script $out/share/doc/ranger/config/scope.sh|" "$c"
      done
      r=$(echo "$out/${site}"/ranger_fm-*.dist-info/RECORD)
      [ "$(grep -c '/config/rc\.conf,sha256=' "$r")" = 2 ] || { echo "FATAL: ranger RECORD anchor" >&2; exit 1; }
      sed -i 's|^\(.*/config/rc\.conf\),sha256=.*$|\1,,|' "$r"
      for b in ranger rifle; do
        ${py} -c 'import sys
p, d = sys.argv[1], sys.argv[2]; s = open(p).read(); a = "\nimport sys\n"
if s.count(a) != 1: sys.exit("FATAL: ranger launcher anchor " + p)
open(p, "w").write(s.replace(a, a + "import os\nos.environ[\"PATH\"] = \"%s/bin\" + os.pathsep + os.environ.get(\"PATH\", \"\")\n" % d))' "$out/bin/$b" ${file}
      done
    '';
    pythonImportsCheck = [ "ranger" ];
    check = run ''"$out/bin/ranger" --version && HOME="$W" "$out/bin/ranger" --copy-config=rc >/dev/null && grep "^set preview_script" "$W/.config/ranger/rc.conf"'' "^set preview_script /nix/store/.*/share/doc/ranger/config/scope\\.sh$"; };
}
