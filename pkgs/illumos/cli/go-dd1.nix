# cli/go-dd1.nix -- Go tools of the maintainer's nix-config (lane dd1, 2026-11-18), as ./go-nc1.nix: nixpkgs f4a03c0 attrs that miss
# only buildGoModule, on goPkg storeOnly. pname and version are the queue job's; ldflags and subPackages nixpkgs'. Sources pinned by
# sha256, vendor dirs by the NAR hash of our go mod vendor FOD (measured). Statically linked (CGO=0). A new file: no served drv moves.
{ goPkg, go_1_27, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pkg = a: goPkg ({ storeOnly = true; } // a);
  # a source tarball unpacked by Nix (builtin:unpack-channel, as go.nix does for src), for goPkg's `tree`
  unpacked = name: s: derivation { inherit name; system = "builtin"; builder = "builtin:unpack-channel";
    src = import <nix/fetchurl.nix> { inherit (s) url sha256; }; channelName = "tree"; };
in {
  # gopls (BSD-3-Clause): the Go language server, from golang/tools' gopls module (nixpkgs' modRoot = gopls). gopls/go.mod has no
  # replace into the parent module (it requires golang.org/x/tools by version), so the module is built on its own: the tree is
  # gopls/ alone.
  gopls = pkg { goPkgs = go_1_27; pname = "gopls"; version = "0.24.0";
    tree = unpacked "golang-tools-gopls-0.24.0" (gh "golang/tools" "refs/tags/gopls/v0.24.0" "5ecc22f581cafe4039873e2f28e0d045efecfb0dfc6ea51ee1345daa694cb6a9");
    # the copy is $out/tree: it becomes gopls/ alone (the parent module's files would make `go mod vendor` see a nested module);
    # the rest moves aside to $out/parent, which go-pkg-build.sh never reads
    treeFix = ''[ -f gopls/go.mod ] && ! grep -q "^replace" gopls/go.mod || { echo "FATAL: gopls module anchor" >&2; exit 1; }
      cd ..; mv tree parent; mv parent/gopls tree'';
    vendorHash = "sha256-lkktddmoZZejTQ6s0cFS12mFEuFFNtybqiPMZODL6oc="; subPkgs = "."; ldflags = "-X main.version=v0.24.0";
    check = chk ''"$out/bin/gopls" version'' "v0\\.24\\.0"; };
  # croc (MIT): send files and folders from one computer to another (PAKE relay), with nixpkgs' bash/zsh completions.
  croc = pkg { goPkgs = go_1_27; pname = "croc"; version = "11.5.5"; src = gh "schollz/croc" "refs/tags/v11.5.5" "1263e430cd62654438c9724072b7d5587e9930ca0e687d65b3dd8917ec0141df";
    vendorHash = "sha256-VIeFDPoYm20lf6nFJmgobujyxNhquffBxVCya8L9uX4="; subPkgs = "."; ldflags = "";
    # src/diskusage: illumos has statvfs, not statfs: its netbsd arm (unix.Statvfs, f_frsize units) as diskusage_illumos.go (a
    # _netbsd.go name builds on netbsd only, whatever its go:build line)
    prep = ''d=src/diskusage
      for f in diskusage.go statfs_unix.go; do grep -q "^//go:build !windows && !netbsd" $d/$f || { echo "FATAL: croc diskusage tag anchor $f" >&2; exit 1; }
        sed -i "s#^//go:build !windows && !netbsd#& \\&\\& !illumos#" $d/$f; done
      grep -qx "//go:build netbsd" $d/diskusage_netbsd.go || { echo "FATAL: croc netbsd tag anchor" >&2; exit 1; }
      sed "s#^//go:build netbsd\$#//go:build illumos#" $d/diskusage_netbsd.go > $d/diskusage_illumos.go'';
    man = ''mkdir -p $out/share/bash-completion/completions $out/share/zsh/site-functions
      cp src/install/bash_autocomplete $out/share/bash-completion/completions/croc
      cp src/install/zsh_autocomplete $out/share/zsh/site-functions/_croc'';
    check = chk ''"$out/bin/croc" --version'' "^croc version v?11\\.5\\.5"; };
  # chroma (MIT): the syntax highlighter CLI (cmd/chroma, its own module: nixpkgs' modRoot). Its go.mod replaces the chroma library
  # with ../../, the repo root; goPkg builds the module at the tree's top, so cmd/chroma becomes the tree and the rest of the repo
  # (the library module) moves inside it as chroma-v2/, the replace pointed there (a nested go.mod: its own module).
  chroma = pkg { goPkgs = go_1_27; pname = "chroma"; version = "2.27.0";
    tree = unpacked "chroma-2.27.0" (gh "alecthomas/chroma" "refs/tags/v2.27.0" "45deb53e12a92cea43e797ed3d1edde0bf6ca7492d454126506e35e8822863a1");
    treeFix = ''grep -qx "replace github.com/alecthomas/chroma/v2 => ../../" cmd/chroma/go.mod || { echo "FATAL: chroma replace anchor" >&2; exit 1; }
      cd ..; mv tree repo; mv repo/cmd/chroma tree; mv repo tree/chroma-v2; sed -i "s#=> ../../\$#=> ./chroma-v2#" tree/go.mod'';
    vendorHash = "sha256-PaIA/8Vb/M3hq19hn+GZ7rm9UBh12hNWv8+7AyslX1w="; subPkgs = ".";
    ldflags = "-X=main.version=2.27.0 -X=main.commit=v2.27.0 -X=main.date=1970-01-01T00:00:00Z";
    check = chk ''"$out/bin/chroma" --version && printf "x = 1\\n" > t.py && "$out/bin/chroma" -f html -l python t.py'' "class=\"chroma\""; };
}
