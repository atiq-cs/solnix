# desktop/chromium/package.nix -- Chromium for COSMIC/Wayland (stage S6): nixpkgs' `chromium`, or with ungoogled = true its
# `ungoogled-chromium`, from one builder as nixpkgs' common.nix does.
#
# One build drives the same scripts the build host used (./solaris/*, which read their store paths and directories from the
# environment), so the package and the host builds cannot drift.  The tree is made in docs/chromium-illumos.md's order:
#   1. the pinned -lite tarball (chromium-src, ./default.nix);
#   2. ungoogled only: ungoogled-chromium's prune, its 110 patches and its domain substitution (ungoogled-chromium-src);
#   3. FreeBSD's patch set for the same Chromium version, rewritten by ../solaris-arm.py: www/ungoogled-chromium's
#      (freebsd-ports d4e60339) for ungoogled, www/chromium's (b4fabcfcf) otherwise;
#   4. ./solaris/setup.sh (the GN and C++ arms, the LOCALBASE farm, new/ files, the FFmpeg configuration).
# The host tools FreeBSD's port builds in its own steps are separate derivations here: crubit's cc_bindings_from_rs (rust199
# with rustc-dev, the rustc that builds the crates), tsgo (TypeScript 7.0.2 with FreeBSD's vendor tarball) and esbuild 0.28.2.
# Dawn's source generator runs `go run` at build time; its modules come from a vendor FOD of third_party/dawn's go.mod.
#
# Install layout as nixpkgs' chromium: libexec/<name>/ holds chrome and its data files (it finds them beside its own path),
# bin/<name> is the wrapper, share/ the desktop entry and icons.  Unbranded: the product name is Chromium; the binary name
# and app id are chromium or ungoogled-chromium, as FreeBSD's ports and nixpkgs install them.
#
# NB: both browsers keep their profile in ~/.config/chromium, as nixpkgs' do (home-manager writes Chromium extensions
# there), so don't run both at once on one profile.  FreeBSD's ungoogled port renames that directory; its patch is left
# out.  Neither build has Google API keys (./solaris/args.gn).
{ mkSrcPkg, goPkg, vendorOf, version, chromium-src, ungoogled-chromium-src, python3, gnupatch, ninja, gn, nodejs
, gperf, go, rust, bindgen-cli, clang-wrapper, clang, llvm, coreutils, gnutar, xz, gzip, pkgconf, nasm, deps, linkDeps, pcPkgs
, nss, ungoogled ? false }:
let
  name = if ungoogled then "ungoogled-chromium" else "chromium";
  fetch = url: sha256: import <nix/fetchurl.nix> { inherit url sha256; };
  # cli/default.nix's in-build check: the command's output must match the regex.
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
  '';
  # V8's metagen loads libclang through the Python bindings of the same llvm-project release (localbase.sh).
  llvm-src = fetch "https://github.com/llvm/llvm-project/releases/download/llvmorg-23.1.4/llvm-project-23.1.4.src.tar.xz"
    "819ecf7351f1a66f76b2d701d8942faaf5faeb324cb90c9d5b090de142434bb2";
  # FreeBSD's ports tree where its port shipped this Chromium version: www/ungoogled-chromium at d4e60339, www/chromium at
  # b4fabcfcf ("www/chromium: update to 157.0.8103.78").
  freebsd-ports = if ungoogled
    then fetch "https://codeload.github.com/freebsd/freebsd-ports/tar.gz/d4e60339ca55f9bd325df57a878c47b80c63cbd3"
      "2b21545212d85c4e94df36e395192342fb21c584b82600f3c128dac1f12d4bc0"
    else fetch "https://codeload.github.com/freebsd/freebsd-ports/tar.gz/b4fabcfcf2a0f234b5c1469cb1e6337b1d1b9616"
      "b2c519d60f6cddf299359dcae3c9a3e6530b3275a080f50b8cf3e8838fe306c5";
  port = if ungoogled then "ungoogled-chromium" else "chromium";
  typescript-src = fetch "https://codeload.github.com/microsoft/TypeScript/tar.gz/refs/tags/v7.0.2"
    "8472f284b1465f5c4826a64c88853eccba667446f31a435ed1d0b28d373dbc0b";
  # FreeBSD's `go mod vendor` of TypeScript 7.0.2's tsc module (www/chromium distinfo; nerd.hu is the port's external site).
  typescript-vendor = fetch "https://nerd.hu/distfiles/TypeScript-7.0.2-vendor.tar.gz"
    "2128fab8682400f0f3c61f567344569b587102ce43accc9e97378fa4d14b6575";
  crubit-src = fetch "https://codeload.github.com/google/crubit/tar.gz/dcf92a1baf2c8a6561ed0361502cfec20e2f65f5"
    "899a887143925dd47880b01169749c093d530e89b75c5981921db559ac0dbae5";

  # esbuild at the version the tree's devtools-frontend DEPS pins (0.28.2), as FreeBSD's devel/esbuild; cli/'s esbuild is 0.27.2.
  esbuild = goPkg { pname = "esbuild"; version = "0.28.2";
    src = { url = "https://codeload.github.com/evanw/esbuild/tar.gz/refs/tags/v0.28.2";
            sha256 = "300162f899361d9f0263065f8728ef9086dcfc1a3d36bcbc4e0abe5de9c58bf8"; };
    vendorHash = "sha256-3cW6F1zamLtHDs+nIijVT2laudd0y0bFZNkIdc0ZZKY="; subPkgs = "./cmd/esbuild"; ldflags = "-s -w";
    check = chk ''"$out/bin/esbuild" --version'' "^0\\.28\\.2$"; };

  # tsgo: tsc/ of TypeScript 7.0.2 with FreeBSD's vendor dir (go build -mod=vendor ./cmd/tsgo, as the port's pre-build).
  # tsgo embeds its lib.*.d.ts files (internal/bundled), so the tree's typescript_native_preview patch (Chromium's
  # TrustedHTML innerHTML typing; FreeBSD's post-patch, Chromium's 3pp install.sh) goes into the source before the build.
  tsgo = goPkg { pname = "tsgo"; version = "7.0.2";
    tree = derivation { name = "typescript-7.0.2-tsc"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
      PATH = "${coreutils}/bin:${gnutar}/bin:${gzip}/bin:${xz}/bin:${gnupatch}/bin"; src = typescript-src; vend = typescript-vendor;
      chromium = chromium-src;
      args = [ "-c" ''
        set -eu; mkdir t v; tar xzf "$src" -C t; tar xzf "$vend" -C v
        tar xJf "$chromium" --wildcards '*/third_party/typescript/linux-amd64/3pp/patches/typescript_native_preview.patch'
        patch -d t/TypeScript-7.0.2/tsc/internal/bundled/libs -p2 < chromium-*/third_party/typescript/linux-amd64/3pp/patches/typescript_native_preview.patch
        case "$(cat t/TypeScript-7.0.2/tsc/internal/bundled/libs/lib.dom.d.ts)" in *"Chromium modification"*) ;;
          *) echo "FATAL: lib.dom.d.ts unpatched" >&2; exit 1;; esac
        mkdir -p "$out"; cp -R t/TypeScript-7.0.2/tsc "$out/tree"; cp -R v/TypeScript-7.0.2/tsc/vendor "$out/tree/vendor"
        [ -f "$out/tree/vendor/modules.txt" ] || { echo "FATAL: no vendor/modules.txt" >&2; exit 1; }
      '' ]; };
    vendorHash = null; subPkgs = "./cmd/tsgo"; ldflags = "-s -w";
    check = chk ''echo 'let x: number = 1;' > "$W/t.ts"; "$out/bin/tsgo" --version'' "7\\.0\\.2"; };

  # crubit's cc_bindings_from_rs: links rustc_driver, so it is built with the rust that builds the crates (rustc-dev).
  crubit-vendor = vendorOf { pname = "crubit-dcf92a1b"; src = crubit-src; rustOnPath = true;
    narHash = "sha256-HZpgHkHQGjaW4pq88H4DfHxP+DgwYMFSTfQBH2l/KUM="; };

  # Dawn's tools module, vendored for `go run ./tools/src/cmd/gen/sources` (the tree's go.mod/go.sum).
  dawn-go-vendor = goPkg { pname = "dawn-tools"; version = version;
    tree = derivation { name = "dawn-go-module"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
      PATH = "${coreutils}/bin:${gnutar}/bin:${xz}/bin"; src = chromium-src;
      args = [ "-c" ''
        set -eu; tar xJf "$src" --wildcards 'chromium-*/third_party/dawn/go.mod' 'chromium-*/third_party/dawn/go.sum'
        mkdir -p "$out/tree"; cp chromium-*/third_party/dawn/go.mod chromium-*/third_party/dawn/go.sum "$out/tree/"
      '' ]; };
    vendorHash = "sha256-ctzzIqtOebD+lyJEhAaXF+pOPiIMLBVKLh61xlCuu80="; subPkgs = ""; check = "true"; };
