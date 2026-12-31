# The solnix package set, as nixpkgs' default.nix is nixpkgs'. On a solnix system
# NIX_PATH names this tree as both <solnix> and <nixpkgs> (modules/config/
# nix-channel.nix), and the root channel subscription unpacks the same tree:
#   nix-env -iA solnix.htop        nix-build '<solnix>' -A tmux
#   nix-env -f '<nixpkgs>' -iA htop        nix-shell -p htop
# Of the arguments nixpkgs takes, config and overlays are accepted and ignored. system is this machine's, as in nixpkgs;
# anything but aarch64-solaris gets the x86_64-solaris set, so the tree still evaluates on Linux.
{ system ? builtins.currentSystem or "x86_64-solaris", ... }:
let
  solnix = (import ./lib/host-pkgs.nix { system = if system == "aarch64-solaris" then system else "x86_64-solaris"; }).solnix;

  # nix-env installs a package's meta.outputsToInstall, or every output when it has none.
  # solnix packages carry no meta, so nix-env would also fetch (or build) each -debug
  # output. This is nixpkgs' default (pkgs/stdenv/generic/check-meta.nix): bin or out,
  # plus man. A package's own meta wins, as in nixpkgs. Only meta changes, so the
  # derivations and their outputs stay the same.
  withOutputsToInstall = v:
    let
      has = o: builtins.elem o (v.outputs or [ "out" ]);
      outputsToInstall = [ (if has "bin" then "bin" else "out") ] ++ (if has "man" then [ "man" ] else [ ]);
    in v // { meta = { inherit outputsToInstall; } // (v.meta or { }); };
  isDerivation = v: builtins.isAttrs v && (v.type or null) == "derivation";

  # nix-shell -p <names> evaluates
  #   with import <nixpkgs> args; (pkgs.runCommandCC or pkgs.runCommand) "shell" { buildInputs = [ <names> ]; } ""
  # then runs (import <nixpkgs> {}).bashInteractive and sources $stdenv/setup if there is one
  # (nix's src/nix-build/nix-build.cc). nixpkgs' stdenv does not evaluate here, so this
  # runCommand is the minimal one: bash, with its inputs' bin directories and coreutils on
  # PATH (lib/run-command/setup). It has no compiler, phases, or hooks.
  runCommand = name: env: buildCommand: derivation ({
    inherit name buildCommand;
    inherit (solnix.bash) system;
    builder = "${solnix.bash}/bin/bash";
    args = [ "-c" ". $stdenv/setup; eval \"$buildCommand\"" ];
    stdenv = builtins.path { name = "solnix-run-command"; path = ./lib/run-command; };
    initialPath = [ solnix.coreutils ];
  } // env);

  self = builtins.mapAttrs (_: v: if isDerivation v then withOutputsToInstall v else v) solnix // {
    pkgs = self;
    inherit runCommand;
    bashInteractive = self.bash;
  };
in
self
