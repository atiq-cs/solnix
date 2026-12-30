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
#     Confirmed on the illumos build: aws-lc was NOT the problem; the vendorHash was correct.
#   notify 9.0.0-rc.7: RecommendedWatcher aliases to PollWatcher on any target that is not
#     linux/android/freebsd+flag/windows/macos/openbsd/netbsd/dragonfly/ios, i.e. illumos gets the
#     poll backend automatically (illumos has neither inotify nor kqueue).  No fixup; functional via poll.
#   mlua 0.12 / luau0-src: the vendored Luau C++ builds through cc-rs with flag_if_supported and no
#     OS hard-gate.  tree-sitter 0.27 + grammars: portable C via cc.
#
# wayland-backend 0.3.17 (its pure-Rust SERVER backend, pulled transitively through arboard's
# wayland-data-control clipboard feature): the one crate that needed an illumos fixup.  Upstream
# server_impl has only an epoll (linux) and a kqueue (BSD/macOS) readiness backend; illumos has
# neither, so poll_fd, ret and dispatch_all_clients exist in no cfg arm, and socket.rs uses
# RecvFlags::CMSG_CLOEXEC, which illumos recvmsg lacks (the same class of gap wezterm hit).
# rust-fixups/wayland-backend-illumos.py adds an illumos/solaris arm at each site: poll(2) for
# readiness (rustix::event::poll, documented for illumos) and the fcntl_setfd-after-recvmsg CLOEXEC
# path upstream already uses for macOS.  Linux/BSD builds are untouched (every edit is cfg-gated).
# This gap is invisible on a Linux proof build; only the on-illumos build exposes the cfg(linux) paths.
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
    # the `cargo vendor --locked` FOD NAR hash (826 crates; confirmed correct on the illumos build).
    vendorHash = "sha256-yjEL5CnYjueJXj2hKN7ZskHJZ3srsdAa8brQ3aThzMA=";
    # a workspace: build only the maki binary (nix-config's --bin maki).
    pkg = "maki";
    bins = "maki";
    # illumos arm for wayland-backend's server_impl (poll(2) readiness + post-recvmsg CLOEXEC),
    # then re-stamp the crate's checksum (the patched files are this build's own).
    prep = ''
      "$python3/bin/python3" ${./rust-fixups/wayland-backend-illumos.py} "$V/wayland-backend" \
        || { echo "FATAL: wayland-backend illumos fixup" >&2; exit 1; }
      printf '{"files":{},"package":"%s"}' "$(sed -n 's/.*"package":"\([0-9a-f]*\)".*/\1/p' "$V/wayland-backend/.cargo-checksum.json")" > "$V/wayland-backend/.cargo-checksum.json"
    '';
    check = chk ''"$out/bin/maki" --version'' "^maki 0\\.7\\.0";
  };
}
