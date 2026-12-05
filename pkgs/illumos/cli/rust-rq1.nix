# cli/rust-rq1.nix -- Rust tools the build queue has user-request jobs for (lane recipes1, 2026-12-05), as ./rust-rl2.nix: nixpkgs
# f4a03c0 by-name attrs whose only missing input was rustPlatform. On cargoPkg (../cargo.nix): pname and version are the queue job's,
# each source pinned by its tarball sha256 (its unpacked tree's NAR hash = nixpkgs' src hash, measured), its `cargo vendor --locked`
# by our FOD's NAR hash (measured; nixpkgs' cargoHash is for its own fetcher). Build flags nixpkgs'. A new file: no served drv moves.
{ cargoPkg, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  crate = n: v: sha256: { url = "https://static.crates.io/crates/${n}/${v}/download"; inherit sha256; };
  fake = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  pkg = a: cargoPkg ({ vendorHash = fake; } // a);
in {
  # typos (MIT OR Apache-2.0): a source code spell checker (the workspace's default member, typos-cli). Check: a misspelling found.
  typos = pkg { vendorHash = "sha256-1gj2zdFtX5NxcKCq5SoWTZsvlYEKkxBW4at5wXQbV5c="; pname = "typos"; version = "1.51.1"; src = gh "crate-ci/typos" "refs/tags/v1.51.1" "6dfe9ff8720e476ae93b4c4749270c4afb608694deb7bd6af4ecb09d222e6ddb";
    pkg = "typos-cli"; bins = "typos";
    check = ''
      ${chk ''"$out/bin/typos" --version'' "^typos-cli 1\\.51\\.1"}
      printf 'the teh word\n' > "$W/t.txt"
      ${chk ''"$out/bin/typos" --format brief "$W/t.txt"'' "\`teh\` should be"}
    ''; };
  # cargo-machete (MIT): find unused dependencies in a Cargo.toml. Check: a crate declaring a dependency its source never uses.
  cargo-machete = pkg { vendorHash = "sha256-j4bQttQJ2B/gd4sgJZ+cfG9UoBhXIgLi8Jrh3+g+yxI="; pname = "cargo-machete"; version = "0.9.2"; src = gh "bnjbvr/cargo-machete" "refs/tags/v0.9.2" "5a87108967c369a73100d71cad56a5ad9ffd1c544ce8b5793c6a22a687dadb2a";
    bins = "cargo-machete";
    check = ''
      mkdir -p "$W/m/src"; printf '[package]\nname = "m"\nversion = "0.1.0"\nedition = "2021"\n[dependencies]\nlibc = "0.2"\n' > "$W/m/Cargo.toml"
      printf 'fn main() {}\n' > "$W/m/src/main.rs"
      ${chk ''"$out/bin/cargo-machete" "$W/m"'' "libc"}
    ''; };
  # cargo-mutants (MIT): mutation testing for Rust. Check: it lists the mutants of a one-function crate (no build needed).
  cargo-mutants = pkg { vendorHash = "sha256-asJdr82vTg1myf33lPTbC3yLe4MFTul9xkG9Vtj9iVg="; pname = "cargo-mutants"; version = "27.1.0"; src = gh "sourcefrog/cargo-mutants" "refs/tags/v27.1.0" "e57d8c31a8edee7d9265949aef896768729c824626897938e98a5d162a82bda0";
    bins = "cargo-mutants";
    # fs2's allocate() has no illumos arm; illumos libc has posix_fallocate (the Linux one), as rust-extra.nix's ast-grep.
    prep = ''vfix fs2 src/unix.rs "'          target_os = \"nacl\"))]\npub fn allocate'" "'          target_os = \"nacl\", target_os = \"illumos\"))]\npub fn allocate'"'';
    check = ''
      ${chk ''"$out/bin/cargo-mutants" mutants --version'' "^cargo-mutants 27\\.1\\.0"}
      mkdir -p "$W/mu/src"; printf '[package]\nname = "mu"\nversion = "0.1.0"\nedition = "2021"\n' > "$W/mu/Cargo.toml"
      printf 'pub fn two() -> u32 { 2 }\n' > "$W/mu/src/lib.rs"
      ${chk ''"$out/bin/cargo-mutants" mutants --list -d "$W/mu"'' "replace two -> u32 with"}
    ''; };
  # cargo-deb (MIT): build Debian packages from Cargo projects. Check: --version (packaging needs a built crate and dpkg's tools).
  cargo-deb = pkg { vendorHash = "sha256-SCZZQJH6ptsowl5IKdL+w5FcUVtn/Ypz/I0cMCNAmBE="; pname = "cargo-deb"; version = "3.8.0"; src = gh "kornelski/cargo-deb" "refs/tags/v3.8.0" "30e73f94b32fe6ba06fe5338e6095f0dfc22d7bb9daa16aea9c8af6fdca8b618";
    bins = "cargo-deb"; check = chk ''"$out/bin/cargo-deb" --version'' "3\\.8\\.0"; };
  # cargo-hack (Apache-2.0 OR MIT): cargo subcommand for feature-powerset and multi-version testing. The crates.io tarball, as
  # nixpkgs. Check: its feature powerset of a two-feature crate, printed without building it (--print-command-list).
  cargo-hack = pkg { vendorHash = "sha256-dUKg1pfTim4Gcvh5K+LoudVp7/jyNG6+EMlPGNUd+4Q="; pname = "cargo-hack"; version = "0.6.45"; src = crate "cargo-hack" "0.6.45" "3570c04182c76b68872933e4b8d72d72d664b177c9b76a40e8808f840ba82996";
    bins = "cargo-hack";
    check = ''
      ${chk ''"$out/bin/cargo-hack" hack --version'' "^cargo-hack 0\\.6\\.45"}
    ''; };
}
