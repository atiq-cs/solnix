# lib/home-manager-pkgs.nix -- the pkgs a home-manager configuration is evaluated
# with on solnix: lib/host-pkgs.nix (pkgs.solnix.* and the plain-derivation
# writers) plus the nixpkgs-shaped surface home-manager's own modules call.
#
# Why a separate set: NixOS gives home-manager a full nixpkgs, and the
# x86_64-solaris nixpkgs stdenv does not evaluate (home-manager's misc/nixpkgs.nix
# re-imports pkgs.path, which recurses infinitely on x86_64-solaris) and its
# bootstrap is in no cache. This is the same choice mkPkgs makes for systems: plain
# derivations over solnix's own from-source tools, so a user's home builds on the
# host that runs it, with nothing from a Linux builder.
#
# Measured against home-manager db7d5e23 (release-26.05): the module set calls
# lib, path (for nixos/modules/misc/{assertions,meta}.nix), formats, stdenv
# (hostPlatform.isLinux/isDarwin, shellDryRun), runCommand/runCommandLocal with
# passAsFile and stdenv's substituteInPlace, writeTextFile with checkPhase,
# writeShellScript (a #! line), replaceVars, linkFarm, buildEnv with postBuild,
# lndir/xorg.lndir, and the activation PATH tools bash, coreutils, diffutils,
# findutils, gettext, gnugrep, gnused, jq, ncurses. Anything else a module needs
# fails at eval with "attribute ... missing", which names the gap.
#
# Added for the module surface a real configuration reached for (SOLNIX-TEAM-REPORT
# F7): writeShellApplication, emptyDirectory, callPackage, mkShell, runCommandCC,
# and a formats.toml that does not build a Rust helper (see the override at the end).
#
# Usage (a flake's home configuration for a solnix host):
#   pkgs = import "${solnix}/lib/home-manager-pkgs.nix" {
#     hostPkgs = solnix.lib.mkPkgs { };
#     nixpkgs = nixpkgs.outPath;  # a SOURCE for lib and pkgs-lib; nothing is built from it
#   };
# then homeManagerConfiguration { inherit pkgs; modules = [ ...
#   { _module.args.pkgs = lib.mkForce pkgs; } ]; }  -- the mkForce stops
# home-manager's nixpkgs module from re-importing pkgs.path for the system.
{ hostPkgs, nixpkgs, system ? "x86_64-solaris" }:

