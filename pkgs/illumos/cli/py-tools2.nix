# cli/py-tools2.nix -- sqlfluff and pgcli for the maintainer's floki home (lane tools2, 2026-12-02) and the Python libraries it needs
# beyond ./py-dd1.nix's and ./py-port1.nix's, on ../python.nix's buildPythonPackage, as ./py-port1.nix: versions, sources
# (pinned by sha256, each equal to nixpkgs 7f81d69's flat or NAR hash, measured), build-systems and dependencies are
# nixpkgs'; libraries carry nixpkgs' drv name (python3.13-<pname>), applications their pname. A new file: no served drv moves.
{ buildPythonPackage, buildPythonApplication, setuptools, flit-core, wheel, chk, dd1, port1, python3, postgresql, world }:
# postgresql: the store PostgreSQL (its libpq.so.5 is what psycopg loads, and pgcli's check runs a throwaway server); world:
# the libc psycopg's ctypes layer loads by path
let
  inherit (dd1) setuptools-scm pluggy pygments click colorama pathspec platformdirs typing-extensions six poetry-core hatchling wcwidth;
  inherit (port1) chardet pytest;
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pypi = n: v: sha256: { url = "https://files.pythonhosted.org/packages/source/${builtins.substring 0 1 n}/${n}/${n}-${v}.tar.gz"; inherit sha256; };
  scm = v: "export SETUPTOOLS_SCM_PRETEND_VERSION=${v}";
  run = cmd: re: chk ''cd "$W" && ${cmd}'' re;
  py = "${python3}/bin/python3";
  lib = a: buildPythonPackage a;