in
mkSrcPkg {
  pname = name; inherit version;
  # No $out/lib in the run path: the package ships no library there, and lld's build-id hashes the whole output, RUNPATH
  # included, so a run path naming $out changes the build-id under `nix-store --check`'s temporary out.
  selfRunpath = false;
  src = { url = chromium-src.url or "https://commondatastorage.googleapis.com/chromium-browser-official/chromium-${version}-lite.tar.xz";
          sha256 = "9fdce9d3c866f97f14f7a4250915e8e5b729dc952fcfb3a35507b126233f0660"; };
  nativeTools = [ python3 gnupatch ninja nodejs gperf go rust clang-wrapper gnutar xz gzip nasm ];
  inherit deps linkDeps;
  build = ''
    # GZIP is gzip's own options variable; an inherited one breaks every `tar xzf` below.
    unset GZIP
    export PYTHONDONTWRITEBYTECODE=1 S=$SRC C3="$W/c3" LB="$W/lb" NO_TEST_FONTS=1
    # ungoogled's prune removes third_party/typescript/linux-amd64, whose 3pp patch tsgo's lib files take: keep a copy.
    cp third_party/typescript/linux-amd64/3pp/patches/typescript_native_preview.patch "$W/ts-native-preview.patch"
  '' + (if ungoogled then ''
    # Layer 2: ungoogled-chromium's own steps.
    mkdir -p "$W/ug"; tar xzf ${ungoogled-chromium-src} -C "$W/ug"; UG=$(ls -d "$W"/ug/ungoogled-chromium-*)
    python3 "$UG/utils/prune_binaries.py" "$S" "$UG/pruning.list" >&2
    PATCH_BIN=patch python3 "$UG/utils/patches.py" apply "$S" "$UG/patches" >&2
    python3 "$UG/utils/domain_substitution.py" apply -r "$UG/domain_regex.list" -f "$UG/domain_substitution.list" \
      -c "$W/domsubcache.tar.gz" "$S" >&2
  '' else ''
    # The prebuilt Linux libclang (and its Python bindings, a newer LLVM than the store's libclang) goes, as ungoogled's
    # prune removes it: localbase.sh refills the slot from llvm-project 23.1.4.  The esbuild and tsc prebuilts are
    # replaced by links to the store's below.
    rm -r third_party/llvm-libclang
  '') + ''
    # Layer 3: FreeBSD's port set, rewritten for illumos, every patch applied (one failure fails the build).
    mkdir -p "$W/fb"; tar xzf ${freebsd-ports} -C "$W/fb" --wildcards '*/www/${port}/files/*'
    python3 ${./solaris-arm.py} "$W"/fb/*/www/${port}/files "$W/saug" >&2
    ${if ungoogled then ''
      # Except the patch that moves the profile to ~/.config/ungoogled-chromium: it stays in ~/.config/chromium.
      rm "$W/saug/patch-chrome_common_chrome__paths__linux.cc"
    '' else ""}
    for f in "$W"/saug/patch-*; do patch -p0 -f -s -E --no-backup-if-mismatch < "$f" >&2 || { echo "FATAL: $f" >&2; exit 1; }; done
    [ -z "$(find . -name '*.rej' | head -1)" ] || { echo "FATAL: rejects" >&2; exit 1; }

    # The host tools the scripts link into the tree.
    mkdir -p "$C3" third_party/rust-toolchain/lib/third_party
    cp -R ${./solaris}/. "$C3"/; chmod -R u+w "$C3"
    cp ${./patches/libcxx-23-illumos.patch} "$C3/libcxx.patch"
    tar xzf ${crubit-src} -C third_party/rust-toolchain/lib/third_party
    mv third_party/rust-toolchain/lib/third_party/crubit-* third_party/rust-toolchain/lib/third_party/crubit
    ( cd third_party/rust-toolchain/lib/third_party/crubit
      mkdir -p .cargo; sed 's|directory = "vendor"|directory = "${crubit-vendor}"|' ${crubit-vendor}/.cargo-config.toml > .cargo/config.toml
      CARGO_HOME="$W/cargo" CARGO_TARGET_DIR="$W/crubit-target" RUSTC_BOOTSTRAP=1 CC=clang CXX=clang++ \
        CARGO_TARGET_X86_64_UNKNOWN_ILLUMOS_LINKER=clang RUSTFLAGS="-C link-arg=-Wl,-R,${rust}/lib -C link-arg=-Wl,-R,$(rp_for 64)" \
        cargo build --release --offline --locked -j "$NIX_BUILD_CORES" -p cc_bindings_from_rs >&2 )
    mkdir -p third_party/typescript/linux-amd64/src/lib
    ln -sfn ${tsgo}/bin/tsgo third_party/typescript/linux-amd64/src/lib/tsc
    # tsgo's bundled lib.*.d.ts with the tree's own patch (FreeBSD's post-patch; Chromium's 3pp install.sh).
    mkdir -p "$W/tsl"; tar xzf ${typescript-src} -C "$W/tsl" --wildcards 'TypeScript-7.0.2/tsc/internal/bundled/libs/*'
    patch -d "$W"/tsl/TypeScript-7.0.2/tsc/internal/bundled/libs -p2 -s \
      < "$W/ts-native-preview.patch"
    tar czf "$C3/tslibs.tgz" -C "$W"/tsl/TypeScript-7.0.2/tsc/internal/bundled/libs .
    mkdir -p third_party/devtools-frontend/src/third_party/esbuild
    ln -sfn ${esbuild}/bin/esbuild third_party/devtools-frontend/src/third_party/esbuild/esbuild
    cp -R ${dawn-go-vendor.goVendor} third_party/dawn/vendor; chmod -R u+w third_party/dawn/vendor; rm -f third_party/dawn/vendor/.go.sum
    export GOFLAGS=-mod=vendor GOPROXY=off GOCACHE="$W/gocache" GOPATH="$W/gopath" GOTOOLCHAIN=local

    # Layer 4, then gn and ninja, with the scripts' environment.
    printf '%s\n' ${builtins.concatStringsSep " " pcPkgs} > "$C3/pc-pkgs"
    export RUST=${rust} CLANG=${clang} LLVM=${llvm} BINDGEN=${bindgen-cli} NODE=${nodejs} GN=${gn} GPERF=${gperf} NSS=${nss}
    export EVDEV=${../../../../src/ports/touchpad/evdev} LLVMSRC=${llvm-src} CW=${clang-wrapper} PY=${python3}/bin/python3
    export TAR=${gnutar}/bin/tar XZ=${xz}/bin/xz GZIPBIN=${gzip}/bin/gzip PATCH=${gnupatch}/bin/patch
    export CRUBIT="$W/crubit-target/release/cc_bindings_from_rs" SOLNIX_RUNPATH="$(rp_for 64)"
    export TOOLPATH=${python3}/bin:${ninja}/bin:${pkgconf}/bin:${go}/bin
    bash "$C3/setup.sh" >&2
    sed -e "s|^clang_base_path = .*|clang_base_path = \"${clang-wrapper}\"|" \
        -e "s|^rust_sysroot_absolute = .*|rust_sysroot_absolute = \"${rust}\"|" \
        -e "s|^rust_bindgen_root = .*|rust_bindgen_root = \"$LB\"|" \
        -e "s|^solaris_gate_proto = .*|solaris_gate_proto = \"$gate\"|" "$C3/args.gn" > "$W/args.gn"
    ${if ungoogled then ''cat "$C3/args-ungoogled.gn" >> "$W/args.gn"'' else ""}
    for k in clang_base_path rust_sysroot_absolute rust_bindgen_root solaris_gate_proto; do
      grep -q "^$k = \"/" "$W/args.gn" || { echo "FATAL: args.gn $k" >&2; exit 1; }
    done
    mkdir -p out/r; cp "$W/args.gn" out/r/args.gn
    . "$C3/env.sh"
    ${gn}/bin/gn gen out/r >&2
    ninja -C out/r -j "$NIX_BUILD_CORES" chrome >&2

    # Install as nixpkgs' chromium: libexec/<name>/ holds the browser and the files it loads from beside itself.
    L="$out/libexec/${name}"; mkdir -p "$L/locales" "$out/bin" "$out/share/applications"
    cp out/r/chrome out/r/chrome_crashpad_handler "$L/"
    # ANGLE's libEGL/libGLESv2: the GPU process dlopens them from the browser's own directory (as FreeBSD's port installs).
    for f in icudtl.dat snapshot_blob.bin libEGL.so libGLESv2.so; do
      cp "out/r/$f" "$L/$f"
    done
    cp out/r/*.pak "$L/"; cp out/r/locales/*.pak "$L/locales/"; cp -R out/r/resources "$L/resources"
    printf '%s\n' "#!/usr/bin/bash" \
      "export CHROME_WRAPPER=\"\$(readlink -f \"\$0\")\" CHROME_DESKTOP=${name}.desktop" \
      "exec \"$L/chrome\" --ozone-platform=wayland \"\$@\"" > "$out/bin/${name}"
    chmod 0555 "$out/bin/${name}"
    for n in 16 24 32 48 64 128 256; do
      i=chrome/app/theme/chromium/product_logo_$n.png
      [ -f "$i" ] || continue
      mkdir -p "$out/share/icons/hicolor/''${n}x$n/apps"; cp "$i" "$out/share/icons/hicolor/''${n}x$n/apps/${name}.png"
    done
    # StartupWMClass is the Wayland app id (CHROME_DESKTOP's base name): a dock matches windows to entries by it.
    printf '%s\n' '[Desktop Entry]' 'Version=1.0' 'Name=Chromium' 'GenericName=Web Browser' 'Comment=Access the Internet' \
      "Exec=$out/bin/${name} %U" 'Icon=${name}' 'Terminal=false' 'Type=Application' \
      'Categories=Network;WebBrowser;' 'StartupWMClass=${name}' \
      'MimeType=text/html;text/xml;application/xhtml+xml;x-scheme-handler/http;x-scheme-handler/https;' \
      > "$out/share/applications/${name}.desktop"

    # In-build check: the version, and a page rendered and its DOM read back, as an ordinary build user can.
    "$L/chrome" --version | grep -q "Chromium ${version}" || { echo "FATAL: chrome --version" >&2; exit 1; }
  '';
} // {
  # The build's own tools and the two trees they are made from, for the package set: an output that no attr names can
  # have no job, so no builder may publish it, and the browser then waits for it for good (docs/build-only-inputs.md).
  inherit esbuild tsgo; tsgoSrc = tsgo.src; dawnGoModule = dawn-go-vendor.src;
}
