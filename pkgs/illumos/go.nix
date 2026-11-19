# go.nix -- Go from source for illumos/amd64: the go1.4 C bootstrap, then each release built
# by the previous one (Go's own bootstrap rule: 1.20+ needs 1.17.13, 1.22 needs 1.20,
# 1.24 needs 1.22, 1.26 needs 1.24). No binary seed. ./go-build.sh does one stage.
# Go binaries NEED libc.so/libsocket.so/libsendfile.so and carry no RUNPATH by default, so
# every stage after 1.4 links with -r <world lib dirs> (cmd/link -r = DT_RUNPATH).
{ gcc, gccLib, world, cacert, gate, tools, python3 }:
let
  rp = "${world}/lib/amd64:${world}/usr/lib/amd64";
  stage = { version, sha256, url ? "https://go.dev/dl/go${version}.src.tar.gz", boot ? null, final ? false }:
    (a: derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); })) {
    name = "go-${version}"; pname = "go"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    src = import <nix/fetchurl.nix> { inherit url sha256; };
    inherit version gcc rp world gate tools python3; gccLibDir = "${gccLib}/lib";
    boot = if boot == null then "" else boot;
    final = if final then "1" else "";
    storeGate = ./store-gate.sh; tsErrnoGate = ./ts-errno-gate.sh; zeroChecksum = ./zero-checksum.sh; pathGate = ./path-gate.sh; illumosBin = ./illumos-bin.sh;
    patchShebangs = ./patch-shebangs.sh;
    TZ = "UTC";   # as mk-src-pkg.nix (store-only): dates the same on every builder
    args = [ ./go-build.sh ];
  };
in rec {
  go_1_4 = stage { version = "1.4-bootstrap-20171003"; url = "https://go.dev/dl/go1.4-bootstrap-20171003.tar.gz";
    sha256 = "f4ff5b5eb3a3cae1c993723f3eab519c5bae18866b5e5f96fe1102f0cb5c3e52"; };
  go_1_17 = stage { version = "1.17.13"; boot = go_1_4;
    sha256 = "a1a48b23afb206f95e7bbaa9b898d965f90826f6f1d1fc0c1d784ada0cd300fd"; };
  go_1_20 = stage { version = "1.20.14"; boot = go_1_17;
    sha256 = "1aef321a0e3e38b7e91d2d7eb64040666cabdcc77d383de3c9522d0d69b67f4e"; };
  go_1_22 = stage { version = "1.22.12"; boot = go_1_20;
    sha256 = "012a7e1f37f362c0918c1dfa3334458ac2da1628c4b9cf4d9ca02db986e17d71"; };
  go_1_24 = stage { version = "1.24.13"; boot = go_1_22;
    sha256 = "639a6204c2486b137df1eb6e78ee3ed038f9877d0e4b5a465e796a2153f858d7"; };
  go_1_26 = stage { version = "1.26.10"; boot = go_1_24; final = true;
    sha256 = "fd63e883ba2f2bfca93c1646b31ebef63e2b1e4d2b317c9789d976a68d81f36f"; };
  # 1.27 for modules that require it (gh 2.103: "go.mod requires go >= 1.27.0", measured).
  go_1_27 = stage { version = "1.27.4"; boot = go_1_26; final = true;
    sha256 = "73cfb8571aec0c01177687db87163d46aa20e9779672772891aa17654d9a6099"; };
  go = go_1_26;
  goRunpath = rp;

  # goPkg { pname; version; src = { url; sha256; }; vendorHash; subPkgs; check; ldflags; man }:
  # nixpkgs' buildGoModule reduced -- `go mod vendor` as a fixed-output derivation, then an
  # offline -mod=vendor build on go_1_26 (./go-pkg-build.sh). vendorHash = null: no vendor dir.
  # storeOnly: accepted and ignored (main's recipes2 flag): in wave6 every goPkg builds on store tools (./go-pkg-build.sh, path-gated).
  # tree: instead of src, an in-repo source dir or an unpacked tarball drv (its tree/), copied to $out/tree (cargo.nix localTree's
  # shape); treeFix runs in the copy. tree = null keeps every existing drv's text.
  goPkg = { pname, version, src ? null, tree ? null, treeFix ? "", vendorHash, subPkgs ? ".", check, ldflags ? "", prep ? "", man ? "", goPkgs ? go_1_26, storeOnly ? true }:
    let
      srcTar = import <nix/fetchurl.nix> { inherit (src) url sha256; };
      # unpacked by Nix (libarchive, in the daemon), as fetch-tarball.nix does: host `tar xzf` on a solnix
      # system is illumos tar, which execs the absent /usr/bin/gzcat and exits 0 with nothing extracted.
      srcTree = if tree != null then derivation { name = "${pname}-${version}-src"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
        PATH = "${tools}/bin"; inherit treeFix;
        dir = if builtins.isPath tree then builtins.path { path = tree; name = "${pname}-src-dir"; } else "${tree}/tree";
        args = [ "-c" "set -eu; mkdir -p $out; cp -RP $dir $out/tree; find $out/tree ! -type l -exec chmod u+w {} +; cd $out/tree; eval \"$treeFix\"" ]; }
      else derivation { name = "${pname}-${version}-src"; system = "builtin"; builder = "builtin:unpack-channel";
        src = srcTar; channelName = "tree"; };
      common = { system = "x86_64-solaris"; builder = "/usr/bin/bash"; src = srcTree; go = goPkgs; inherit tools python3 world; pathGate = ./path-gate.sh; illumosBin = ./illumos-bin.sh;
        inherit rp; storeGate = ./store-gate.sh; tsErrnoGate = ./ts-errno-gate.sh; args = [ ./go-pkg-build.sh ]; };
      vend = derivation (common // { name = "${pname}-${version}-go-vendor"; vendorOnly = "1";
        goVendor = ""; subPkgs = ""; check = ""; ldflags = ""; prep = ""; man = "";
        SSL_CERT_FILE = "${cacert}/etc/ssl/certs/ca-bundle.crt";
        outputHashMode = "recursive"; outputHashAlgo = "sha256"; outputHash = vendorHash; });
    in (a: derivation (a // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON a)); })) (common // {
      name = "${pname}-${version}"; inherit pname version; vendorOnly = ""; outputs = [ "out" "debug" ]; splitDebug = ./split-debug-od.sh; TZ = "UTC";
      goVendor = if vendorHash == null then "" else vend; inherit subPkgs check ldflags prep man; });
}