in rec {
  appdirs = lib { pname = "appdirs"; version = "1.4.4"; src = pypi "appdirs" "1.4.4" "7d5d0167b2b1ba821647616af46a749d1c653740dd0d2415100fe26e27afdf41";
    build-system = [ setuptools ]; pythonImportsCheck = [ "appdirs" ]; };
  cached-property = lib { pname = "cached-property"; version = "2.0.1"; src = gh "pydanny/cached-property" "refs/tags/2.0.1" "2680524870b43cdcd729edf49b3042612b8a4d2fa089d9f2e9ce32d8d0d5d3ba";
    build-system = [ setuptools ]; pythonImportsCheck = [ "cached_property" ]; };
  configparser = lib { pname = "configparser"; version = "7.2.0"; src = gh "jaraco/configparser" "refs/tags/v7.2.0" "65ae0daeb8013706122772793ff2cb0f6c00cb01e6be01f28a9018fb39b201f8";
    prep = scm "7.2.0"; build-system = [ setuptools setuptools-scm ]; pythonImportsCheck = [ "backports.configparser" ]; };
  markupsafe = lib { pname = "markupsafe"; version = "3.0.3"; src = gh "pallets/markupsafe" "refs/tags/3.0.3" "f1d9d06c34515dd3ad210ec769da613057b536d11d6c039183b87757a883a254";
    build-system = [ setuptools ]; pythonImportsCheck = [ "markupsafe" ]; };
  jinja2 = lib { pname = "jinja2"; version = "3.1.6"; src = pypi "jinja2" "3.1.6" "0137fb05990d35f1275a587e9aee6d56da821fc83491a0fb838183be43f66d6d";
    build-system = [ flit-core ]; dependencies = [ markupsafe ]; pythonImportsCheck = [ "jinja2" ]; };
  # pyyaml: pure Python here. Its libyaml binding (_yaml) is Cython, which solnix does not package, and setup.py treats that
  # extension as optional: without Cython it builds none (nixpkgs links libyaml through Cython). prep drops Cython from the
  # pyproject's build requirements so pyproject-build's dependency check passes; yaml.CSafeLoader is then absent and
  # yaml.safe_load (what sqlfluff uses) is the pure-Python loader. Check: a round trip.
  pyyaml = lib { pname = "pyyaml"; version = "6.0.3"; src = gh "yaml/pyyaml" "refs/tags/6.0.3" "c7b45011e052458ae79015d5eea3046c37d099023d4b253dde26ee1c29ea2f36";
    prep = ''[ "$(grep -c '^    "Cython' pyproject.toml)" = 2 ] || { echo "FATAL: pyyaml Cython anchor" >&2; exit 1; }
      sed -i '/^    "Cython/d' pyproject.toml'';
    build-system = [ setuptools ]; pythonImportsCheck = [ "yaml" ];
    check = run ''PYTHONPATH="$out/lib/python3.13/site-packages" ${py} -c "import yaml; print(yaml.safe_load(yaml.safe_dump({\"a\": [1, 2]})) == {\"a\": [1, 2]}, hasattr(yaml, \"CSafeLoader\"))"'' "^True False$"; };
  oyaml = lib { pname = "oyaml"; version = "unstable-2021-12-03"; src = gh "wimglenn/oyaml" "d0195070d26bd982f1e4e604bded5510dd035cd7" "b03037b2adbe08cee576d5ba930c7cb5e17e1b911e4e67c49bf7b4f01f243933";
    build-system = [ setuptools ]; dependencies = [ pyyaml ]; pythonImportsCheck = [ "oyaml" ]; };
  # regex: mrab-regex's C extension (_regex), built with the store gcc by setup.py
  regex = lib { pname = "regex"; version = "2026.7.11"; src = gh "mrabarnett/mrab-regex" "refs/tags/2026.7.11" "c2001de53364ef770705ecddb8f401e5d3fc1eff0a3f90a7ef924635a6657c20";
    build-system = [ setuptools ]; pythonImportsCheck = [ "regex" ]; };
  tblib = lib { pname = "tblib"; version = "3.2.2"; src = pypi "tblib" "3.2.2" "e9a652692d91bf4f743d4a15bc174c0b76afc750fe8c7b6d195cc1c1d6d2ccec";
    build-system = [ setuptools ]; pythonImportsCheck = [ "tblib" ]; };
  toml = lib { pname = "toml"; version = "0.10.2"; src = pypi "toml" "0.10.2" "b3bda1d108d5dd99f4a20d24d9c348e91c4db7ab1b749200bded2f839ccbe68f";
    build-system = [ setuptools ]; pythonImportsCheck = [ "toml" ]; };
  tqdm = lib { pname = "tqdm"; version = "4.68.4"; src = pypi "tqdm" "4.68.4" "19829c9673638f2a0b8617da4cdcb927e831cd88bcfcb6e78d42a4d1af131520";
    build-system = [ setuptools setuptools-scm wheel ]; pythonImportsCheck = [ "tqdm" ]; };
  tomli = lib { pname = "tomli"; version = "2.4.1"; src = gh "hukkin/tomli" "2.4.1" "953f60a060852179253efb5d56cd02d0a0ef8b73e560c71e60b609e034b946f7";
    build-system = [ flit-core ]; pythonImportsCheck = [ "tomli" ]; };
  more-itertools = lib { pname = "more-itertools"; version = "11.1.0"; src = gh "more-itertools/more-itertools" "refs/tags/v11.1.0" "685e5ee4b97fc6d7bf8d2b920df48cb1a9ae410d447c2b63c3488674ac2b70a8";
    build-system = [ flit-core ]; dependencies = [ six ]; pythonImportsCheck = [ "more_itertools" ]; };
  typeguard = lib { pname = "typeguard"; version = "4.5.2"; src = pypi "typeguard" "4.5.2" "5a16dcac23502039299c97c8941651bc33d7ea8cc4b2f7d6bbb1b528f6eea423";
    build-system = [ setuptools setuptools-scm ]; dependencies = [ typing-extensions ]; pythonImportsCheck = [ "typeguard" ]; };
  inflect = lib { pname = "inflect"; version = "7.5.0"; src = gh "jaraco/inflect" "refs/tags/v7.5.0" "e554d8c81d0b0113f8a3664a736b08c56a4cffa0ecd7d16389917a0c396966f1";
    prep = scm "7.5.0"; build-system = [ setuptools setuptools-scm ]; dependencies = [ more-itertools typeguard ];
    pythonImportsCheck = [ "inflect" ]; };
  jinja2-pluralize = lib { pname = "jinja2-pluralize"; version = "0.3.0"; src = pypi "jinja2_pluralize" "0.3.0" "df5c2d5017b9b54c0a66cb790cca9fc08945837c3dbfc323589203f1ffb73c1c";
    build-system = [ setuptools ]; dependencies = [ jinja2 inflect ]; pythonImportsCheck = [ "jinja2_pluralize" ]; };
  diff-cover = lib { pname = "diff-cover"; version = "10.2.0"; src = pypi "diff_cover" "10.2.0" "61bf83025f10510c76ef6a5820680cf61b9b974e8f81de70c57ac926fa63872a";
    build-system = [ poetry-core ]; dependencies = [ chardet jinja2 jinja2-pluralize pluggy pygments tomli ];
    pythonImportsCheck = [ "diff_cover" ]; };

  # pgcli's libraries
  prompt-toolkit = lib { pname = "prompt-toolkit"; version = "3.0.52"; src = gh "prompt-toolkit/python-prompt-toolkit" "refs/tags/3.0.52" "50f74f474df47f2f8eaa0ef7b62ef5fc6f35bdccf0c4635ec7d4c42b719bf149";
    build-system = [ setuptools ]; dependencies = [ wcwidth ]; pythonImportsCheck = [ "prompt_toolkit" ]; };
  sqlparse = lib { pname = "sqlparse"; version = "0.5.5"; src = pypi "sqlparse" "0.5.5" "e20d4a9b0b8585fdf63b10d30066c7c94c5d7a7ec47c889a2d83a3caa93ff28e";
    build-system = [ hatchling ]; pythonImportsCheck = [ "sqlparse" ]; };
  configobj = lib { pname = "configobj"; version = "5.0.9"; src = gh "DiffSK/configobj" "refs/tags/v5.0.9" "2bd70f9ce7912679c4ba9c80da289877906db0ca6bd02c3ab545d660e9b60d4f";
    build-system = [ setuptools ]; dependencies = [ six ]; pythonImportsCheck = [ "configobj" ]; };
  tabulate = lib { pname = "tabulate"; version = "0.10.0"; src = gh "astanin/python-tabulate" "refs/tags/v0.10.0" "40ee6fb376080e889632de3bad736528a07203f738648efed41fa327ef7c28e9";
    prep = scm "0.10.0"; build-system = [ setuptools setuptools-scm ]; pythonImportsCheck = [ "tabulate" ]; };
  cli-helpers = lib { pname = "cli-helpers"; version = "2.14.0"; src = pypi "cli_helpers" "2.14.0" "798e0731f2f4d425767cb12a3ad966bf28b5de77a5651662061bb4a66bee8f35";
    build-system = [ setuptools ]; dependencies = [ configobj tabulate wcwidth pygments ]; pythonImportsCheck = [ "cli_helpers" ]; };
  # setproctitle: its C extension (pgcli hides the password from ps with it)
  setproctitle = lib { pname = "setproctitle"; version = "1.3.7"; src = gh "dvarrazzo/py-setproctitle" "refs/tags/version-1.3.7" "e34ad337c3be087da1052e8846c6576a5816e0fcbf0a8ba9dd170e205166e533";
    build-system = [ setuptools ]; pythonImportsCheck = [ "setproctitle" ]; };
  tzlocal = lib { pname = "tzlocal"; version = "5.4.4"; src = gh "regebro/tzlocal" "refs/tags/5.4.4" "a8c505448b1095ba78d59e2182b3feb55322d9289f993b67f8c459b39e1d1502";
    build-system = [ setuptools ]; pythonImportsCheck = [ "tzlocal" ]; };
  # psycopg 3 (LGPL-3.0-only), its pure-Python implementation over libpq through ctypes, as nixpkgs: nixpkgs' ctypes.patch
  # loads the store libpq and libc by path instead of searching for them. nixpkgs also builds psycopg-c (Cython, which
  # solnix does not package), the optional speedup; without it psycopg picks the python implementation. Its "linux" libc
  # branch (fdopen for the notice/trace FILE) runs on Linux only, so libc is named for that line alone. The libraries are
  # the world's and the store PostgreSQL's (postgresql 18.6, served). Check: psycopg.pq names the python impl and libpq 18.
  psycopg = lib { pname = "psycopg"; version = "3.3.4"; src = gh "psycopg/psycopg" "refs/tags/3.3.4" "714f0e916a0d239f42dc0554bab31cd2b79d9d11b7a96cd397116dba7c658abf";
    prep = ''f=psycopg/psycopg/pq/_pq_ctypes.py
      [ "$(grep -c '^if not (libname := find_libpq_full_path()):$' $f)" = 1 ] && [ "$(grep -c '^pq = ctypes.cdll.LoadLibrary(libname)$' $f)" = 1 ] &&
        [ "$(grep -c '^from .misc import find_libpq_full_path, version_pretty$' $f)" = 1 ] || { echo "FATAL: psycopg ctypes anchors" >&2; exit 1; }
      sed -i -e 's|^from .misc import find_libpq_full_path, version_pretty$|from .misc import version_pretty|' \
        -e '/^if not (libname := find_libpq_full_path()):$/,+1d' \
        -e 's|^pq = ctypes.cdll.LoadLibrary(libname)$|pq = ctypes.cdll.LoadLibrary("${postgresql}/lib/amd64/libpq.so.5")|' $f
      cd psycopg'';
    build-system = [ setuptools wheel ]; dependencies = [ typing-extensions ]; pythonImportsCheck = [ "psycopg" ];
    check = run ''PYTHONPATH="$out/lib/python3.13/site-packages:${typing-extensions}/lib/python3.13/site-packages" ${py} -c "import psycopg; print(psycopg.pq.__impl__, psycopg.pq.version() // 10000)"'' "^python 18$"; };
  pgspecial = lib { pname = "pgspecial"; version = "2.2.1"; src = pypi "pgspecial" "2.2.1" "da6c7fcc7bef7bb0132dc2046f74ec6513b1fe6f0c80e5528d630d14b7c4849d";
    build-system = [ setuptools setuptools-scm ]; dependencies = [ click sqlparse psycopg ]; pythonImportsCheck = [ "pgspecial" ]; };

  # pgcli (BSD-3-Clause): the PostgreSQL CLI with completion and syntax highlighting, as nixpkgs' python3Packages.pgcli:
  # its dependencies less the two optional extras nixpkgs adds (keyring and sshtunnel: their closures need cryptography, a
  # Rust extension solnix does not package; pgcli imports both only when asked to use them). pendulum is not a pgcli
  # dependency at 4.5.0. Check (nixpkgs' pytest suite needs pytest-mock and a running server it does not start):
  # --version, then a throwaway PostgreSQL in the build dir (initdb + pg_ctl on a unix socket), and `pgcli --ping`
  # (SELECT 1 through psycopg's libpq, prints PONG) and `pgcli --list` (the database table, formatted by cli_helpers).
  pgcli = buildPythonApplication { pname = "pgcli"; version = "4.5.0";
    src = pypi "pgcli" "4.5.0" "9dce07f5b628068156256cb818e5191a773afe6eeb7054f210fa892813625e3e";
    build-system = [ setuptools setuptools-scm ];
    dependencies = [ pgspecial click pygments prompt-toolkit psycopg sqlparse configobj cli-helpers setproctitle tzlocal ];
    pythonImportsCheck = [ "pgcli" ];
    check = ''
      ${run ''"$out/bin/pgcli" --version'' "^Version: 4\\.5\\.0$"}
      export HOME="$W/h" PGDATA="$W/pgdata" PGHOST="$W/sock"; mkdir -p "$HOME" "$PGHOST"
      "${postgresql}/bin/initdb" -A trust -U pgt "$PGDATA" > "$W/initdb.log" 2>&1 || { tail -5 "$W/initdb.log" >&2; exit 1; }
      "${postgresql}/bin/pg_ctl" -w -o "-k $PGHOST -c listen_addresses=" -l "$W/pg.log" start > /dev/null || { tail -5 "$W/pg.log" >&2; exit 1; }
      # This trap replaces mk-src-pkg's EXIT trap, so it removes $W too (as apps/x11.nix's xvfbStart does).
      trap '"${postgresql}/bin/pg_ctl" -m immediate stop > /dev/null 2>&1 || :; cd /; rm -rf "$W"' EXIT
      ${run ''"$out/bin/pgcli" --ping -h "$PGHOST" -U pgt postgres'' "^PONG$"}
      ${run ''PAGER=cat "$out/bin/pgcli" --list -h "$PGHOST" -U pgt'' "template1"}
      "${postgresql}/bin/pg_ctl" -m fast stop > /dev/null
    ''; };

  # sqlfluff (MIT): the SQL linter and formatter, as nixpkgs' pkgs/by-name/sq/sqlfluff: its dependencies, and its
  # pythonRelaxDeps on click (sqlfluff pins click<8.4.0; the set's click is 8.4.2). nixpkgs' pytest suite needs hypothesis,
  # which solnix does not package, so the check is a smoke test: `--version`, a lint of `select a,B from t` that must report
  # exactly CP02 (identifier case), LT01 (spacing) and LT09 (select targets on new lines), and `fix`, after which the file must lint clean
  # with B lower-cased on a line of its own (the whole parse-lint-fix path).
  sqlfluff = buildPythonApplication { pname = "sqlfluff"; version = "4.2.2";
    src = gh "sqlfluff/sqlfluff" "refs/tags/4.2.2" "2157d3a8aa39b63f6f4f2742006d0ee2a676bc3a0411a1ef31e34a094969ac73";
    prep = ''[ "$(grep -c '^    "click<8.4.0",$' pyproject.toml)" = 1 ] || { echo "FATAL: sqlfluff click anchor" >&2; exit 1; }
      sed -i 's/^    "click<8.4.0",$/    "click",/' pyproject.toml'';
    build-system = [ setuptools wheel ];
    dependencies = [ appdirs cached-property chardet click colorama configparser diff-cover jinja2 oyaml pathspec platformdirs pytest
      regex tblib toml tqdm typing-extensions pyyaml ];
    pythonImportsCheck = [ "sqlfluff" ];
    check = ''
      ${run ''"$out/bin/sqlfluff" --version'' "^sqlfluff, version 4\\.2\\.2$"}
      printf 'select a,B from t\n' > "$W/q.sql"
      ${run ''HOME="$W" "$out/bin/sqlfluff" lint --dialect ansi "$W/q.sql" | grep -o "| [A-Z][A-Z][0-9][0-9] |" | tr -d "| " | sort | tr "\n" " " || :'' "^CP02 LT01 LT09 $"}
      ${run ''HOME="$W" "$out/bin/sqlfluff" fix --dialect ansi "$W/q.sql" > /dev/null; HOME="$W" "$out/bin/sqlfluff" lint --dialect ansi "$W/q.sql" > /dev/null && grep -c "^    b,\?$" "$W/q.sql"'' "^1$"}
    ''; };
}