let
  lib = import (nixpkgs + "/lib");
  s = hostPkgs.solnix;
  plat = lib.systems.elaborate system;

  # The builders' PATH: the GNU tools home-manager's scripts are written against
  # (realpath -m, ln -T, find -printf ...), ahead of the base OS.
  tools = [ s.coreutils s.findutils s.gnused s.gnugrep s.diffutils s.jq s.lndir s.bash ];
  toolPath = lib.makeBinPath tools + ":/usr/bin:/usr/sbin";
  bashBin = "${s.bash}/bin/bash";

  # stdenv's substituteInPlace / substitute, the --subst-var-by and --replace*
  # forms. Bash parameter expansion, not sed, so a replacement may hold any text
  # (home-manager substitutes multi-line shell into its scripts).
  setup = builtins.toFile "solnix-hm-setup.sh" ''
    substituteStream() {
      local content=$1; shift
      while [ $# -gt 0 ]; do
        case $1 in
          --subst-var-by) content=''${content//"@$2@"/"$3"}; shift 3 ;;
          --replace|--replace-fail|--replace-warn|--replace-quiet)
            content=''${content//"$2"/"$3"}; shift 3 ;;
          *) echo "substitute: unsupported argument $1" >&2; return 1 ;;
        esac
      done
      printf '%s' "$content"
    }
    substitute() {
      local input=$1 output=$2; shift 2
      local content; content=$(cat "$input"; printf x); content=''${content%x}
      if [ -e "$output" ]; then chmod +w "$output"; fi
      substituteStream "$content" "$@" > "$output"
    }
    substituteInPlace() { local f=$1; shift; substitute "$f" "$f" "$@"; }
  '';

  # Attrs a nixpkgs derivation accepts that a bare derivation must not see (they
  # would become env vars at best, or a non-string type error).
  dropAttrs = [ "nativeBuildInputs" "buildInputs" "preferLocalBuild" "allowSubstitutes" "meta" "passthru" ];

  # nativeBuildInputs are honoured the nixpkgs way: their bin/ goes on PATH
  # (home-manager's message catalogue runs gettext's msgfmt, not the base OS one).
  runCommand = name: env: script: derivation ({
    inherit name system;
    builder = bashBin;
    PATH = lib.makeBinPath (env.nativeBuildInputs or [ ]) + ":" + toolPath;
    # errexit only, no nounset/pipefail: what nixpkgs' stdenv leaves set when a
    # build script runs (bash -e, and setup.sh restores the caller's options).
    # home-manager's scripts rely on it (home-files reads an unset
    # seenTargets[...] entry as a test).
    args = [ "-e" "-c" ''
      . ${setup}
      ${script}
    '' ];
  } // builtins.removeAttrs env dropAttrs);

  writeTextFile = { name, text, executable ? false, destination ? "", checkPhase ? "", ... }:
    runCommand name { inherit text; passAsFile = [ "text" ]; } ''
      target=$out${destination}
      mkdir -p "$(dirname "$target")"
      cp "$textPath" "$target"
      ${lib.optionalString executable ''chmod +x "$target"''}
      ${checkPhase}
    '';

  writeShellScript = name: text: writeTextFile {
    inherit name; executable = true;
    text = "#!${bashBin}\n" + text;
    checkPhase = ''${bashBin} -n "$target"'';
  };

  pkgs = hostPkgs // s // {
    inherit lib system runCommand writeTextFile writeShellScript;
    path = nixpkgs;
    config = { };
    overlays = [ ];
    stdenv = {
      inherit system;
      hostPlatform = plat; buildPlatform = plat; targetPlatform = plat;
      inherit (plat) isLinux isDarwin isSunOS;
      shell = bashBin;
      shellDryRun = "${bashBin} -n -O extglob";
    };
    stdenvNoCC = pkgs.stdenv;
    buildPackages = pkgs;
    runtimeShell = bashBin;
    bashInteractive = s.bash;
    runCommandLocal = runCommand;
    writeText = name: text: writeTextFile { inherit name text; };
    writeScript = name: text: writeTextFile { inherit name text; executable = true; };
    writeShellScriptBin = name: text: writeTextFile {
      inherit name; executable = true; destination = "/bin/${name}";
      text = "#!${bashBin}\n" + text;
    };
    # nixpkgs' writeShellApplication, minus the shellcheck checkPhase (no GHC/
    # shellcheck on this set): a /bin/<name> script with the chosen bash options,
    # runtimeInputs on PATH ahead of the inherited one, and runtimeEnv exported.
    # bash -n is the only check, as writeShellScript above. A home-manager module
    # that wraps a command (programs.*.package built from writeShellApplication)
    # evaluates against this instead of failing at "attribute ... missing".
    writeShellApplication = { name, text, runtimeInputs ? [ ], runtimeEnv ? null
      , bashOptions ? [ "errexit" "nounset" "pipefail" ], inheritPath ? true, ... }:
      writeTextFile {
        inherit name; executable = true; destination = "/bin/${name}";
        text = "#!${bashBin}\n"
          + lib.concatMapStrings (o: "set -o ${o}\n") bashOptions
          + lib.optionalString (runtimeEnv != null)
              (lib.concatStrings (lib.mapAttrsToList (n: v: "${lib.toShellVar n v}\nexport ${n}\n") runtimeEnv))
          + "export PATH=\"" + lib.concatStringsSep ":"
              (lib.optional (runtimeInputs != [ ]) (lib.makeBinPath runtimeInputs)
               ++ lib.optional inheritPath "$PATH") + "\"\n\n" + text;
        checkPhase = ''${bashBin} -n "$target"'';
      };
    # nixpkgs' runCommandCC is runCommandWith with a cc stdenv; this set has no
    # compiler stdenv, and nixpkgs itself keeps cc out of the minimal shell
    # ("we shouldn't force the user to have a cc in scope"). runCommand already
    # puts the build tools on PATH, so it is the honest stand-in; a module or
    # `nix-shell -p` that reaches for runCommandCC gets a working runCommand.
    runCommandCC = runCommand;
    # nixpkgs' emptyDirectory: an empty $out. Dropped the fixed-output hash (this
    # set builds unsandboxed, so a plain mkdir is reproducible without it).
    emptyDirectory = runCommand "empty-directory" { } "mkdir $out";
    # nixpkgs' mkShell, for a nix-shell environment a home-manager module declares
    # (devShells, programs.*.extraPackages collected into a shell). It is consumed
    # by nix-shell, not built for its output; the buildPhase records the inputs,
    # as nixpkgs' mkShell does, so a realised $out is a valid (if internal) path.
    mkShell = { name ? "nix-shell", packages ? [ ], inputsFrom ? [ ], shellHook ? "", ... }@attrs:
      let merge = n: (attrs.${n} or [ ])
            ++ lib.subtractLists inputsFrom (lib.flatten (lib.catAttrs n inputsFrom));
      in runCommand name ({
        nativeBuildInputs = packages ++ merge "nativeBuildInputs";
        buildInputs = merge "buildInputs";
        shellHook = lib.concatStringsSep "\n" (lib.catAttrs "shellHook" (lib.reverseList inputsFrom ++ [ attrs ]));
      } // builtins.removeAttrs attrs [ "name" "packages" "inputsFrom" "shellHook" "nativeBuildInputs" "buildInputs" ])
        "export > $out";
    # nixpkgs' callPackage: call a function with the arguments it names filled from
    # this set, overridable by the second argument (home-manager's pkgs-lib and a
    # few modules import a file this way).
    callPackage = lib.callPackageWith pkgs;
    replaceVars = src: vars: runCommand (baseNameOf (toString src)) { } (''
      cp ${src} $out
    '' + lib.concatStrings (lib.mapAttrsToList (k: v: ''
      substituteInPlace $out --subst-var-by ${k} ${lib.escapeShellArg (toString v)}
    '') vars));
    linkFarm = name: entries:
      let list = if builtins.isList entries then entries
                 else lib.mapAttrsToList (name: path: { inherit name path; }) entries;
      in runCommand name { } (''
        mkdir -p $out
      '' + lib.concatMapStrings (e: ''
        mkdir -p "$(dirname "$out/${e.name}")"
        ln -s ${e.path} "$out/${e.name}"
      '') list);
    # lib/build-env.nix plus nixpkgs' postBuild hook (home-manager's
    # home.extraProfileCommands), run in the merged tree.
    buildEnv = args:
      let
        env = hostPkgs.buildEnv (builtins.removeAttrs args [ "postBuild" "meta" "passthru" ]);
        post = args.postBuild or "";
      in if post == "" then env else runCommand args.name { } ''
        cp -RP ${env} $out
        chmod -R u+w $out
        ${post}
      '';
    xorg = { inherit (s) lndir; };
    # programs.info wants the texinfo built with the interactive `info` reader
    # (nixpkgs names it texinfoInteractive). The in-tree texinfo (packages.nix)
    # builds against ncurses, so it ships that reader; the alias names it.
    texinfoInteractive = s.texinfo;
  };

  # pkgs-lib's formats, with one override. The raw set has them all, but
  # formats.toml.generate builds a Rust helper (json2x) through rustPlatform,
  # which this minimal set has no compiler stdenv for; home-manager modules that
  # emit TOML (programs.atuin.settings, programs.bottom.settings) then fail to
  # BUILD even though the attribute evaluates (SOLNIX-TEAM-REPORT F7). We replace
  # generate with a python3 json-to-toml writer: the module system renders the
  # value to JSON, and a self-contained script (no third-party module) emits TOML
  # for the shapes settings-style options produce -- scalars, nested tables, and
  # arrays, including arrays of tables.
  rawFormats = (import (nixpkgs + "/pkgs/pkgs-lib") { inherit lib pkgs; }).formats;
  json2tomlPy = builtins.toFile "solnix-json2toml.py" ''
    import json, sys

    def key(k):
        import re
        return k if re.fullmatch(r"[A-Za-z0-9_-]+", k) else json.dumps(k)

    def scalar(v):
        if isinstance(v, bool):
            return "true" if v else "false"
        if isinstance(v, (int, float)):
            return json.dumps(v)
        if isinstance(v, str):
            return json.dumps(v)
        if isinstance(v, list):
            return "[" + ", ".join(scalar(x) for x in v) + "]"
        raise SystemExit("json2toml: unsupported inline value: %r" % (v,))

    def is_table(v):
        return isinstance(v, dict)

    def is_table_array(v):
        return isinstance(v, list) and v and all(isinstance(x, dict) for x in v)

    def emit(table, path, out):
        # scalars and inline arrays first, so they belong to this table header
        for k, v in table.items():
            if not is_table(v) and not is_table_array(v):
                out.append("%s = %s" % (key(k), scalar(v)))
        for k, v in table.items():
            np = path + [k]
            if is_table(v):
                out.append("")
                out.append("[%s]" % ".".join(key(p) for p in np))
                emit(v, np, out)
            elif is_table_array(v):
                for item in v:
                    out.append("")
                    out.append("[[%s]]" % ".".join(key(p) for p in np))
                    emit(item, np, out)

    data = json.load(open(sys.argv[1]))
    if not isinstance(data, dict):
        raise SystemExit("json2toml: top-level value must be a table")
    lines = []
    emit(data, [], lines)
    open(sys.argv[2], "w").write("\n".join(lines).lstrip("\n") + "\n")
  '';
  tomlFormat = _: {
    type = lib.types.toml;
    generate = name: value: runCommand name { nativeBuildInputs = [ s.python3 ]; valueJson = builtins.toJSON value; passAsFile = [ "valueJson" ]; }
      "${s.python3}/bin/python3 ${json2tomlPy} \"$valueJsonPath\" \"$out\"";
  };
in
pkgs // { formats = rawFormats // { toml = tomlFormat; }; }
