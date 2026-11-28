# cli/rust-port1.nix -- Rust tools of the maintainer's workstation (lane port1, 2026-11-25), as ./rust-dd1.nix: on cargoPkg (../cargo.nix),
# each source pinned by its tarball sha256, its `cargo vendor --locked` by our FOD's NAR hash (nixpkgs' cargoHash is for its own
# fetcher). Build flags nixpkgs f4a03c0's. A new file: no served drv moves.
{ cargoPkg, chk, nix }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  pkg = a: cargoPkg a;
in {
  # nil (MIT OR Apache-2.0): a language server for Nix. Its build.rs asks the store nix for the builtins and their docs (`nix
  # __dump-language`, `nix eval --store dummy://`), as nixpkgs' nativeBuildInputs nix, with a scratch NIX_STATE_DIR (nixpkgs'
  # preBuild). nixpkgs also bakes nixfmt in as the default formatter (CFG_DEFAULT_FORMATTER); solnix has no nixfmt yet, so nil
  # formats only with a formatter set in its configuration. waitpid-any (async-lsp's client monitor) has no illumos arm: one on
  # procfs, ./rust-fixups/waitpid-any-illumos.rs. Check: --version, and an LSP initialize answered with capabilities.
  nil = pkg { vendorHash = "sha256-eLNPZifqctSg24nuYbGRtnKQ9cgjBXECXt+Q6z64EPQ="; pname = "nil"; version = "2026-07-23"; src = gh "oxalica/nil" "refs/tags/2026-07-23" "432c8a920fca31e7201d91cc0a7c8388e2934a94ce83f98c37eb29368cd67d4c";
    pkg = "nil"; bins = "nil";
    prep = ''
      d=$(echo $V/waitpid-any); cp ${./rust-fixups/waitpid-any-illumos.rs} $d/src/illumos.rs
      vfix waitpid-any src/lib.rs "'#[cfg(windows)]\n#[path = \"./windows.rs\"]\nmod imp;'" "'#[cfg(windows)]\n#[path = \"./windows.rs\"]\nmod imp;\n\n#[cfg(target_os = \"illumos\")]\n#[path = \"./illumos.rs\"]\nmod imp;'"
      new=$(digest -a sha256 $d/src/illumos.rs); sed -i "s|\"files\":{|\"files\":{\"src/illumos.rs\":\"$new\",|" $d/.cargo-checksum.json
    '';
    env = ''export CFG_RELEASE=2026-07-23 PATH="${nix}/bin:$PATH" NIX_STATE_DIR="$W/nix-state" NIX_CONF_DIR="$W/nix-conf"; mkdir -p "$NIX_CONF_DIR"'';
    check = chk ''"$out/bin/nil" --version'' "^nil 2026-07-23$" + chk ''b='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"processId":null,"rootUri":null,"capabilities":{}}}'
      { printf 'Content-Length: %d\r\n\r\n%s' "''${#b}" "$b"; sleep 3; } | "$out/bin/nil" | head -c 600'' "\"capabilities\""; };
}
