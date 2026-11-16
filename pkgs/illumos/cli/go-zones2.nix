# cli/go-zones2.nix -- lane zones2 (2026-11-16): the docker CLI and solnix-dockerd (DOCKER-PLAN.md P0/P1). A new file: no served drv moves.
# docker-client and docker 29.9.2 are the x86 queue's jobs (pname = the queue's): nixpkgs' docker is client-only off Linux
# (clientOnly ? !isLinux), so both are the CLI (Apache-2.0), built as upstream's scripts/with-go-mod.sh does: docker/cli has no
# go.mod, vendor.mod/vendor.sum stand in for it, -mod=vendor from its committed vendor/. Static (CGO=0), stdlib net for the socket.
# solnix-dockerd (MIT, src/solnix-dockerd, Go stdlib only): the Docker Engine API subset over solnix-brand zones (modules/config/docker.nix).
{ goPkg, chk }:
let
  v = "29.9.2";
  cliTree = derivation { name = "docker-cli-${v}-unpacked"; system = "builtin"; builder = "builtin:unpack-channel"; channelName = "tree";
    src = import <nix/fetchurl.nix> { url = "https://codeload.github.com/docker/cli/tar.gz/refs/tags/v${v}";
      sha256 = "e3b1fab5e2ee2d6b63b8ce0e8bbd08d6f54c0537c470332f2c345ab997233409"; }; };
  # nixpkgs' cli-system-plugin-dir-from-env.patch (pkgs/applications/virtualization/docker, nixpkgs 7f81d69, verbatim): the CLI
  # also reads plugins from $DOCKER_CLI_PLUGIN_DIRS, which bin/docker sets to the system profile's (NixOS's wrapper does the same)
  cli = pname: goPkg { inherit pname; version = v; tree = cliTree;
    treeFix = "patch -p1 < ${../patches/docker-cli-system-plugin-dir-from-env.patch}; ln -s vendor.mod go.mod; ln -s vendor.sum go.sum";
    vendorHash = null; subPkgs = "./cmd/docker";
    # nixpkgs' make dynbinary: GITCOMMIT = cliRev (v<version>), BUILDTIME pinned
    ldflags = "-X github.com/docker/cli/cli/version.Version=${v} -X github.com/docker/cli/cli/version.GitCommit=v${v} -X github.com/docker/cli/cli/version.BuildTime=1970-01-01T00:00:00Z";
    man = ''
      mkdir -p $out/libexec/docker; mv $out/bin/docker $out/libexec/docker/docker
      printf '%s\n' '#!/bin/sh' \
        'export DOCKER_CLI_PLUGIN_DIRS="''${DOCKER_CLI_PLUGIN_DIRS:+$DOCKER_CLI_PLUGIN_DIRS:}/run/current-system/sw/libexec/docker/cli-plugins"' \
        "exec $out/libexec/docker/docker \"\$@\"" > $out/bin/docker
      chmod 555 $out/bin/docker
    '';
    check = chk ''"$out/bin/docker" --version'' "Docker version 29\\.9\\.2, build v29\\.9\\.2"; };
in {
  docker-client = cli "docker-client";
  docker = cli "docker";
  solnix-dockerd = goPkg { pname = "solnix-dockerd"; version = "0.1.0"; tree = ../../../src/solnix-dockerd; vendorHash = null;
    check = chk ''"$out/bin/solnix-dockerd" -h'' "install-env"; };
}
