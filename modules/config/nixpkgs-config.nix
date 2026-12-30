# modules/config/nixpkgs-config.nix -- nixpkgs.config.{allowUnfree, allowUnfreePredicate}: the NixOS opt-in for unfree
# packages (nixos/modules/misc/nixpkgs.nix declares nixpkgs.config; pkgs/stdenv/generic/check-meta.nix enforces it).
#   nixpkgs.config.allowUnfree = true;
#   nixpkgs.config.allowUnfreePredicate = p: builtins.elem (lib.getName p) [ "nvidia-linux-userspace" ];
# solnix's pkgs is not instantiated from nixpkgs (lib/host-pkgs.nix), so there is no check-meta to run: each unfree
# package in pkgs.solnix is a function of the opt-in, and the module that wants one calls it with
# config.nixpkgs.config.allowUnfreePackage <pkg name> (true when allowUnfree, or when the predicate admits a
# { pname, name } record, the attributes lib.getName reads).  Only these two keys exist: solnix has no
# allowUnfreePackages, allowBroken, or the rest of nixpkgs' config yet.
{ config, lib, ... }:
let
  cfg = config.nixpkgs.config;
in
{
  options.nixpkgs.config = {
    allowUnfree = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Allow packages with an unfree licence (nixpkgs' config.allowUnfree). Off: the base system stays free.";
    };
    allowUnfreePredicate = lib.mkOption {
      type = lib.types.functionTo lib.types.bool;
      default = _: false;
      defaultText = lib.literalExpression "_: false";
      example = lib.literalExpression ''p: builtins.elem (lib.getName p) [ "nvidia-linux-userspace" ]'';
      description = "Allow only the unfree packages this function admits (nixpkgs' config.allowUnfreePredicate).";
    };
    allowUnfreePackage = lib.mkOption {
      type = lib.types.functionTo lib.types.bool;
      internal = true;
      readOnly = true;
      default = pname: cfg.allowUnfree || cfg.allowUnfreePredicate { inherit pname; name = pname; };
      description = "Whether the opt-in admits the unfree package named pname (read by the modules that build one).";
    };
  };
}
