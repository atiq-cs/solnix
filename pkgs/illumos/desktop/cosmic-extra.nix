# desktop/cosmic-extra.nix -- the COSMIC helper apps beyond the core set: System76's cosmic-osk (NixOS
# services.desktopManager.cosmic installs it; Pop!_OS's cosmic-session depends on it), and the cosmic-utils community
# apps cosmic-ext-calendar and cosmic-ext-tweaks.
#
# Each one is graphics/cosmic.nix's cargoApp derivation, taken from cosmic-edit's attrs with its own source, vendor
# FOD, features and install, the way default.nix derives cosmic-term-wgpu. That keeps these files out of graphics/,
# which every COSMIC app takes as its fixups input (fixups = ./.), so adding one here moves no existing COSMIC out.
# The builder (graphics/cosmic-build.sh) runs the vendor fixups, widens libcosmic's linux gates to illumos, links with
# a store RUNPATH, gates the closure, and runs the check (by default `<bin> --help` with every symbol bound).
{ base, openssl, libqalculate, world, libheif, libjpeg-turbo, cosmic-randr, mupdfDeps, libclang, media, glib-networking, pipewire,
  glib, mesa, libDeps }:
let
  a0 = removeAttrs base.drvAttrs [ "buildKey" ];
  # the source tarball, unpacked by Nix as cosmic.nix's unpack does (builtin:unpack-channel)
  unpack = tar: derivation (base.src.drvAttrs // { name = "${tar.name}-unpacked"; src = tar; });
  # the vendor FOD, as cosmic.nix's vendorOf (same builder and PATH), on this app's source
  vendorOf = name: src: narHash: derivation (base.vendor.drvAttrs // {
    name = "${name}-vendor"; inherit src; outputHash = narHash; });
  # mk <attrs>: one app. url/sha256 = its source tarball; the rest overrides cosmic-edit's cargoApp attrs, with its
  # features, install, prep and check reset so none of cosmic-edit's leaks in.
  mk = { pname, version, url, sha256, vendorHash, libDirs ? a0.libDirs, ... }@a:
    let tar = import <nix/fetchurl.nix> { name = "${pname}-${version}.tar.gz"; inherit url sha256; };
        src = unpack tar;
        attrs = a0 // {
          name = "${pname}-${version}"; inherit pname version src libDirs;
          vendor = vendorOf "${pname}-${version}" src vendorHash;
          appFixups = pname; check = ""; prep = ""; cargoArgs = ""; features = ""; install = "";
        } // removeAttrs a [ "url" "sha256" "vendorHash" "libDirs" ];
    in derivation (attrs // { buildKey = builtins.substring 0 16 (builtins.hashString "sha256" (builtins.toJSON attrs)); });
  epoch = repo: "https://codeload.github.com/pop-os/${repo}/tar.gz/refs/tags/epoch-1.11.0";
  # Cargo.toml edit for the apps that name libcosmic's features themselves: drop wgpu (no illumos backend: Instance::new
  # panics, the reason every COSMIC app here is tiny-skia), and where an app keeps libcosmic's default features
  # (x11 among them), take it without them, as cosmic-edit does. Each anchor must match once (FATAL otherwise).
  tomlEdit = edits: ''
    python3 - Cargo.toml <<'EOF'
    import sys
    p = sys.argv[1]; s = open(p).read()
    for old, new in ${builtins.toJSON edits}:
        if s.count(old) != 1: sys.exit("FATAL: Cargo.toml anchor x%d: %r" % (s.count(old), old))
        s = s.replace(old, new)
    open(p, "w").write(s)
    EOF
  '';
in {
  # The on-screen keyboard (a layer-shell client; cosmic-session's Pop!_OS package depends on it). libudev-sys links
  # solnix's libudev (realInput, as cosmic-edit's attrs carry). Dropped: wgpu.
  cosmic-osk = mk {
    pname = "cosmic-osk"; version = "1.11.0"; url = epoch "cosmic-osk";
    sha256 = "bdb94386f451e672c2512ddb65bd0c8691921d5488595d0988fd935ce7e43bb6";
    vendorHash = "sha256-N4zyQ5YF7JjHNQCsYZ3/uUY1VllXc8VyYwhS3N58wLE=";
    bins = "cosmic-osk"; cargoArgs = "-p cosmic-osk";   # the justfile installs only the binary
  };
  # cosmic-utils' calendar (local ICS calendars, no online accounts), at its main-branch commit: no release tag yet.
  cosmic-ext-calendar = mk {
    pname = "cosmic-ext-calendar"; version = "0.1.0-unstable-2026-11-21";
    url = "https://codeload.github.com/cosmic-utils/cosmic-ext-calendar/tar.gz/401898561d5b00d4ca80ce0405cd9671106603d9";
    sha256 = "6a5cc17a88bcb6b14160c991df526c4979b47c82798225f4114f17ea0138fd0d";
    vendorHash = "sha256-n6zvqf4nIznJs5SxrK/OrO0B435+XMKQAeHXA1g07dY=";
    bins = "cosmic-ext-calendar";
    # build.rs asks git for these unless set (no .git in a tarball), as nixpkgs' VERGEN_GIT_SHA = rev
    VERGEN_GIT_SHA = "401898561d5b00d4ca80ce0405cd9671106603d9"; VERGEN_GIT_COMMIT_DATE = "2026-11-21";
    prep = tomlEdit [
      [ "[dependencies.libcosmic]\ngit = \"https://github.com/pop-os/libcosmic.git\"\n"
        "[dependencies.libcosmic]\ngit = \"https://github.com/pop-os/libcosmic.git\"\ndefault-features = false\n" ]
      [ "    # GPU-accelerated rendering\n    \"wgpu\",\n" "" ] ] + ''
      # i18n-embed-fl 0.9.4's fl!() emits one args.insert() per argument in HashMap order, which differs per
      # proc-macro run, so the binary differed between two builds (nix-store --check). 0.10 keeps them in a Vec
      # (source order); here they are emitted sorted by name, and the file's checksum re-stamped.
      f=vendor/i18n-embed-fl-0.9.4/src/lib.rs; o='            for (key, value) in &specified_args {'
      [ "$(grep -cF "$o" $f)" = 1 ] || { echo "FATAL: i18n-embed-fl 0.9.4 anchor" >&2; exit 1; }
      sed -i "s|^$o\$|            let mut sorted_args: Vec<_> = specified_args.iter().collect(); sorted_args.sort_by_key(\|(k, _)\| k.value()); for (key, value) in sorted_args {|" $f
      grep -q 'sorted_args.sort_by_key' $f || { echo "FATAL: i18n-embed-fl 0.9.4 edit" >&2; exit 1; }
      sed -i "s|\"src/lib.rs\":\"[0-9a-f]\{64\}\"|\"src/lib.rs\":\"$(sha256sum $f | cut -d' ' -f1)\"|" vendor/i18n-embed-fl-0.9.4/.cargo-checksum.json
    '';
    install = ''
      install -Dm0644 resources/app.desktop "$out/share/applications/dev.edfloreshz.Calendar.desktop"
      install -Dm0644 resources/app.metainfo.xml "$out/share/metainfo/dev.edfloreshz.Calendar.metainfo.xml"
      icon resources/icons/hicolor/scalable/apps/icon.svg dev.edfloreshz.Calendar.svg
    '';
  };
  # cosmic-utils' calculator: each result is a run of qalc (libqalculate), and the decimal separator a run of locale(1). Both
  # by store path (nixpkgs puts libqalculate on the wrapper's PATH; a store path needs no wrapper and no PATH). Its Cargo.toml
  # names no wgpu and keeps libcosmic's defaults off, so no tomlEdit. Run check: --help reaches main (no display here), and
  # the store qalc it names evaluates 2+2.
  cosmic-ext-calculator = mk {
    pname = "cosmic-ext-calculator"; version = "0.2.1";
    url = "https://codeload.github.com/cosmic-utils/cosmic-ext-calculator/tar.gz/refs/tags/0.2.1";
    sha256 = "3e9adc69fb0226b55a37231437ba8f73258f55bf55605edba67b5f84f014af47";
    vendorHash = "sha256-9J78EQO5ZeIoniiNJvVLGUxRzGByzffHDLlI54XuqUM=";
    bins = "cosmic-ext-calculator";
    prep = ''
      for f in src/app.rs src/app/operations.rs; do
        [ "$(grep -c 'Command::new("qalc")' $f)" = 1 ] || { echo "FATAL: calculator qalc anchor in $f" >&2; exit 1; }
        sed -i 's|Command::new("qalc")|Command::new("${libqalculate}/bin/qalc")|' $f
      done
      [ "$(grep -c 'Command::new("locale")' src/app/operations.rs)" = 1 ] || { echo "FATAL: calculator locale anchor" >&2; exit 1; }
      sed -i 's|Command::new("locale")|Command::new("${world}/usr/bin/locale")|' src/app/operations.rs
      ! grep -rn 'Command::new("[a-z]' src || { echo "FATAL: calculator: a bare-name exec is left" >&2; exit 1; }
    '';
    install = ''
      install -Dm0644 res/app.desktop "$out/share/applications/dev.edfloreshz.Calculator.desktop"
      install -Dm0644 res/metainfo.xml "$out/share/metainfo/dev.edfloreshz.Calculator.metainfo.xml"
      icon res/icons/hicolor/scalable/apps/dev.edfloreshz.Calculator.svg
    '';
    check = ''
      runok cosmic-ext-calculator --help
      # bin/ is the builder's env wrapper; the program is libexec/
      grep -q "${libqalculate}/bin/qalc" "$out/libexec/cosmic-ext-calculator" || { echo "FATAL: calculator does not name the store qalc" >&2; exit 1; }
      [ "$(${libqalculate}/bin/qalc -t 2+2)" = 4 ] || { echo "FATAL: the store qalc" >&2; exit 1; }
    '';
  };
  # System76's image viewer. nixpkgs builds libheif-sys with its embedded libheif and turbojpeg-sys with its bundled
  # libjpeg-turbo (cmake + nasm in nativeBuildInputs); here both link the store libraries through pkg-config instead, the way
  # NixOS links every other -sys crate: the workspace's libheif-rs takes no embedded-libheif (system-deps then probes libheif
  # >= 1.17 by pkg-config) and TURBOJPEG_SOURCE=pkg-config. One copy of each library, and no cmake run inside cargo. The
  # wallpaper action runs cosmic-randr: by store path. Dropped: wgpu (the binary's default feature; wayland stays).
  cosmic-viewer = mk {
    pname = "cosmic-viewer"; version = "1.11.0"; url = epoch "cosmic-viewer";
    sha256 = "9143d8fa1f5e88144b9ab44ebb2f9fee73498fece4a68dda7492866a2cecd691";
    vendorHash = "sha256-9JAQjMS4J05BBI9KAtp5xrHExHJuP+uR8e89mnBMLH8=";
    # libheif.pc's Requires.private (libde265, x265, dav1d), which pkg-config resolves even for a shared link: libheif's deps
    libDirs = "${libheif} ${libheif.drvAttrs.depsArg} ${a0.libDirs}"; bins = "cosmic-viewer";
    features = "wayland"; cargoArgs = "-p cosmic-viewer";
    VERGEN_GIT_SHA = "epoch-1.11.0"; TURBOJPEG_SOURCE = "pkg-config"; TURBOJPEG_DYNAMIC = "1";
    prep = tomlEdit [ [ "  \"embedded-libheif\",\n" "" ] ] + ''
      f=cosmic-viewer/src/app.rs
      [ "$(grep -c 'Command::new("cosmic-randr")' $f)" = 1 ] || { echo "FATAL: viewer cosmic-randr anchor" >&2; exit 1; }
      sed -i 's|Command::new("cosmic-randr")|Command::new("${cosmic-randr}/bin/cosmic-randr")|' $f
      ! grep -rn 'Command::new("[a-z]' --include=*.rs . --exclude-dir=vendor || { echo "FATAL: viewer: a bare-name exec is left" >&2; exit 1; }
      # rfd (the file dialog) gates its xdg-desktop-portal backend on the Linux and BSD target_os list, so on illumos it had no
      # backend at all (E0277, measured). The portal is the same D-Bus API here: openbsd's gates become openbsd or illumos, in
      # src/ and Cargo.toml (ashpd is already in Cargo.lock), and the checksums of the edited files are re-stamped.
      python3 - vendor/rfd <<'EOF'
      import hashlib, json, os, sys
      d = sys.argv[1]; old = 'target_os = "openbsd"'; new = 'target_os = "openbsd", target_os = "illumos"'
      j = json.load(open(os.path.join(d, ".cargo-checksum.json"))); n = 0
      for rel in ["Cargo.toml"] + [os.path.join("src", f) for f in os.listdir(os.path.join(d, "src")) if f.endswith(".rs")]:
          p = os.path.join(d, rel); s = open(p).read()
          if old not in s: continue
          s = s.replace(old, new); open(p, "w").write(s); n += 1
          j["files"][rel] = hashlib.sha256(s.encode()).hexdigest()
      if n < 2: sys.exit("FATAL: rfd illumos widen touched %d files" % n)
      json.dump(j, open(os.path.join(d, ".cargo-checksum.json"), "w"), separators=(",", ":"))
      EOF
    '';
    install = ''
      install -Dm0644 res/com.system76.CosmicViewer.desktop "$out/share/applications/com.system76.CosmicViewer.desktop"
      install -Dm0644 res/com.system76.CosmicViewer.metainfo.xml "$out/share/metainfo/com.system76.CosmicViewer.metainfo.xml"
      for d in res/icons/hicolor/*/; do s=$(basename $d)
        install -Dm0644 "$d/apps/com.system76.CosmicViewer.svg" "$out/share/icons/hicolor/$s/apps/com.system76.CosmicViewer.svg"; done
    '';
    check = ''
      runok cosmic-viewer --help
      for l in libheif.so.1 libturbojpeg.so.0; do
        elfdump -d "$out/libexec/cosmic-viewer" | grep -q "NEEDED.*$l" || { echo "FATAL: viewer does not link the store $l" >&2; exit 1; }
      done
    '';
  };
  # System76's system monitor. Its sysinfo is jackpot51's redox-0.39 fork (0.39.2), which has no illumos backend (the unknown
  # stub: IS_SUPPORTED_SYSTEM false, every list empty). ./sysinfo-0.39.2-illumos.patch carries the backend of sysinfo PR #1741
  # (kstat, /proc, mnttab, ksensor), back-ported to that fork's API; the patch's header says how. The vendored crate's
  # checksums are re-stamped for the files the patch adds or changes, as the calendar's i18n-embed-fl edit. Dropped: nvml (NVIDIA's
  # NVML, dlopen'd by bare name: no illumos build) and wgpu.
  #
  # GPU panel: cosmic-monitor has its OWN platform layer (src/info/platform), not sysinfo's GPU API. Its default_platform()
  # returns a Linux platform that scans /sys/class/drm, which illumos lacks, so the panel shows no GPU. ./cosmic-monitor-illumos-gpu.patch
  # adds src/info/platform/illumos (reports the dGPU and iGPU from the dgputemp/nouveau/i915 kstats) and routes
  # default_platform() to it on illumos. These are the crate's own sources, so no .cargo-checksum re-stamp (that is for vendored
  # crates). The dGPU shows present-but-idle while parked cold (gput_C = -1); reading the EC kstat is passive and does not wake it.
  cosmic-monitor = mk {
    pname = "cosmic-monitor"; version = "1.11.0"; url = epoch "cosmic-monitor";
    sha256 = "c63aef9814982fd6dd1a0527c83bbe29c015154dee32a1ac9ce8f84290afd52b";
    vendorHash = "sha256-IasaYw3qI6wnHxHBTvSH3tk5aJg3CB4u2QU40MblPVA=";
    bins = "cosmic-monitor"; features = "dbus-config,wayland";
    # the patched backend links libsmbios (DMI product/board info), which the world keeps in usr/lib/amd64; the builder puts
    # <dir>/lib/amd64 of each libDirs entry on the RUNPATH, so ${world}/usr is the entry for it
    libDirs = "${world}/usr ${a0.libDirs}";
    prep = ''
      # cosmic-monitor's own platform layer: add the illumos GPU reporter (dGPU + iGPU from kstat) and route to it.
      patch -p1 --no-backup-if-mismatch < ${./cosmic-monitor-illumos-gpu.patch} >&2 || { echo "FATAL: cosmic-monitor illumos GPU patch" >&2; exit 1; }
      grep -q 'mod illumos;' src/info/platform/mod.rs || { echo "FATAL: cosmic-monitor illumos platform not wired" >&2; exit 1; }
      [ -f src/info/platform/illumos/mod.rs ] || { echo "FATAL: cosmic-monitor illumos platform module missing" >&2; exit 1; }
      d=vendor/sysinfo; grep -q '^version = "0.39.2"$' $d/Cargo.toml || { echo "FATAL: cosmic-monitor's sysinfo is not 0.39.2" >&2; exit 1; }
      ( cd $d && patch -p1 --no-backup-if-mismatch < ${./sysinfo-0.39.2-illumos.patch} ) >&2 || { echo "FATAL: sysinfo illumos patch" >&2; exit 1; }
      grep -q 'pub const IS_SUPPORTED_SYSTEM: bool = true;' $d/src/unix/illumos/mod.rs || { echo "FATAL: sysinfo illumos backend missing" >&2; exit 1; }
      # cargo checks every vendored file against .cargo-checksum.json: the sums of the files the patch adds or changes are re-stamped
      python3 - $d <<'EOF'
      import hashlib, json, os, sys
      d = sys.argv[1]; p = os.path.join(d, ".cargo-checksum.json"); j = json.load(open(p)); n = 0
      for root, _, files in os.walk(os.path.join(d, "src")):
          for f in files:
              rel = os.path.relpath(os.path.join(root, f), d)
              h = hashlib.sha256(open(os.path.join(root, f), "rb").read()).hexdigest()
              if j["files"].get(rel) != h: j["files"][rel] = h; n += 1
      if n < 14: sys.exit("FATAL: sysinfo checksum re-stamp touched %d files" % n)
      json.dump(j, open(p, "w"), separators=(",", ":"))
      EOF
      # The installed metainfo is build.rs's xdgen one, written through xmltree's HashMap attributes: their order
      # differed between builds (nix-store --check, 2 of 3). As cosmic-player: attribute-sorted (a BTreeMap) becomes
      # xmltree's default feature, and the file's checksum is re-stamped.
      f=vendor/xmltree/Cargo.toml; o='default = []'
      [ "$(grep -cxF "$o" $f)" = 1 ] || { echo "FATAL: xmltree features anchor" >&2; exit 1; }
      sed -i 's|^default = \[\]$|default = ["attribute-sorted"]|' $f
      grep -qx 'default = \["attribute-sorted"\]' $f || { echo "FATAL: xmltree edit" >&2; exit 1; }
      sed -i "s|\"Cargo.toml\":\"[0-9a-f]\{64\}\"|\"Cargo.toml\":\"$(sha256sum $f | cut -d' ' -f1)\"|" vendor/xmltree/.cargo-checksum.json
      grep -q "$(sha256sum $f | cut -d' ' -f1)" vendor/xmltree/.cargo-checksum.json || { echo "FATAL: xmltree checksum" >&2; exit 1; }
    '';
    install = ''
      install -Dm0644 target/xdgen/com.system76.CosmicMonitor.desktop "$out/share/applications/com.system76.CosmicMonitor.desktop"
      install -Dm0644 target/xdgen/com.system76.CosmicMonitor.metainfo.xml "$out/share/metainfo/com.system76.CosmicMonitor.metainfo.xml"
      for d in res/icons/hicolor/*/; do s=$(basename $d)
        install -Dm0644 "$d/apps/com.system76.CosmicMonitor.svg" "$out/share/icons/hicolor/$s/apps/com.system76.CosmicMonitor.svg"; done
    '';
  };
  # System76's first-login wizard (NixOS installs it with the COSMIC module and its autostart entry starts it on first login).
  # nixpkgs' "nixos" feature: it kills .cosmic-panel-wrapped, the wrapper name NixOS gives the panel; solnix's panel is not
  # wrapped, so the plain build. Every exec by store path. illumos killall(1M) kills EVERY process (it is the shutdown tool), so
  # `killall <panel>` becomes `pkill -x <panel>`, which is what the Linux psmisc killall does. loginctl (OEM-mode logout),
  # timedatectl (timezone) and nm-connection-editor (Wi-Fi) have no solnix counterpart: each runs the world's false(1), so the
  # step reports failure, as it would on a Linux without them.
  # shortcut: the timezone page cannot set the zone (no timedated); wire it to solnix's own zone setting when there is one.
  cosmic-initial-setup = mk {
    pname = "cosmic-initial-setup"; version = "1.11.0"; url = epoch "cosmic-initial-setup";
    sha256 = "4075b2199e634794bea201a12a8732f3dc9355e585191a7fd0be666fe63fe2e5";
    vendorHash = "sha256-EXCTW6ARq0asLloyNe/iJehuGgG4DlCZ7OYC8CWJ4IA=";
    bins = "cosmic-initial-setup"; features = "a11y,wayland"; VERGEN_GIT_SHA = "epoch-1.11.0";
    libDirs = "${openssl} ${a0.libDirs}";
    prep = ''
      e() { [ "$(grep -c "$2" "$1")" = 1 ] || { echo "FATAL: initial-setup anchor $2 in $1" >&2; exit 1; }; sed -i "s|$2|$3|" "$1"; }
      e src/page/layout.rs 'Command::new("killall")' 'Command::new("${world}/usr/bin/pkill").arg("-x")'
      e src/page/language.rs 'Command::new("locale")' 'Command::new("${world}/usr/bin/locale")'
      e src/page/a11y.rs 'Command::new("cosmic-randr")' 'Command::new("${cosmic-randr}/bin/cosmic-randr")'
      e src/main.rs 'Command::new("loginctl")' 'Command::new("${world}/usr/bin/false")'
      e src/page/location.rs 'Command::new("timedatectl")' 'Command::new("${world}/usr/bin/false")'
      e src/page/wifi/mod.rs 'Command::new("nm-connection-editor")' 'Command::new("${world}/usr/bin/false")'
      ! grep -rn 'Command::new("[a-z]' --include=*.rs src || { echo "FATAL: initial-setup: a bare-name exec is left" >&2; exit 1; }
      # crabtime 1.1.4 (a11y.rs's #[crabtime::function]) puts the wall-clock start, the expansion's duration and its
      # pid-keyed output dir in a doc comment of every expansion, so the binary differed between two builds (nix-store
      # --check: the .llvm.<n> suffixes of 8 codegen units). The three become constants, and the file's checksum is re-stamped.
      f=vendor/crabtime-internal/src/lib.rs
      for v in start_time duration output_dir_str; do
        [ "$(grep -c "^        /// [A-Za-z ]*: {$v}$" $f)" = 1 ] || { echo "FATAL: crabtime anchor $v" >&2; exit 1; }
        sed -i "s|^\(        /// [A-Za-z ]*: \){$v}$|\1-|" $f
      done
      sed -i "s|\"src/lib.rs\":\"[0-9a-f]\{64\}\"|\"src/lib.rs\":\"$(sha256sum $f | cut -d' ' -f1)\"|" vendor/crabtime-internal/.cargo-checksum.json
      grep -q "$(sha256sum $f | cut -d' ' -f1)" vendor/crabtime-internal/.cargo-checksum.json || { echo "FATAL: crabtime checksum" >&2; exit 1; }
    '';
    install = ''
      install -Dm0644 res/icon.svg "$out/share/icons/hicolor/scalable/apps/com.system76.CosmicInitialSetup.svg"
      install -Dm0644 res/com.system76.CosmicInitialSetup.desktop "$out/share/applications/com.system76.CosmicInitialSetup.desktop"
      install -Dm0644 res/com.system76.CosmicInitialSetup.Autostart.desktop "$out/etc/xdg/autostart/com.system76.CosmicInitialSetup.desktop"
      install -Dm0644 res/20-cosmic-initial-setup.rules "$out/share/polkit-1/rules.d/20-cosmic-initial-setup.rules"
      (cd res/layouts && find . -type f | while read -r f; do install -Dm0644 "$f" "$out/share/cosmic-layouts/$f"; done)
      for f in res/themes/*; do install -Dm0644 "$f" "$out/share/cosmic-themes/$(basename "$f")"; done
      sed -i "s|^Exec=cosmic-initial-setup$|Exec=$out/bin/cosmic-initial-setup|" "$out/etc/xdg/autostart/com.system76.CosmicInitialSetup.desktop"
      grep -q "^Exec=$out/bin/" "$out/etc/xdg/autostart/com.system76.CosmicInitialSetup.desktop" || { echo "FATAL: autostart Exec" >&2; exit 1; }
    '';
  };
  # The solnix graphical installer: RazorfinOS-org/cosmonaut-installer (GPL-3.0-only, Ahmed Adan) with its Linux bootc engine
  # replaced by solnix's (./cosmonaut: solnix-generate-config, then solnix-install --flake through pfexec; PROVENANCE.md).
  # The vendor FOD is upstream's own lock; prep overlays the engine crate and the GUI/daemon/CLI patch AFTER the builder's
  # lock check, and that only removes crates (an added crates.io dependency could not build offline). The patch and the
  # deletions are each checked, so an upstream bump that moves them fails here. Dropped: wgpu.
  # The build's src is the tree without upstream's own vendor/ (its NetworkManager crate, removed anyway): the builder copies
  # the vendor FOD to ./vendor, and with that directory present it landed inside it. The vendor FOD keeps the whole tree.
  cosmonaut-installer = let
    url = "https://codeload.github.com/RazorfinOS-org/cosmonaut-installer/tar.gz/5c4b93bb205616879cb38f78809d925a75dbd713";
    sha256 = "917377c1ae52910f1662db3a077b1a2c91f62d988388319907a2bb7804a48026";
    tree = unpack (import <nix/fetchurl.nix> { name = "cosmonaut-installer-0.4.0-unstable-2026-07-05.tar.gz"; inherit url sha256; });
  in mk {
    pname = "cosmonaut-installer"; version = "0.4.0-unstable-2026-07-05"; inherit url sha256;
    src = derivation {
      name = "cosmonaut-installer-src"; system = "x86_64-solaris"; builder = "/usr/bin/bash"; src = tree;
      args = [ "-c" "set -e; ${world}/bin/mkdir $out; ${world}/bin/cp -RP $src/tree $out/tree; ${world}/bin/chmod -R u+w $out; ${world}/bin/rm -r $out/tree/vendor" ];
    };
    vendorHash = "sha256-y7chv03AZ9pRGDQbK5BFJmlaRw4AjaTGbQkQmKHEvnY=";
    bins = "cosmonaut-installer cosmonaut-installer-daemon cosmonaut-installer-cli";
    prep = tomlEdit [ [ ''features = ["winit", "tokio", "wgpu", "single-instance"]'' ''features = ["winit", "tokio", "single-instance"]'' ] ] + ''
      patch -p1 --no-backup-if-mismatch -s < ${./cosmonaut/cosmonaut-solnix.patch} || { echo "FATAL: cosmonaut-solnix.patch" >&2; exit 1; }
      for d in crates/cosmonaut-engine crates/cosmonaut-installer-daemon/src/probe.rs crates/cosmonaut-installer-daemon/src/wifi.rs \
               crates/cosmonaut-installer/src/images_json.rs crates/cosmonaut-installer/src/widgets \
               crates/cosmonaut-installer/src/pages/image.rs crates/cosmonaut-installer/src/pages/layout.rs crates/cosmonaut-installer/src/pages/wifi.rs; do
        [ -e "$d" ] || { echo "FATAL: cosmonaut: $d is gone upstream" >&2; exit 1; }; rm -r "$d"
      done
      cp -R ${./cosmonaut/solnix-engine} crates/solnix-engine; chmod -R u+w crates/solnix-engine
      ! grep -rn 'Command::new("[a-z]' --include=*.rs crates || { echo "FATAL: cosmonaut: a bare-name exec is left" >&2; exit 1; }
    '';
    install = ''
      install -Dm0644 data/dbus/dev.cosmonaut.Installer1.conf "$out/share/dbus-1/system.d/dev.cosmonaut.Installer1.conf"
      sed "s|^Exec=cosmonaut-installer$|Exec=$out/bin/cosmonaut-installer|;s|^Name=Install COSMIC$|Name=Install solnix|;s|^Comment=.*|Comment=Install solnix to a disk|" \
        data/autostart/dev.cosmonaut.Installer.desktop | install -Dm0644 /dev/stdin "$out/share/applications/dev.cosmonaut.Installer.desktop"
      grep -q "^Exec=$out/bin/cosmonaut-installer$" "$out/share/applications/dev.cosmonaut.Installer.desktop" || { echo "FATAL: desktop Exec" >&2; exit 1; }
    '';
    # the daemon and the CLI need the system bus, which the build has not: each must start and fail on it, not on a link.
    check = "runok cosmonaut-installer --help; runok cosmonaut-installer-cli --help; runok cosmonaut-installer-daemon";
  };
  # System76's document reader (PDF, EPUB, XPS, CBZ), at nixpkgs' pin. The mupdf crate builds MuPDF itself (mupdf-sys runs
  # MuPDF's make libs, then bindgen on its headers, as nixpkgs: rustPlatform.bindgenHook); its default sys-lib feature links
  # freetype, harfbuzz, openjpeg, jbig2dec, libjpeg-turbo, gumbo, zlib and brotli from the store through pkg-config, as nixpkgs'
  # buildInputs. No OCR: the mupdf crate's default features minus tesseract (sys-lib would want a system leptonica and
  # tesseract, which solnix lacks; nixpkgs' own mupdf builds without OCR too, enableOcr = false), and minus docx-output (DOCX/ODT
  # writing, which the reader never does; its template step runs unzip by name). mupdf-sys sets OS to a non-empty dummy, so MuPDF takes its generic Unix arm; MAKEFLAGS gives it the two
  # illumos fixes the store mupdf recipe (cli/c-app2.nix) needs: no --gc-sections and no ar @file. The thumbnailer entry runs
  # the reader by store path (nixpkgs' postInstall). Dropped: wgpu.
  cosmic-reader = mk {
    pname = "cosmic-reader"; version = "0-unstable-2026-10-20";
    url = "https://codeload.github.com/pop-os/cosmic-reader/tar.gz/208c76f08199c19629efed630ca78aea2149a6e9";
    sha256 = "b8bfac11cd5454d3a6864135532f0660f5b9caa0e1ee6e2aff58782733bcd335";
    vendorHash = "sha256-xgsINr9rLavTnuuhySYeeL87iEYA883g8I65oxCakyw=";
    libDirs = "${builtins.concatStringsSep " " (map toString mupdfDeps)} ${a0.libDirs}"; bins = "cosmic-reader";
    features = "mupdf,sys-lib,xdg-portal"; inherit libclang;
    VERGEN_GIT_SHA = "208c76f08199c19629efed630ca78aea2149a6e9";
    MAKEFLAGS = "LDREMOVEUNREACH= USE_ARGUMENT_FILE=no";
    # mupdf-sys compiles C++ too (cc-rs, its wrapper glue): the builder's C wrapper ($CC) with g++ in place of gcc, so C++
    # objects get the same store RUNPATH and -L set
    prep = ''
      sed 's|/bin/gcc -m64|/bin/g++ -m64|g' "$CC" > "$W/w/c++"; chmod +x "$W/w/c++"
      [ "$(grep -c '/bin/g++ -m64' "$W/w/c++")" -ge 1 ] || { echo "FATAL: reader c++ wrapper" >&2; exit 1; }
      export CXX="$W/w/c++" CXX_x86_64_unknown_illumos="$W/w/c++"
      # mupdf-sys walks wrapper/ in fs::read_dir order, which is the directory's own order (ZFS: per build dir), both for the
      # cc-rs object list and for bindgen's input, so the linked layout differed between builds (nix-store --check DIFFERS in
      # .text, measured). Both walks sorted by path, and the file's checksum re-stamped.
      python3 - vendor/mupdf-sys <<'EOF'
      import hashlib, json, os, sys
      d = sys.argv[1]; p = os.path.join(d, "build.rs"); s = open(p).read()
      old = '    for entry in fs::read_dir("wrapper")? {\n        let entry = entry?;\n        let path = entry.path();\n'
      new = ('    let mut paths = fs::read_dir("wrapper")?.map(|e| e.map(|e| e.path())).collect::<std::result::Result<Vec<_>, _>>()?;\n'
             '    paths.sort();\n    for path in paths {\n')
      if s.count(old) != 2: sys.exit("FATAL: mupdf-sys wrapper read_dir anchors x%d (want 2)" % s.count(old))
      s = s.replace(old, new); open(p, "w").write(s)
      c = os.path.join(d, ".cargo-checksum.json"); j = json.load(open(c))
      j["files"]["build.rs"] = hashlib.sha256(s.encode()).hexdigest(); json.dump(j, open(c, "w"), separators=(",", ":"))
      EOF
    '' + tomlEdit [ [ "[dependencies.mupdf]\nversion = \"0.7\"\noptional = true\n"
      "[dependencies.mupdf]\nversion = \"0.7\"\noptional = true\ndefault-features = false\nfeatures = [\"js\", \"xps\", \"svg\", \"cbz\", \"img\", \"html\", \"epub\", \"system-fonts\", \"brotli\"]\n" ] ];
    install = ''
      install -Dm0644 res/com.system76.CosmicReader.desktop "$out/share/applications/com.system76.CosmicReader.desktop"
      install -Dm0644 res/com.system76.CosmicReader.thumbnailer "$out/share/thumbnailers/com.system76.CosmicReader.thumbnailer"
      sed -i -e "s|^TryExec=cosmic-reader$|TryExec=$out/bin/cosmic-reader|" -e "s|^Exec=cosmic-reader |Exec=$out/bin/cosmic-reader |" \
        "$out/share/thumbnailers/com.system76.CosmicReader.thumbnailer"
      [ "$(grep -c "=$out/bin/cosmic-reader" "$out/share/thumbnailers/com.system76.CosmicReader.thumbnailer")" = 2 ] \
        || { echo "FATAL: reader thumbnailer Exec" >&2; exit 1; }
      for d in res/icons/hicolor/*/; do s=$(basename $d)
        install -Dm0644 "$d/apps/com.system76.CosmicReader.svg" "$out/share/icons/hicolor/$s/apps/com.system76.CosmicReader.svg"; done
    '';
  };
  # cosmic-utils' tweaks (themes, panel/dock layouts, snapshots). openssl: reqwest's native-tls (theme downloads),
  # as nixpkgs' buildInputs. Dropped: wgpu.
  cosmic-ext-tweaks = mk {
    pname = "cosmic-ext-tweaks"; version = "0.2.2";
    url = "https://codeload.github.com/cosmic-utils/cosmic-ext-tweaks/tar.gz/refs/tags/0.2.2";
    sha256 = "38d639300cb0c95fea29ca360146e7c4d45a0e820bc317113271d2dbcb185cfc";
    vendorHash = "sha256-0TeOSbtinfKktAsoijbhpT11/c4z+f43iH88Il1Eez0=";
    libDirs = "${openssl} ${a0.libDirs}"; bins = "cosmic-ext-tweaks";
    prep = tomlEdit [ [ "    # GPU-accelerated rendering\n    \"wgpu\",\n" "" ] ];
    install = ''
      install -Dm0644 res/app.desktop "$out/share/applications/dev.edfloreshz.CosmicTweaks.desktop"
      icon res/icons/hicolor/scalable/apps/icon.svg dev.edfloreshz.CosmicTweaks.svg
    '';
  };

  # The XDG desktop portal backend (NixOS: xdg.portal.extraPortals for COSMIC): the file chooser (cosmic-files' dialog),
  # screenshot, screencast and remote desktop over PipeWire, settings, access. GStreamer is only a dev-dependency (its tests); the
  # binary links PipeWire (pipewire-rs, bindgen on libclang as cosmic-settings-daemon), gbm (Mesa) and glib/gio (cosmic-files'
  # gvfs feature). Dropped: wgpu (libcosmic's, as every app here) and the systemd feature (tracing-journald: no journald; the
  # non-systemd log path is upstream's). The D-Bus service file names the store binary; the systemd user unit is not installed.
  xdg-desktop-portal-cosmic = mk {
    pname = "xdg-desktop-portal-cosmic"; version = "1.11.0"; url = epoch "xdg-desktop-portal-cosmic";
    sha256 = "5befa4beda6ee231ebaa553b3db53d794500b5646de385fd1f576a7406242f16";
    vendorHash = "sha256-OOQkRbQP5mZulrgOiRTAFfKQdbf9vLfn5fjwn4Yzvdw=";
    libDirs = builtins.concatStringsSep " " (map toString ([ pipewire glib mesa ] ++ libDeps)) + " ${a0.libDirs}";
    bins = "xdg-desktop-portal-cosmic"; cargoArgs = "--bin xdg-desktop-portal-cosmic";
    libclang = libclang;
    prep = tomlEdit [ [ "    \"wayland\",\n    \"wgpu\",\n    \"winit\",\n" "    \"wayland\",\n    \"winit\",\n" ]
                      [ "default = [\"systemd\"]\n" "default = []\n" ]
                      [ "rustix = { version = \"1.1\", features = [\"fs\", \"time\"] }" "rustix = { version = \"1.1\", features = [\"fs\", \"time\", \"shm\"] }" ] ] + ''
      # illumos has no memfd_create(2): the screencast and screenshot buffers become an anonymous POSIX shm fd (shm_open, then
      # shm_unlink), as graphics/cosmic-apps-src-fixup.py does for the applets; upstream's own TODO names shm_open for BSD.
      f=src/buffer.rs; o='    let fd = rustix::fs::memfd_create(name, rustix::fs::MemfdFlags::CLOEXEC).unwrap(); // XXX'
      [ "$(grep -cxF "$o" $f)" = 1 ] || { echo "FATAL: portal memfd anchor" >&2; exit 1; }
      python3 - $f "$o" <<'PY'
import sys
p, o = sys.argv[1], sys.argv[2]
n = ('    let _ = name; let n = format!("/pipewire-screencopy-{}-{}", std::process::id(), std::time::SystemTime::now()'
     '.duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));\n'
     '    let fd = rustix::shm::open(n.as_str(), rustix::shm::OFlags::CREATE | rustix::shm::OFlags::EXCL | rustix::shm::OFlags::RDWR,'
     ' rustix::fs::Mode::RUSR | rustix::fs::Mode::WUSR).unwrap(); // XXX\n'
     '    rustix::shm::unlink(n.as_str()).unwrap();')
s = open(p).read(); open(p, "w").write(s.replace(o, n))
PY
      grep -q 'rustix::shm::open' $f || { echo "FATAL: portal memfd edit" >&2; exit 1; }
    '';
    install = ''
      # the builder put the binary in libexec/ and its env wrapper (ICED_BACKEND, UMEM_OPTIONS) in bin/; the D-Bus
      # service starts the wrapper, as upstream's libexec path names the program the bus runs
      sed "s|@libexecdir@/xdg-desktop-portal-cosmic|$out/bin/xdg-desktop-portal-cosmic|" data/dbus-1/org.freedesktop.impl.portal.desktop.cosmic.service.in \
        | install -Dm0644 /dev/stdin "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.cosmic.service"
      install -Dm0644 data/cosmic.portal "$out/share/xdg-desktop-portal/portals/cosmic.portal"
      install -Dm0644 data/cosmic-portals.conf "$out/share/xdg-desktop-portal/cosmic-portals.conf"
      tree data/icons share/icons/hicolor
    '';
    # the binary is a bus-activated service with no --help: the run check starts it with no session bus
    # (DBUS_SESSION_BUS_ADDRESS unset), so it must reach main with every symbol bound and exit on the missing bus.
    check = ''grep -qx "Exec=$out/bin/xdg-desktop-portal-cosmic" "$out/share/dbus-1/services/org.freedesktop.impl.portal.desktop.cosmic.service" \
        || { echo "FATAL: portal service Exec" >&2; exit 1; }
      [ "$(od -An -tx1 -N4 "$out/libexec/xdg-desktop-portal-cosmic" | tr -d " \n")" = 7f454c46 ] || { echo "FATAL: libexec is not the ELF" >&2; exit 1; }
      runok xdg-desktop-portal-cosmic'';
  };
  # COSMIC's media player (iced_video_player on GStreamer's playbin; NixOS's cosmic-player). It needs GStreamer core, -base,
  # -good and -bad at run time (playbin, the decoders, scaletempo) plus gst-libav for FFmpeg's decoders, found through
  # GST_PLUGIN_SYSTEM_PATH_1_0, which the wrapper sets to this closure's plugin dirs (nixpkgs' preFixup does the same), and
  # glib-networking on GIO_EXTRA_MODULES for souphttpsrc's https (NixOS: wrapGAppsHook). Dropped:
  # wgpu (iced_video_player/wgpu and libcosmic's: no illumos backend), so the video goes through tiny-skia. Kept: mpris-server,
  # xdg-portal (ashpd: the file chooser), wayland.
  cosmic-player = mk {
    pname = "cosmic-player"; version = "1.11.0"; url = epoch "cosmic-player";
    sha256 = "25a9edfdaaa0b6b46a03315d1cae0b7590e2827e4172801688db4b7a2ff96f1f";
    vendorHash = "sha256-hcGKqFpHYHpKh6OEVSYrGe9dbKB5426uW2Ydv5gY4jU=";
    # orc and libdrm: gstreamer-video/-audio .pc Requires.private (pkg-config fails the -sys build scripts without them)
    libDirs = builtins.concatStringsSep " " (map toString ([ media.gstreamer media.gst-plugins-base media.gst-plugins-bad glib mesa
      media.orc ] ++ libDeps)) + " ${a0.libDirs}";
    bins = "cosmic-player"; features = "mpris-server,xdg-portal,wayland";
    VERGEN_GIT_SHA = "epoch-1.11.0";
    # iced_video_player's non-wgpu path (its CPU frame upload, which the illumos build takes) still calls the old
    # six-argument draw_image(handle, filter, bounds, rotation, opacity, radius); libcosmic's iced takes an Image struct and
    # a clip rectangle, as iced_widget's own image widget calls it. Rewritten here, the crate checksum re-stamped.
    prep = ''
      f=vendor/iced_video_player/src/video_player.rs
      python3 - $f <<'PY'
import sys
p = sys.argv[1]; s = open(p).read()
old = ("                renderer.draw_image(\n                    handle.clone(),\n                    advanced::image::FilterMethod::Nearest,\n"
       "                    drawing_bounds,\n                    Radians(0.),\n                    1.0,\n                    [0.0; 4],\n                );\n")
new = ("                renderer.draw_image(\n                    advanced::image::Image {\n                        handle: handle.clone(),\n"
       "                        filter_method: advanced::image::FilterMethod::Nearest,\n                        rotation: Radians(0.),\n"
       "                        border_radius: [0.0; 4].into(),\n                        opacity: 1.0,\n                        snap: true,\n"
       "                    },\n                    drawing_bounds,\n                    drawing_bounds,\n                );\n")
if s.count(old) != 1: sys.exit("FATAL: iced_video_player draw_image anchor x%d" % s.count(old))
open(p, "w").write(s.replace(old, new))
PY
      sed -i "s|\"src/video_player.rs\":\"[0-9a-f]\{64\}\"|\"src/video_player.rs\":\"$(sha256sum $f | cut -d' ' -f1)\"|" vendor/iced_video_player/.cargo-checksum.json
      grep -q "$(sha256sum $f | cut -d' ' -f1)" vendor/iced_video_player/.cargo-checksum.json || { echo "FATAL: iced_video_player checksum" >&2; exit 1; }
      # build.rs writes the metainfo through xdgen's xmltree, whose attributes sit in a HashMap unless a feature picks
      # another map: their order differed between two builds (nix-store --check). Its attribute-sorted feature (a
      # BTreeMap) becomes a default feature, and the file's checksum is re-stamped.
      f=vendor/xmltree/Cargo.toml; o='default = []'
      [ "$(grep -cxF "$o" $f)" = 1 ] || { echo "FATAL: xmltree features anchor" >&2; exit 1; }
      sed -i 's|^default = \[\]$|default = ["attribute-sorted"]|' $f
      grep -qx 'default = \["attribute-sorted"\]' $f || { echo "FATAL: xmltree edit" >&2; exit 1; }
      sed -i "s|\"Cargo.toml\":\"[0-9a-f]\{64\}\"|\"Cargo.toml\":\"$(sha256sum $f | cut -d' ' -f1)\"|" vendor/xmltree/.cargo-checksum.json
      grep -q "$(sha256sum $f | cut -d' ' -f1)" vendor/xmltree/.cargo-checksum.json || { echo "FATAL: xmltree checksum" >&2; exit 1; }
    '';
    wrap = a0.wrap + " GST_PLUGIN_SYSTEM_PATH_1_0=" + builtins.concatStringsSep ":" (map (p: "${p}/lib/amd64/gstreamer-1.0")
      [ media.gstreamer media.gst-plugins-base media.gst-plugins-good media.gst-plugins-bad media.gst-libav ])
      + " GIO_EXTRA_MODULES=${glib-networking}/lib/amd64/gio/modules";
    install = ''
      app target/xdgen/com.system76.CosmicPlayer.desktop; meta target/xdgen/com.system76.CosmicPlayer.metainfo.xml
      tree res/icons/hicolor share/icons/hicolor
      sed -e "s|^TryExec=cosmic-player$|TryExec=$out/bin/cosmic-player|" -e "s|^Exec=cosmic-player |Exec=$out/bin/cosmic-player |" \
        res/com.system76.CosmicPlayer.thumbnailer | install -Dm0644 /dev/stdin "$out/share/thumbnailers/com.system76.CosmicPlayer.thumbnailer"
      grep -q "^Exec=$out/bin/cosmic-player " "$out/share/thumbnailers/com.system76.CosmicPlayer.thumbnailer" || { echo "FATAL: thumbnailer" >&2; exit 1; }
    '';
  };
}
