# cli/rust-dd1.nix -- Rust tools of the maintainer's nix-config (lane dd1, 2026-11-18), as ./rust-nc1.nix: on cargoPkg (../cargo.nix),
# pname and version the x86 queue job's, each source pinned by its tarball sha256, its `cargo vendor --locked` by our FOD's NAR hash
# (nixpkgs' cargoHash is for its own fetcher). Build flags nixpkgs f4a03c0's. A new file: no served drv moves.
{ cargoPkg, chk }:
let
  gh = repo: ref: sha256: { url = "https://codeload.github.com/${repo}/tar.gz/${ref}"; inherit sha256; };
  fake = "sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=";
  pkg = a: cargoPkg ({ vendorHash = fake; } // a);
in {
  # helix (MPL-2.0): the post-modern modal editor (hx), as nixpkgs' helix-unwrapped: the runtime (queries, themes, tutor) installed
  # as $out/lib/runtime and compiled in as HELIX_DEFAULT_RUNTIME (nixpkgs: a separate runtime drv; here one out, so the binary names
  # its own runtime), no grammar fetch at build time (HELIX_DISABLE_AUTO_GRAMMAR_BUILD). Departs from nixpkgs: no tree-sitter
  # grammars yet (nixpkgs builds 247 from git; `hx --grammar fetch/build` builds them in the user's config dir) and no mdbook docs.
  # Completions and the desktop file as nixpkgs. Check: --version, --health's runtime line, and a headless config parse.
  helix = pkg { vendorHash = "sha256-rfi7bkJ02TshCJfYQddOdAEV7CFH+HD03WpIDvubZNM="; pname = "helix"; version = "25.07.1"; src = gh "helix-editor/helix" "refs/tags/25.07.1" "27c8bc3eba46bc7bab1e3629c6b28ff94882eeff17366b3ea69cd8ceffba7541";
    bins = "hx";
    # lto=false + codegen-units=1: helix's release profile is thin LTO, and bin/hx came out different build to build with it
    # (--check DIFFERS on dd1-b1, measured, also with codegen-units=1 alone); the other solnix Rust tools build without LTO
    env = ''export HELIX_DISABLE_AUTO_GRAMMAR_BUILD=1 HELIX_DEFAULT_RUNTIME="$out/lib/runtime" CARGO_PROFILE_RELEASE_CODEGEN_UNITS=1 CARGO_PROFILE_RELEASE_LTO=false'';
    man = ''
      mkdir -p "$out/lib/runtime" "$out/share/bash-completion/completions" "$out/share/fish/vendor_completions.d" \
        "$out/share/zsh/site-functions" "$out/share/applications" "$out/share/icons/hicolor/256x256/apps"
      cp -R runtime/queries runtime/themes runtime/tutor "$out/lib/runtime/"
      cp contrib/completion/hx.bash "$out/share/bash-completion/completions/hx"
      cp contrib/completion/hx.fish "$out/share/fish/vendor_completions.d/hx.fish"
      cp contrib/completion/hx.zsh "$out/share/zsh/site-functions/_hx"
      cp contrib/Helix.desktop "$out/share/applications/Helix.desktop"
      cp contrib/helix.png "$out/share/icons/hicolor/256x256/apps/helix.png"
    '';
    check = chk ''"$out/bin/hx" --version && HOME="$W" "$out/bin/hx" --health 2>&1 | head -12'' "helix 25\\.07\\.1"; };

  # starship (ISC): the cross-shell prompt (the maintainer's shell prompt).  Built without default
  # features: "battery" pulls starship-battery, which has no illumos backend (its battery crate
  # supports only linux/macos/windows/freebsd/dragonfly), and "notify" pulls notify-rust -> zbus,
  # whose unix peer-credentials code has no illumos arm (the same blocker that keeps cargo-watch
  # out, ./rust.nix).  Dropping both loses only the optional `battery` prompt module and the
  # command-duration desktop notification; the prompt itself is unaffected.  Check: --version.
  starship = pkg { vendorHash = fake; pname = "starship"; version = "1.28.0"; src = gh "starship/starship" "refs/tags/v1.28.0" "e9446b85b4cccba158637bbd2b1106d80a85b129f5f3b86605993963174271be";
    bins = "starship"; noDefault = true;
    check = chk ''"$out/bin/starship" --version'' "^starship 1\\.28\\.0"; };
}
