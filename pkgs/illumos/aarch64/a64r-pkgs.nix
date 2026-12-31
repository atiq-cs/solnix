# aarch64/a64r-pkgs.nix -- x86-served recipes that also build on aarch64 (a64r, 2026-11-03), from the SAME recipe files, called
# with the store-only aarch64 mkSrcPkg (per-recipe aarch64 fixes: ./default.nix perPkg). The plain data drvs (desktop/data.nix,
# desktop/cosmic-data.nix, cosmic-wallpapers, solnix-help) are x86 drvs: `retarget` builds the same text on aarch64 through
# ./tools.nix's plain (store PATH, seed bash, path gate). Final stage only. Not here: go and cargo (no aarch64-illumos target
# upstream), python3 and what needs it (cli/c-dev.nix links graphics.libffi/expat; next batch), the .zip data (python3 zipfile).
{ srcPkgs, homePkgs, a64, final, system, sshWorld, screenWorld }:
let
  inherit (srcPkgs) mkSrcPkg zlib;
  # the aarch64 host's nix.conf has cores = 0, so NIX_BUILD_CORES=0 and `-j''${NIX_BUILD_CORES:-8}` is gmake -j0 (fails). nixpkgs' setup.sh
  # normalizes a non-positive NIX_BUILD_CORES to the CPU count; same here, for the recipes that read it (libpng: b1's own fix).
  mkCores = a: mkSrcPkg (if a.pname == "libpng" || builtins.match ".*NIX_BUILD_CORES.*" a.build == null then a
    else a // { build = ''[ "''${NIX_BUILD_CORES:-0}" -gt 0 ] 2>/dev/null || NIX_BUILD_CORES=24'' + "\n" + a.build; });
  cli = homePkgs.cliSet; base = homePkgs.baseSet;
  gtools = import ../graphics/tools.nix { inherit mkSrcPkg; };
  glibs = homePkgs.graphicsSet;
  ginput = import ../graphics/input.nix { inherit mkSrcPkg; tools = gtools; inherit (base) pkgconf; };
  # pixman with gtk's meson 1.10.2 on the store python3 (graphics/tools.nix's meson 1.4.2 runs the host /usr/bin/python3.9), mesonBuild's -j16
  gtoolsS = gtools // { mesonBuild = f: builtins.replaceStrings [ ("-j$" + "{NIX_BUILD_CORES:-8}") ] [ "-j16" ] (gtkTools.mesonBuild f); };
  ginputS = import ../graphics/input.nix { inherit mkSrcPkg; tools = gtoolsS; inherit (base) pkgconf; };
  # graphics/libs.nix the same way (wayland, libdrm); its expat/libffi do not use mesonBuild, so they are b1's drvs
  glibsS = import ../graphics/libs.nix { inherit mkSrcPkg zlib; tools = gtoolsS; inherit (base) pkgconf; inherit (homePkgs) world; };
  # dbus links libbsm (ADT audit; x86: the whole world). aarch64's gate-libs-home lacks it, and adding it would move every row that
  # links world: its own gate-libs set instead (as ./src.nix's gateLibs for htop), passed to dbus alone.
  dbusWorld = srcPkgs.mkGateLibs "illumos-gate-libs-dbus" "libbsm.so.1";
  glibsD = import ../graphics/libs.nix { inherit mkSrcPkg zlib; tools = gtoolsS; inherit (base) pkgconf; world = dbusWorld; };
  # desktop/gtk/tools.nix (meson 1.10.2 on the store python3, gperf, nasm, ninja) and gtk/base.nix (libpng, pcre2, ...), as
  # desktop/gtk/default.nix wires them (its own mkSrcPkg wrapper adds gtkTools = x86 GNU binutils; aarch64's store set has none)
  # bash: meson's #! (wave6 96e489b: #!/usr/bin/bash is a gate B9 FAIL on any arch); the aarch64 store bash, as tools.nix's farm
  gtkTools = import ../desktop/gtk/tools.nix { mkSrcPkg = mkCores; inherit (cli) python3 gnupatch; inherit (gtools) samurai; inherit (base) pkgconf gettext;
    inherit (srcPkgs) bash; };
  # tools.path stays ':' (b1's libpng text interpolates it, so its row stays put); mesonBuild sets the meson PATH itself, and the farm has pkg-config
  gtkBase = import ../desktop/gtk/base.nix gtkBaseArgs;
  gtkBaseArgs = { a64Fonts = true; mkSrcPkg = mkCores; inherit zlib; tools = gtkTools // { path = ":"; }; inherit (cli) python3 cmake;
    graphics = glibs; inherit (srcPkgs) nixChain; noto-sans = cosmicData'.noto-sans; };
  # gi1: gtk/base.nix again with introspection, for gobject-introspection alone. Its glib is a second glib-2.88.1 out (GIRs
  # on), next to gtkBase's served one; nothing else takes from this set until the aarch64 rebuild switches gtkBase over.
  gtkBaseGI = import ../desktop/gtk/base.nix (gtkBaseArgs // { mkSrcPkg = giFix;
    giTools = { inherit (homePkgs) flex; bison = final.bison; setuptools = cliQ."python3.13-setuptools"; }; });
  # The aarch64 fixes, only on the GI glib and the two gobject-introspection builds (gi0 and the final one); glib0 (gi0's glib),
  # pcre2 and the rest stay gtkBase's served drvs. g-ir-scanner runs `ldd` by name to find the dump binary's libraries, and the
  # aarch64 store PATH has none (./tools.nix: the bootstrap /usr/bin/ldd by absolute path), so it goes on a build-time PATH dir.
  # absolute_shlib_path.patch is a store file, which lp64Fix's lib/amd64 -> lib rewrite of the builder text never reaches: its
  # fallback libdir made every GIR name lib/amd64/<lib>.so (measured: the typelib's libgobject failed to load).
  giFix = a: let giBuild = a.pname == "gobject-introspection"; in mkCores (if !giBuild && !(a.pname == "glib" && a ? nativeTools) then a
    else a // { build = ''mkdir -p "$TMPDIR/ldd"; ln -s /usr/bin/ldd "$TMPDIR/ldd/ldd"; export PATH="$TMPDIR/ldd:$PATH"'' + "\n"
      + (if giBuild then rep1 giShlibPatch (giShlibPatch + "\n" + giShlibSed) a.build else a.build)
      + (if giBuild && (builtins.head a.deps).drvPath != gtkBase.glib.drvPath then giCheck else ""); });
  giShlibPatch = "patch -p1 < ${../desktop/gtk/patches/gobject-introspection-1.86.0-absolute-shlib-path.patch}";
  # [4]: lp64Fix rewrites the literal text lib/amd64 in this builder too, which would turn the sed into a no-op
  giShlibSed = ''sed -i "s|'lib/amd6[4]'|'lib'|" giscanner/scannermain.py; ! grep -q 'amd6[4]' giscanner/scannermain.py'';
  # The final gobject-introspection (built on the GI glib, not on gtkBase's glib as gi0 is) gets the in-build check: g-ir-compiler
  # compiles glib's GLib-2.0 and GObject-2.0 GIRs, and ./a64-gi-check.c calls g_type_name through GObject-2.0.typelib, with this
  # package's libgirepository-1.0 on those typelibs and with glib's libgirepository-2.0 on glib's own: the typelib's
  # shared-library path and libffi's aarch64 call path, both at once.
  giCheck = let g = gtkBaseGI.glib; in ''

    mkdir "$TMPDIR/tl"
    for n in GLib-2.0 GObject-2.0; do "$out/bin/g-ir-compiler" --includedir=${g}/share/gir-1.0 ${g}/share/gir-1.0/$n.gir -o "$TMPDIR/tl/$n.typelib"; done
    for v in 1 2; do
      if [ $v = 1 ]; then f="-DGIREPO1 -I$out/include/gobject-introspection-1.0 -L$out/lib -Wl,-R,$out/lib -lgirepository-1.0"
      else f="-I${g}/include/glib-2.0/girepository -lgirepository-2.0"; fi
      $CC -I${g}/include/glib-2.0 -I${g}/lib/glib-2.0/include ${./a64-gi-check.c} -o "$TMPDIR/gichk$v" $f \
        -L${g}/lib -Wl,-R,${g}/lib -lgobject-2.0 -lglib-2.0
      if [ $v = 1 ]; then t="$TMPDIR/tl"; else t=${g}/lib/girepository-1.0; fi
      "$TMPDIR/gichk$v" "$t" | grep -qx 'gi-invoke GObject' || { echo "FATAL: gi invoke (girepository $v)" >&2; exit 1; }
    done
  '';
  # graphics/input.nix's pixman, and desktop/gtk/gfx.nix's cairo/pango/gdk-pixbuf (graphics = pixman only; no mesa/wayland on aarch64)
  gtkGfx = import ../desktop/gtk/gfx.nix { mkSrcPkg = mkCores; tools = gtkTools; inherit zlib; base = gtkBase; inherit (srcPkgs) nixChain;
    inherit (base) libxml2; graphics = glibs // { inherit (ginputS) pixman; inherit (glibsD) dbus; inherit (glibsS) wayland wayland-protocols; }; };
  mesaSet = import ./mesa.nix { mkSrcPkg = mkCores; tools = gtkTools; inherit zlib; inherit (cli) python3; bison = final.bison; inherit (homePkgs) flex;
    inherit (glibs) expat libffi; inherit (glibsS) wayland wayland-protocols libdrm; };
  # gfx.nix again with mesa and libxkbcommon for libepoxy/gtk3 only: cairo/pango/... ignore both, so b3's rows (gtkGfx) do not move
  gtkGfxM = import ../desktop/gtk/gfx.nix { mkSrcPkg = mkCores; tools = gtkTools; inherit zlib; base = gtkBase; inherit (srcPkgs) nixChain;
    inherit (base) libxml2; graphics = glibs // { inherit (ginputS) pixman libxkbcommon; inherit (glibsD) dbus; inherit (glibsS) wayland wayland-protocols libdrm;
      inherit (mesaSet) mesa; }; };
  # a64w: cli/ with an aarch64 gtkMeson (../aarch64/home.nix cliWith): c-qnew5.nix and c-qnew6.nix (x86 queue leaves that aarch64 has jobs
  # for too) on gtk's meson/gperf/libpng and graphics' samurai. No nasm (c-qalias.nix stays cli's); gtkTools is x86's GNU binutils farm,
  # which aarch64 has none of (no aarch64 binutils upstream): sh, already on every a64h PATH. zipHeaders (tnt, jama): this system, the
  # set's gcc wrapper and a64.plain (store-only builder and PATH, as hunspell-dict-en-us).
  cliQ = homePkgs.cliWith cliQArgs;
  # arch2: cliQ with gtk's nasm, for the recipes that name one (c-qalias.nix's libjpeg/libjpeg8, c-recipes4.nix's dav1d). Its own
  # instance, so no cliQ drv moves; only those attrs are taken from it.
  cliQN = homePkgs.cliWith (cliQArgs // { inherit (gtkTools) nasm; });
  cliQArgs = { inherit (gtkTools) meson gperf; inherit (gtools) samurai; inherit (gtkBase) libpng; nasm = null; gtkTools = a64.shAlias;
    inherit system; inherit (srcPkgs) gccWrapper; zipDrv = a: derivation (a64.plain a);
    # a64x: c-recipes4.nix's font/text recipes (libxft, woff2, libass, ...) on gtk/base.nix's set (freetype 2.14.3 + fontconfig 2.18.1, the
    # served aarch64 rows) and the .zip noto-sans; c-qnew7.nix's libjpeg-turbo users on gtk/base.nix's (served)
    inherit (gtkBase) freetype fontconfig harfbuzz fribidi glib pcre2 libjpeg-turbo ftPriv; noto-sans = cosmicData'.noto-sans; };
  # solnix-torrent.nix's libtorrent-rasterbar (the community seeder's client library): the set's openssl, nixChain's boost (headers)
  torrent = import ../solnix-torrent.nix { inherit mkSrcPkg; inherit (srcPkgs) openssl gccWrapper; inherit (srcPkgs.nixChain) boost; inherit (cli) cmake;
    inherit (base) pkgconf; binutils = null; gcc = null; gate = null; libc = null; inherit system; };
  # desktop/ as pkgs/illumos/default.nix wires it (data, xdg, help, cosmic-wallpapers); cargoPkg null: pop-launcher is never forced
  desk = import ../desktop { cargoPkg = null; graphics = null; fd = null; inherit mkSrcPkg; inherit (srcPkgs) bash;
    inherit (base) coreutils gnugrep gnused hostname jq hostTools; inherit (cli) file; hostfixTools = a64.buildToolsFarm; world = null; python3 = null; };
  cosmicData = import ../desktop/cosmic-data.nix { fetchurl = import <nix/fetchurl.nix>; tools = a64.buildToolsFarm; world = null; python3 = null;
    src = repo: sha256: import <nix/fetchurl.nix> {   # = pkgs/illumos/default.nix's (same FOD)
      name = "${repo}-epoch-1.5.0.tar.gz"; url = "https://codeload.github.com/pop-os/${repo}/tar.gz/refs/tags/epoch-1.5.0"; inherit sha256; }; };
  # the .zip fonts (cosmic-data.nix unzips with the store python3's zipfile): the same retarget, with the aarch64 python3 (b2)
  cosmicData' = builtins.mapAttrs (_: d: retarget' d (removeAttrs d.drvAttrs [ "world" ] // { inherit (cli) python3; }))
    { inherit (cosmicData) noto-sans noto-sans-mono fira-mono; };
  rep1 = a: b: s: let r = builtins.replaceStrings [ a ] [ b ] s; in if r == s then throw "a64r retarget: anchor not found: ${a}" else r;
  # a64w11: desktop/fonts.nix's data fonts (the aarch64 queue's font jobs) and cosmic-data.nix's freefont-ttf and noto-fonts-cjk-sans,
  # retargeted as cosmicData' (the store tools and the aarch64 python3's zipfile). terminus_font is not here: its Makefile build
  # takes bdftopcf/mkfontscale through a PATH suffix this retarget does not rewrite.
  fontsData = import ../desktop/fonts.nix { tools = a64.buildToolsFarm; world = null; python3 = null; bdftopcf = null; mkfontscale = null; };
  # arch3: terminus_font, from fonts.nix with the aarch64 python3, bdftopcf and mkfontscale; its PATH line carries those three as
  # extraPath, so the store-tools rewrite keeps that suffix (retarget' matches the line without one). Its Makefile runs
  # `bash ./configure` by name and make with SHELL=$tools/bin/bash (the farm has no bash): the store bash for both.
  fontsT = import ../desktop/fonts.nix { tools = a64.buildToolsFarm; world = null; inherit (cli) python3; inherit (cliQ) bdftopcf mkfontscale; };
  terminusA = let d = fontsT.terminus_font; in derivation (a64.plain (removeAttrs d.drvAttrs [ "world" "pname" "version" ] // {
    inherit system; tools = a64.buildToolsFarm;
    args = map (x: if x == "-c" then x else rep1 ''export PATH="$tools/bin:$world/bin:$world/usr/bin:''
      ''export PATH="$tools/bin:${srcPkgs.bash}/bin:''
      (rep1 ''SHELL="$tools/bin/bash"'' ''SHELL="${srcPkgs.bash}/bin/bash"'' x)) d.drvAttrs.args; }));
  fontsA = builtins.mapAttrs (_: d: retarget' d (removeAttrs d.drvAttrs [ "world" ] // { inherit (cli) python3; })) { inherit (fontsData) noto-fonts; };   # arch2
  fonts' = builtins.mapAttrs (_: d: retarget' d (removeAttrs d.drvAttrs [ "world" ] // { inherit (cli) python3; }))
    { inherit (fontsData) fira-go source-serif work-sans ubuntu-classic font-awesome iosevka-bin; inherit (cosmicData) freefont-ttf noto-fonts-cjk-sans; };
  # arch2: the aarch64 queue's apps/ and web/libs.nix leaves (gsettings-desktop-schemas, shared-mime-info, libsass, sassc, alacritty-
  # theme, libyaml), from those files as x86 builds them, on the aarch64 sets cliQ uses: gtk/base.nix's glib and gtk's meson (served),
  # graphics' samurai, and the shell alias for x86's GNU binutils farm (as cliQ). mkCores: the host's cores = 0 (gmake -j0, above).
  gtkA = gtkBase // { meson_1_10 = gtkTools.meson; gtkTools = a64.shAlias; inherit (gtkTools) gperf; };
  graphicsA = glibs // { inherit (gtools) samurai; };
  appsA = import ../apps { base = base // { mkSrcPkg = mkCores; }; inherit (homePkgs) world; inherit cli; graphics = graphicsA; gtk = gtkA;
    inputStack = null; };
  # arch5 (A7): apps/ on cliQ (the X libraries), gtkGfx's gdk-pixbuf and the Wayland/X input libraries that apps/x11.nix binds;
  # a second instance, so appsA's served drvs stay as they are
  appsX = import ../apps { base = base // { mkSrcPkg = mkCores; }; inherit (homePkgs) world; cli = cliQ; inputStack = null;
    gtk = gtkA // { inherit (gtkGfx) gdk-pixbuf; };
    graphics = graphicsA // { inherit (ginputS) pixman xkeyboard-config libxkbcommon; inherit (glibsS) wayland wayland-protocols libdrm; }; };
  webA = import ../web { base = base // { mkSrcPkg = mkCores; }; inherit (homePkgs) world; cli = cliQ; graphics = graphicsA; gtk = gtkA;
    apps = appsA; desktop = null; cargoPkg = null; media = null; };
  # arch3: audio/'s PipeWire (x86: pkgs/illumos/default.nix's audio) on the aarch64 sets: the dbus with its libbsm slice, gtk's meson
  # and glib, graphics' samurai, and the shell alias for x86's GNU binutils farm (as cliQ).
  audioA = import ../audio { mkSrcPkg = mkCores; inherit (base) pkgconf hostTools; inherit (homePkgs) world; inherit (glibsD) dbus;
    inherit (gtools) samurai; inherit (cli) python3 gnupatch lua5_4 gnum4; inherit (srcPkgs) gettext; gtkTools = a64.shAlias;
    inherit (gtkBase) glib; meson = gtkTools.meson; pcPriv = [ gtkBase.pcre2 glibs.libffi srcPkgs.zlib ]; };
  # arch4: json-glib without introspection (./a64-jsonglib.nix), on audioA's sets
  jsonA = import ./a64-jsonglib.nix { mkSrcPkg = mkCores; inherit (base) pkgconf hostTools; inherit (homePkgs) world; inherit (gtools) samurai;
    inherit (cli) python3; inherit (base) gettext; gtkTools = a64.shAlias; inherit (gtkBase) glib; meson = gtkTools.meson;
    pcPriv = [ gtkBase.pcre2 glibs.libffi srcPkgs.zlib ]; };
  # arch3: input-stack's libevdev, a mkSrcPkg recipe (libudev-solnix stays x86: a plain derivation that names x86's lib/amd64)
  inputA = import ../input-stack { mkSrcPkg = mkCores; inherit (base) pkgconf hostTools; meson = gtkTools.meson; inherit (gtools) samurai;
    libc = null; inherit (homePkgs) world; inherit (cli) python3 bzip2-bin; gate = null; solnixDev = null; tools = [ ]; inherit system; };
  # .tar.bz2: x86 decompresses through the store python3's bz2 module; aarch64 uses bzip2-bin (b1's rows were built so, before python3)
  pyBz2 = ''"$python3/bin/python3" -c 'import bz2, shutil, sys; shutil.copyfileobj(bz2.open(sys.argv[1]), sys.stdout.buffer)' "$src" | tar xf -'';
  retarget = d: retarget' d (removeAttrs d.drvAttrs [ "world" "python3" ]);
  # x86's data drvs carry pname/version (wave11); aarch64 drops them until its rebuild, so its served drvs stay put.
  retarget' = d: attrs0: let attrs = removeAttrs attrs0 [ "pname" "version" ]; in derivation (a64.plain (attrs // { inherit system; tools = a64.buildToolsFarm;
    # the recipe's PATH line -> the store tools + bzip2, gated (data.nix gates it already, cosmic-data.nix does not: one gate each)
    args = map (x: if x == "-c" then x else rep1 ''export PATH="$tools/bin:$world/bin:$world/usr/bin";'' ''export PATH="$tools/bin:${final.bzip2-bin}/bin"; /usr/bin/bash ${../path-gate.sh};''
      (builtins.replaceStrings [ pyBz2 ''export PATH="$tools/bin:$world/bin:$world/usr/bin"; /usr/bin/bash ${../path-gate.sh};'' ]
        [ ''bzip2 -dc "$src" | tar xf -'' ''export PATH="$tools/bin:$world/bin:$world/usr/bin";'' ] x)) d.drvAttrs.args; }));
in
{
  inherit (cli) iana-etc mailcap tzdata mpdecimal gmp6 mpfr libmpc giflib cpio;
  inherit (glibs) expat libffi;
  inherit (ginput) hwdata;
  inherit (gtkBase) libpng;
  # batch 2 (a64r b2): python3 and the C tier that needs no meson. Not yet: bdwgc (gcconfig.h: __aarch64__ on a non-Linux/BSD OS is NOSYS, no UNIX_LIKE: a port, then w3m), screen (b7: its own gate libs),
  # whisper-cpp (x86 SIMD flags), lsof
  # (builds with ./default.nix's ARCH64B + zlib fixes, but its in-build `lsof -p $$` needs kvm_open of /dev/kmem, which nixbld on
  # the aarch64 host may not open: "kvm_open ... Permission denied". A host permission; held, not worked around)
  inherit (cli) python3 tcl groff texinfo hunspell pinentry-curses fmt catch2_3;
  # libdb1: libdb 2026.10.7.2 (Oracle Berkeley DB 5.3.28's replacement), from cli/c-libdb.nix, on the fixed tcl (its test suite)
  inherit (cli) libdb berkeleydb;
  inherit (gtkTools) gperf nasm; inherit (gtools) samurai;
  inherit (gtkBase) pcre2 libjpeg-turbo;
  # batch 3 (a64r b3): meson and the glib/freetype/harfbuzz tier (desktop/gtk/), on the store python3
  inherit (gtkTools) meson ninja;
  inherit (gtkBase) glib fribidi freetype harfbuzz;
  # batch 3, then: the three .zip fonts (b2's python3 unzips them), pixman, fontconfig (default fonts: noto-sans), cairo, pango, gdk-pixbuf
  inherit (cosmicData') noto-sans noto-sans-mono fira-mono;
  inherit (ginputS) pixman;
  inherit (gtkBase) fontconfig;
  inherit (gtkGfx) cairo pango gdk-pixbuf;
  # batch 4 (a64r b4): the Wayland client libraries and seat/input data (graphics/), on gtk's meson
  inherit (glibsS) wayland wayland-protocols libdrm;
  inherit (glibsD) dbus; illumos-gate-libs-dbus = dbusWorld;
  inherit (gtkGfx) at-spi2-core;
  # batch 7 (a64r b7)
  inherit (gtkGfx) grim;
  inherit (torrent) libtorrent-rasterbar;
  inherit (cli) screen; illumos-gate-libs-screen = screenWorld;
  # a64s batch 2: bdwgc (ported: ./bdwgc-aarch64-illumos.patch, its suite in the build, ./default.nix perPkg), then w3m on it
  inherit (cli) bdwgc w3m;
  # a64s batch 3: mesa, software only (./mesa.nix: gallium swrast, EGL/GBM/GLES2), on b4's wayland/libdrm and gtk's meson
  inherit (mesaSet) mesa packaging mako markupsafe;   # the three python build tools get rows too (a fresh builder substitutes them)
  inherit (gtkGfxM) libepoxy gtk3;   # desktop/gtk/gfx.nix's, on ./mesa.nix (x86: graphics' iris mesa)
  # a64s batch 4: nspr (ported: ./default.nix perPkg, two patches, its own test suite in the build), then nss on it
  inherit (base) nspr nss;
  # batch 6 (a64r b6): more of the C tier (cli/, base-src)
  inherit (cli) lynx neomutt;
  inherit (base) openssh; illumos-gate-libs-ssh = sshWorld;
  # cli/c-recipes2.nix's dictionary is a plain x86 drv (store coreutils + python3 zipfile + hunspell's check): aarch64 builder and tools
  hunspell-dict-en-us = derivation (a64.plain (cli.hunspell-dict-en-us.drvAttrs // { inherit system; }));
  inherit (ginputS) xkeyboard-config libxkbcommon libdisplay-info seatd;
  inherit (base) smartmontools libxml2;   # libxml2: on the set's zlib (./default.nix perPkg)
  inherit (desk) xdg-utils xdg-user-dirs;
  solnix-help = derivation (a64.plain (removeAttrs desk.solnix-help.drvAttrs [ "pname" "version" ] // { inherit system; }));
  # a64w: c-qnew5.nix + c-qnew6.nix (every attr has an aarch64 job at the x86 target), and the c-recipes3/4 inputs aarch64 has jobs for
  inherit (cliQ) dos2unix argp-standalone lzlib gengetopt halibut libestr libnxml tnt jama liblockfile base16-schemes base24-schemes m4ri tie
    libndtypes wdiff c-stdaux updfparser libee libmrss lockfile-progs m4rie libxnd c-siphash plzip tarlz pkgdiff id3lib id3v2 help2man libiff
    libilbm dns-root-data lrzsz libdicom cyclonedds easel libtommath libkate libhubbub ncompress pbzip2 memtailor curlpp gnulib libdatrie
    libmediainfo expected-lite libuecc libtomcrypt pigz mathic libthai mediainfo ecdsautils;
  inherit (cliQ) lzip uthash netsurf-buildsystem libparserutils libzen libogg check gtest;
  # a64x: c-recipes3.nix / c-recipes4.nix (a64w next-batch2) and c-qnew7.nix / c-qnew8.nix attrs with an aarch64 queue job at the
  # x86 version, by queue priority (b1)
  inherit (cliQ) libxau libxdmcp spdlog xtrans libpthread-stubs doctest lerc libnet libpipeline game-music-emu vulkan-headers util-macros amf-headers
    opencl-headers cjson utf8proc zimg nv-codec-headers spirv-headers libargon2 soundtouch libmpg123 libconfig soxr ladspa-header libfontenc
    popt yasm cereal font-util cmocka libmodplug gsm llhttp zopfli libxshmfence openapv libxfont_2 libvorbis libmd libbsd;
  # a64x b2
  inherit (cliQ) vo-aacenc libcbor libvpx libtheora libaec mcpp microsoft-gsl aws-c-common libplist plutovg gflags yaml-cpp capstone utf8cpp oniguruma
    libexif scdoc minizip fast-float hiredis lmdb range-v3 cmark cfitsio geoip libiscsi dotconf jpegoptim sfsexp uriparser plutosvg
    libimobiledevice-glue taglib libzip pugixml snappy bdftopcf libmaxminddb rpcsvc-proto opencore-amr aws-checksums aws-c-compression
    aws-c-sdkutils;
  # a64x b3
  inherit (cliQ) aws-c-cal gsl mtools potrace libasyncns libltc libmspack peg xbitmaps libdeflate htslib libhwy libuv uvwasi xfs
    libunibreak libdivsufsort pegtl libssh rtrlib libyubikey clipper2 codec2 lunasvg seqtk protozero enet sparsehash libmpcdec samtools
    immer libb64 jsoncons small primesieve primecount qrcodegen fstrm libedit capnproto msgpack-cxx abseil-cpp muparser libunistring
    jsoncpp;
  # a64x b4
  inherit (cliQ) byacc miniupnpc zlib-ng eigen imath libev loguru protobuf libidn2 libtasn1 lzo termcolor libssh2 jansson
    jemalloc libxcrypt srt cli11 verdict exprtk asio robin-map vo-amrwbenc hdrhistogram_c uavs3d http-parser rhash yyjson nbytes nghttp3
    argtable heatshrink linenoise msgpack-c libz celt bbe cadical chmlib dash discount fcgi judy kytea;
  # a64x p1 (python3 in the build closure: eval-closable once inputs stop at served, gatefix1)
  inherit (cliQ) xcb-proto libxcb libx11 libxext libxrender libxft woff2 libglvnd liblc3 zix libxfixes libxcvt unzip zip libxrandr
    libopus libxinerama libxcb-util libxv libxcb-render-util lv2 libice wayland-scanner libxcb-keysyms libxxf86vm libxcb-wm
    libxkbfile libxi libxcb-image libxcursor libxcomposite libxdamage opusfile libxtst inih libxscrnsaver libxres libvdpau
    spice-protocol;
  # a64x p2 (python3 closure, as p1)
  inherit (cliQ) libxcb-cursor xinput bcftools fonttosfnt cmark-gfm libopusenc mkfontscale cherry libsysprof-capture libxvmc libxpresent
    libmpdclient re2c tk libspnav libsixel bstring canfigger cgif frozen libebml libmicrodns lyra lzop parson pystring directx-headers
    simde;
  inherit (cli) which;   # c-recipes3.nix: wdiff's test suite runs it (./default.nix perPkg); its own aarch64 job
  # a64w11 b1: cli attrs x86 already builds that the aarch64 queue has jobs for at the x86 version (C, script and Python leaves)
  inherit (cliQ) cgdb compdb coreutils-prefixed fmt_10 fmt_11 fmt_9 fossil gawk git-filter-repo gnumake42 httpie isl isl_0_23
    isl_0_27 libbacktrace libiberty libiconvReal libid3tag m4 mdp mktorrent mtr nixpkgs-review nnn nyancat pgformatter pipx s3cmd
    tldr urlscan vdpauinfo xmlstarlet yadm zeromq zsync;
  # a64w11 b2: the aarch64 queue's data fonts (fonts' above)
  inherit (fonts') fira-go source-serif work-sans ubuntu-classic font-awesome iosevka-bin freefont-ttf noto-fonts-cjk-sans;
  # a64w11 b2: more cli attrs the aarch64 queue asks for, with their aarch64 fixes (./default.nix perPkg)
  inherit (cliQ) conduit doxygen flamegraph lcms2 libtiff libwebp pfetch;
  # a64w11 b4: four more with aarch64 fixes (./default.nix perPkg: their own gate-lib sets, optipng's configure)
  inherit (cliQ) fastfetch iperf3 optipng redir;
  # arch1: the maintainer's lsof (its own gate-lib set, ./default.nix perPkg) and the queue's vim
  inherit (cliQ) lsof vim;
  # arch2 (A4): aarch64 queue leaves at x86's versions, with their aarch64 fixes (./default.nix perPkg) where they need one
  inherit (cliQ) bashNonInteractive libpciaccess;
  inherit (cliQN) libjpeg libjpeg8 dav1d;
  inherit (appsA) alacritty-theme gsettings-desktop-schemas shared-mime-info libsass sassc;
  inherit (webA) libyaml;
  # arch3 (A5): more aarch64 queue leaves at x86's versions (./default.nix perPkg where they need an aarch64 fix). web/ now takes
  # cliQ (cli with gtk's meson), whose nettle gnutls needs; libyaml's drv is the same through either set.
  inherit (webA) ruby gnutls p11-kit;
  inherit (cliQN) svt-av1;
  inherit (cliQ) libtpms;
  inherit (audioA) pipewire;
  terminus_font = terminusA;
  inherit (inputA) libevdev;
  inherit (jsonA) json-glib;   # arch4
  inherit (gtkBaseGI) gobject-introspection;   # gi1
  # Build inputs that no other attr names, so that a queue job can publish them: the two stages before gobject-introspection (one built
  # on a glib without introspection, and the glib built with that), doxygen's flex, cli/'s bison (doxygen, html2text and xkbcomp take
  # it; `bison` is built without yacc), and the binutils whose objcopy and readelf gdb-add-index runs.
  gobject-introspection-stage0 = gtkBaseGI.gi0; glib-introspection = gtkBaseGI.glib;
  inherit (cliQ) flex_2_6_4;
  bison-with-yacc = cliQ.bison;
  inherit (homePkgs.baseSet) binutils;
  inherit (fontsA) noto-fonts;
  # arch4 (A6): the shared cli/c-a6.nix (x86 builds the same recipes), through cliQ (c10's lzip, for ed's .tar.lz)
  inherit (cliQ) lz4 ed time unifdef hello sharutils libdaemon lhasa duktape json_c apr aspell mandoc;
  # arch5 (A7): aarch64 queue leaves at x86's versions whose inputs aarch64 now serves
  inherit (cliQN) lame;
  inherit (appsX) xkbcomp libnotify;
  inherit (webA) hyphen;
  # a64w11 b3: the rest of the aarch64 cli set's x86 attrs that build and gate on aarch64 as they are (no queue job names them yet)
  inherit (cliQ)
    banner bar bgpq4 c-ares catdoc ccd2iso cfv cksfv clzip cpputest csv2latex csv2odf diction docbook-xsl-nons dpic dvd-vr
    findnewest flawfinder fypp fzy gdb genromfs geos git-machete glm gmm guff hexd howard-hinnant-date html2text jpeginfo
    lesspass-cli libasr libdbi libdvbpsi libexttextcat libiconvDep libidn libitl libpaper libstemmer libudfread libuninameslist
    libupnp liburcu libwapcaplet libwhich libxslt loadwatch log4cplus lua5_4 mdds memtester micro-httpd mimalloc miscfiles
    mkrand nbtscan nettle nlopt nrg2iso nsplist pdfcrack perfect-hash pixd protocol pypi-mirror "python3.13-argcomplete"
    "python3.13-build" "python3.13-calver" "python3.13-certifi" "python3.13-charset-normalizer" "python3.13-click"
    "python3.13-colorama" "python3.13-defusedxml" "python3.13-docutils" "python3.13-editables" "python3.13-filelock"
    "python3.13-flit-core" "python3.13-hatch-vcs" "python3.13-hatchling" "python3.13-idna" "python3.13-installer"
    "python3.13-markdown-it-py" "python3.13-mdurl" "python3.13-multidict" "python3.13-packaging" "python3.13-pathspec"
    "python3.13-pip" "python3.13-platformdirs" "python3.13-pluggy" "python3.13-poetry-core" "python3.13-pygments"
    "python3.13-pyproject-hooks" "python3.13-pysocks" "python3.13-python-dateutil" "python3.13-python-magic"
    "python3.13-requests" "python3.13-requests-toolbelt" "python3.13-rich" "python3.13-setuptools" "python3.13-setuptools-scm"
    "python3.13-shtab" "python3.13-six" "python3.13-termcolor" "python3.13-tomlkit" "python3.13-trove-classifiers"
    "python3.13-typing-extensions" "python3.13-urllib3" "python3.13-urwid" "python3.13-userpath" "python3.13-vcs-versioning"
    "python3.13-wcwidth" "python3.13-wheel" pywalfox-native qdldl qhull rankwidth readexe redo-c rfc-bibtex rgxg rtptools rw
    safefile sdate sic snore sphinxygen spirv-tools sshping stress syncrclone t1utils talkfilters termbox teseq texi2mdoc
    tinyxml-2 tivodecode tomlc99 tre txt2tags ucl vttest wbox xe xenomapper xtermcontrol;
} // builtins.mapAttrs (_: retarget) {
  inherit (desk) sound-theme-freedesktop adwaita-icon-theme dejavu-fonts liberation-fonts noto-fonts-color-emoji cosmic-wallpapers;
  inherit (cosmicData) open-sans hicolor-icon-theme pop-icon-theme cosmic-icons;
}
