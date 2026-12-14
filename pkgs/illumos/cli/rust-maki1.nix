# cli/rust-maki1.nix -- maki (the maintainer's Rust TUI coding agent) on rust199
# (../cargo.nix cargoPkg), targeting x86_64-unknown-illumos.  A big Cargo workspace
# (843 crates); we build only the `maki` binary (-p maki).  A new file, so no served drv moves.
#
# Risk crates surveyed in the vendored tree (github:gburd/maki @ f436db09):
#   TLS (aws-lc): reqwest -> rustls 0.23 on the aws-lc-rs backend, also pulled by tokio-rustls
#     (maki-agent) and opentelemetry-otlp (maki-otel, tls-aws-lc); not optional.  aws-lc-sys 0.47's
#     cc builder keys its source list on target_arch only (reuses the linux_x86_64 gas asm for any
#     non-Windows/non-Apple x86_64), carries an illumos __EXTENSIONS__ define, and uses the
#     universal pre-generated bindings (no bindgen/libclang), so the cc path builds on illumos with
#     only a C compiler.  Kept aws-lc rather than switching rustls to ring (the smallest working TLS).
#   notify 9.0.0-rc.7: RecommendedWatcher aliases to PollWatcher on any target that is not
#     linux/android/freebsd+flag/windows/macos/openbsd/netbsd/dragonfly/ios, i.e. illumos gets the
#     poll backend automatically (illumos has neither inotify nor kqueue).  No fixup; functional via poll.
#   mlua 0.12 / luau0-src: the vendored Luau C++ builds through cc-rs with flag_if_supported and no
#     OS hard-gate.  tree-sitter 0.27 + grammars: portable C via cc.  No fixups unless a build shows one.
{ cargoPkg, chk }:
let
  pkg = a: cargoPkg a;
in {
  maki = pkg {
    pname = "maki";
    version = "0.7.0-gburd-f436db09";
    # codeload tarball at the pinned rev (the nix-config flake input maki-src).
    src = { url = "https://codeload.github.com/gburd/maki/tar.gz/f436db09f84ed4fe861e2ca6fc2998042c28d023";
            sha256 = "8cca965dd9efe9323f516a418bd6d24613832340a7b348c044a0f50981a19c39"; };
    # the `cargo vendor --locked` FOD NAR hash (826 crates; captured on floki with cargo 1.99.1,
    # the same version as rust199; ORCH's first build confirms it, else it fails with the real value).
    vendorHash = "sha256-yjEL5CnYjueJXj2hKN7ZskHJZ3srsdAa8brQ3aThzMA=";
    # a workspace: build only the maki binary (nix-config's --bin maki).
    pkg = "maki";
    bins = "maki";
    check = chk ''"$out/bin/maki" --version'' "^maki 0\\.7\\.0";
  };
}
