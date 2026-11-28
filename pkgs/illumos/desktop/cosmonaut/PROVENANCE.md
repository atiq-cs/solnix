# PROVENANCE: pkgs/illumos/desktop/cosmonaut (the solnix graphical installer)

## Upstream

| field | value |
| --- | --- |
| upstream | RazorfinOS-org/cosmonaut-installer, https://github.com/RazorfinOS-org/cosmonaut-installer |
| commit | `5c4b93bb205616879cb38f78809d925a75dbd713` ("chore: bump workspace version to 0.4.0", 2026-07-05) |
| author | Ahmed Adan (all 14 commits) |
| licence | GPL-3.0-only (LICENSE, Cargo.toml `license`) |
| fetched as | `https://codeload.github.com/RazorfinOS-org/cosmonaut-installer/tar.gz/5c4b93bb205616879cb38f78809d925a75dbd713` |
| tarball sha256 | `917377c1ae52910f1662db3a077b1a2c91f62d988388319907a2bb7804a48026` |
| fetched on | 2026-11-23, by img10 (identical to img8's `git clone` of the same commit: `diff -r` empty) |

The package (`cosmonaut-installer` in ../cosmic-extra.nix) builds from that tarball.  Nothing upstream is
vendored here; this directory holds only the solnix changes, applied in the build's prep step.

## Why this installer

No System76 libcosmic installer exists (Pop!_OS ships the GTK 3 pop-os/installer).  cosmonaut-installer is
a libcosmic wizard with a root D-Bus daemon and a CLI, so it fits the COSMIC desktop solnix already builds.
Its engine is Linux-only (sgdisk, mkfs, LUKS, bootc, BLS) and is replaced; its GUI, daemon and CLI are kept.
The maintainer chose it (option B) on 2026-11-23; the comparison is in the img8 lane's GUI-DESIGN.md, kept outside the tree.

## What solnix changes

- `solnix-engine/`: a new crate, package `solnix-engine`, wired in as
  `cosmonaut-engine = { path = "crates/solnix-engine", package = "solnix-engine" }`, so every
  `cosmonaut_engine::` use in the GUI, daemon and CLI keeps its name.  It runs `solnix-generate-config`,
  writes configuration.nix from the answers, pins the flake to the media's revision, and runs
  `solnix-install --flake` through pfexec with the answers in its environment and the passwords in a
  0600 file (SOLNIX_PW_FILE).  It uses only crates already in upstream's Cargo.lock, because the vendor
  directory is fixed by that lock and the build is offline.
- `cosmonaut-solnix.patch`: the GUI keeps welcome, disk (whole disk, optional ZFS mirror), encryption
  (none, or a ZFS passphrase on the home datasets), a new user page (computer name, administrator,
  optional root password, time zone), confirm, progress and done.  The daemon drops Wi-Fi, TPM and the
  disk/OS probe, gains Reboot (no logind), and runs until SMF stops it.  The CLI takes the spec as a JSON
  file (`--spec`), so no password reaches argv.
- Removed in prep: upstream's bootc engine (`crates/cosmonaut-engine`), the vendored NetworkManager
  subscription crate (`vendor/`), and the image, layout and Wi-Fi pages with their helpers.
