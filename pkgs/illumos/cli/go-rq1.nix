# cli/go-rq1.nix -- Go tools the build queue has user-request jobs for (lane recipes1, 2026-12-05), as ./go-gl3.nix: nixpkgs f4a03c0
# by-name attrs that miss only buildGoModule, on goPkg (CGO off, store tools). pname and version are the queue job's; ldflags and
# subPackages nixpkgs'. Sources pinned by sha256 (each tarball's unpacked NAR hash = nixpkgs' src hash, measured), vendor dirs by the
# NAR hash of our `go mod vendor` FOD (measured; nixpkgs' vendorHash is for its own fetcher). A new file: no served drv moves.
{ goPkg, go_1_27, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pkg = a: goPkg ({ storeOnly = true; goPkgs = go_1_27; } // a);
in {
  # vegeta (MIT): an HTTP load testing tool and library. The check encodes a target list and reports on an empty result set.
  vegeta = pkg { pname = "vegeta"; version = "12.13.0"; src = gh "tsenart/vegeta" "refs/tags/v12.13.0" "4a360c815f5a8bdcae6db184860788696bb1c63d6999cc676e47690fc8b659e5";
    vendorHash = "sha256-v3GM6w+aeRlTFG9kcpGxt41vPDIaBIxJaRjhst669uw="; subPkgs = ".";
    ldflags = "-s -w -X main.Version=12.13.0 -X main.Commit=03ca49e9b419c106db29d687827c4c823d8b8ece -X main.Date=1970-01-01T00:00:00Z";
    check = ''
      ${chk ''"$out/bin/vegeta" -version'' "Version: 12\\.13\\.0"}
      # port 9 (discard) is closed on a build host: every request fails at connect, so the report counts them and needs no network
      printf 'GET http://127.0.0.1:9/\n' | "$out/bin/vegeta" attack -rate=10 -duration=1s > "$W/r.bin"
      ${chk ''"$out/bin/vegeta" report "$W/r.bin"'' "Requests +\\[total, rate, throughput\\] +10,"}
    ''; };
  # restic (BSD-2-Clause): fast, encrypted, deduplicated backups. nixpkgs' patch only skips a test that fails as root; no test runs
  # here. The check backs a directory up into a local repository and restores it.
  restic = pkg { pname = "restic"; version = "0.19.1"; src = gh "restic/restic" "refs/tags/v0.19.1" "bb9b1a19040744d26d8a79be029d4e6b189c45ccc9d8831d7fe367d3c33df725";
    vendorHash = "sha256-UqAYX55TCLL8Lbj2pKzmMQs/AnG5Es86E6iddfc79m0="; subPkgs = "./cmd/restic";
    check = ''
      ${chk ''"$out/bin/restic" version'' "^restic 0\\.19\\.1"}
      export RESTIC_PASSWORD=t RESTIC_REPOSITORY="$W/repo" RESTIC_CACHE_DIR="$W/rcache"
      mkdir -p "$W/data" "$W/back"; printf 'hello restic\n' > "$W/data/f.txt"
      "$out/bin/restic" init > /dev/null; "$out/bin/restic" backup --host b "$W/data" > /dev/null
      "$out/bin/restic" restore latest --target "$W/back" > /dev/null
      ${chk ''cat "$W/back$W/data/f.txt"'' "^hello restic$"}
    ''; };
  # gotestsum (Apache-2.0): runs `go test` and prints a readable summary. The check formats a canned `go test -json` stream.
  gotestsum = pkg { pname = "gotestsum"; version = "1.13.0"; src = gh "gotestyourself/gotestsum" "refs/tags/v1.13.0" "e64d58e1bf4f4c4b82b3a703ed5046ea2b4eb827d2a7ba2ead3216bb5fb85547";
    vendorHash = "sha256-mOpOv9fvgxeKdWNgJmUyo+zCqWQ2zUfxqS57VahJqXM="; subPkgs = ".";
    ldflags = "-s -w -X gotest.tools/gotestsum/cmd.version=1.13.0";
    check = ''
      # --version prints debug.ReadBuildInfo's module version, "(devel)" for any source build (nixpkgs' -X names no variable)
      ${chk ''"$out/bin/gotestsum" --version'' "^gotestsum version "}
      printf '%s\n' '{"Action":"run","Package":"p","Test":"TestA"}' '{"Action":"pass","Package":"p","Test":"TestA","Elapsed":0}' \
        '{"Action":"pass","Package":"p","Elapsed":0}' > "$W/t.json"
      ${chk ''"$out/bin/gotestsum" --raw-command --format testname -- cat "$W/t.json"'' "DONE 1 tests"}
    ''; };
  # overmind (MIT): a Procfile process manager on tmux. The check is its help text: running it needs a tmux server.
  overmind = pkg { pname = "overmind"; version = "2.5.1"; src = gh "DarthSim/overmind" "refs/tags/v2.5.1" "d616b89465d488878ed2e1f79e66f8af5b5c2f1d3cf75c2b08e04fb04752d187";
    vendorHash = "sha256-yxPvL55+oalcdktdyUupOqCkq2unHssQ9d9DsB1J8Lk="; subPkgs = ".";
    check = chk ''"$out/bin/overmind" --version'' "2\\.5\\.1"; };
  # golangci-lint (GPL-3.0-or-later): a fast linters runner for Go. The check lints a one-file module with go vet's printf check,
  # on the store go (GOCACHE/GOPATH under $W, no network: the module has no dependency).
  golangci-lint = pkg { pname = "golangci-lint"; version = "2.15.0"; src = gh "golangci/golangci-lint" "refs/tags/v2.15.0" "5411598703f014f1128b209f3d46da6f9f2c99a68783c90f846b4db1c8c08742";
    vendorHash = "sha256-SfcKCLinE04jaz1P0O0if81sD8I6qCQs1iLSPZH5dQ4="; subPkgs = "./cmd/golangci-lint";
    ldflags = "-s -w -X main.version=2.15.0 -X main.commit=v2.15.0 -X main.date=1970-01-01T00:00:00Z";
    check = ''
      ${chk ''"$out/bin/golangci-lint" version'' "version 2\\.15\\.0"}
      mkdir -p "$W/gl"; printf 'module gl\n\ngo 1.22\n' > "$W/gl/go.mod"
      printf 'package main\n\nimport "fmt"\n\nfunc main() { fmt.Printf("%%d\\n", "x") }\n' > "$W/gl/m.go"
      export PATH="$go/bin:$PATH" GOFLAGS=-mod=mod GOPROXY=off GOCACHE="$W/gc" GOLANGCI_LINT_CACHE="$W/glc"
      ${chk ''cd "$W/gl" && "$out/bin/golangci-lint" run --default=none --enable=govet ./...'' "printf: fmt.Printf format %d has arg"}
    ''; };
}
