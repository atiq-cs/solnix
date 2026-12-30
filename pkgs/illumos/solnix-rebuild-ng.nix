# solnix-rebuild-ng -- the Python nixos-rebuild-ng ported to solnix, shipped
# ALONGSIDE the Bash solnix-rebuild (modules/system/activation/default.nix).
#
# nixos-rebuild-ng is upstream NixOS's Python reimplementation of nixos-rebuild
# (nixpkgs pkgs/by-name/ni/nixos-rebuild-ng; module nixos_rebuild, entry point
# nixos-rebuild).  Upstream is making it the default; solnix tracks that.  Its
# runtime is pure Python stdlib (no third-party dependency), so it runs on the
# native solnix python3 (cli/c-dev.nix, 3.13).
#
# The source under src/ports/solnix-rebuild-ng/src is VERBATIM upstream (nixpkgs
# rev 7f81d69, the rev solnix pins its nixpkgs to); the solnix delta is one
# patch, src/ports/solnix-rebuild-ng/solnix-illumos.patch, applied here.  The
# patch maps ng's three Linux/NixOS assumptions onto the solnix equivalents the
# Bash solnix-rebuild already uses:
#   - the flake attr is solnixConfigurations."<host>", not nixosConfigurations;
#   - the toplevel is marked by `activate` (its switch-to-configuration analog's
#     entry point), not a `nixos-version` file solnix does not create;
#   - the help/program name is solnix-rebuild-ng.
# ng's switch-to-configuration call needs no patch: it already drops systemd-run
# when /run/systemd/system is absent (it always is on illumos), so it execs
# <toplevel>/bin/switch-to-configuration <action> directly, exactly as the Bash
# port does.  "Bootloader install" on NixOS = the beadm BE menu on solnix, which
# that switch-to-configuration writes on `boot`; --install-bootloader is a no-op
# flag here.
#
# OUTPUT: $out/lib/python3.13/site-packages/nixos_rebuild (the module),
#         $out/bin/solnix-rebuild-ng and $out/bin/nixos-rebuild-ng (the launchers,
#         the second an alias as the Bash port aliases nixos-rebuild).
{ python3, gnupatch, coreutils, gnugrep, gnused, system ? "x86_64-solaris"
, pythonFixup ? ./python-fixup.py
, src ? builtins.path { path = ../../src/ports/solnix-rebuild-ng; name = "solnix-rebuild-ng-src";
    filter = path: type: baseNameOf path != "__pycache__"; }
}:

derivation {
  name = "solnix-rebuild-ng"; pname = "solnix-rebuild-ng";
  inherit system src;
  py = "${python3}/bin/python3";
  patch = "${gnupatch}/bin/patch";
  fixup = pythonFixup;
  builder = "/usr/bin/bash";
  # coreutils for mktemp/cp/mkdir/chmod/rm/cat, gnugrep and gnused for the
  # constants.py substitution and the self-check; the native python3 and
  # gnupatch for the patch + byte-compile.  Store tools only (gate A1).
  PATH = "${coreutils}/bin:${gnugrep}/bin:${gnused}/bin:${python3}/bin:${gnupatch}/bin";
  SOURCE_DATE_EPOCH = "315532800";   # as mk-src-pkg: reproducible pyc timestamps
  args = [ "-c" ''
    set -eu
    export PYTHONDONTWRITEBYTECODE=1 PYTHONHASHSEED=0 PYTHONNOUSERSITE=1
    site="lib/python3.13/site-packages"

    # Work in a private copy of the vendored (verbatim upstream) tree, apply the
    # solnix patch, then install the module into site-packages.
    W=$(mktemp -d /tmp/solnix-rebuild-ng.XXXXXX)
    trap 'cd /; rm -rf "$W"' EXIT
    cp -r "$src/src" "$W/s"; chmod -R u+w "$W/s"
    ( cd "$W/s" && "$patch" -p1 < "$src/solnix-illumos.patch" ) \
      || { echo "FATAL: solnix-illumos.patch did not apply (re-vendor + refresh it)" >&2; exit 1; }

    # constants.py build-time substitution (upstream's postPatch substituteInPlace):
    # the program name and, with no manpage shipped, WITH_SHELL_FILES=false so
    # --help prints argparse help rather than execing man(1).
    c="$W/s/nixos_rebuild/constants.py"
    grep -q '@executable@' "$c" && grep -q '@withShellFiles@' "$c" \
      || { echo "FATAL: constants.py substvars missing (upstream shape changed)" >&2; exit 1; }
    sed -i -e 's/@executable@/solnix-rebuild-ng/' -e 's/@withShellFiles@/false/' "$c"

    mkdir -p "$out/$site"
    cp -r "$W/s/nixos_rebuild" "$out/$site/nixos_rebuild"

    # The console_scripts entry point (pyproject: nixos-rebuild = nixos_rebuild:main)
    # as a launcher.  printf (not a heredoc) so the Nix-string indentation does
    # not leak into the shebang.  Mode 0755 (owner-writable) because python-fixup
    # wrap rewrites each launcher in place to add the sitedir preamble; the
    # final mode is 0755 as nixpkgs' wrapPythonPrograms leaves bin scripts.
    mkdir -p "$out/bin"
    printf '#!%s\nimport sys\nfrom nixos_rebuild import main\nsys.exit(main())\n' "$py" > "$out/bin/solnix-rebuild-ng"
    # nixos-rebuild-ng alias, as the Bash port aliases nixos-rebuild.
    cp "$out/bin/solnix-rebuild-ng" "$out/bin/nixos-rebuild-ng"
    chmod 0755 "$out/bin/solnix-rebuild-ng" "$out/bin/nixos-rebuild-ng"

    # wrap: the sitedir preamble on each launcher (nixpkgs wrapPythonPrograms);
    # it rewrites the launchers in place, so they must stay owner-writable here.
    "$py" "$fixup" wrap "$out" "$out/$site"
    # byte-compile the module to checked-hash pyc (SOURCE_DATE_EPOCH makes the
    # timestamp reproducible, --invalidation-mode checked-hash makes PEP 552
    # flag 3), so the read-only (but on illumos root-writable) store never gets a
    # runtime-written __pycache__.  python-fixup pyc then verifies every pyc is
    # checked-hash and drops any that names $out (shipped as source only).
    "$py" -m compileall -q -f -j1 -o 0 -o 1 --invalidation-mode checked-hash "$out/$site" >/dev/null
    "$py" "$fixup" pyc "$out"

    # self-check: the launcher's top-level imports load and --help prints usage
    # with the solnix program name (proves the whole module imports and the CLI
    # parses, with no solnix host needed).
    "$out/bin/solnix-rebuild-ng" --help > "$W/help" 2>&1 \
      || { echo "FATAL: solnix-rebuild-ng --help failed" >&2; cat "$W/help" >&2; exit 1; }
    grep -q '^usage: solnix-rebuild-ng ' "$W/help" \
      || { echo "FATAL: --help did not print the solnix-rebuild-ng usage" >&2; cat "$W/help" >&2; exit 1; }
    "$out/bin/nixos-rebuild-ng" --help > /dev/null 2>&1 \
      || { echo "FATAL: nixos-rebuild-ng alias --help failed" >&2; exit 1; }
    echo "solnix-rebuild-ng: module installed, launchers wrapped, --help OK" >&2
  '' ];
}
