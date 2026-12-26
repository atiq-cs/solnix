# desktop/gtk/base.nix -- glib and the font/image libraries under pango, cairo and gtk3, from source (nixpkgs 7f81d69
# versions and tarballs; illumos fixes from OI oi-userland where upstream still needs them).
{ mkSrcPkg, tools, zlib, python3, cmake, graphics, nixChain, noto-sans
, a64Fonts ? false   # aarch64 (a64r-pkgs.nix): freetype 2.14.3 + fontconfig 2.18.1 until the aarch64 lane bumps them (served A rows)
  # GObject introspection (wave11): { flex, bison, setuptools } turns it on, as NixOS builds glib and the GTK stack; null (aarch64,
  # whose a64r imports this file) keeps every drv as it was until the aarch64 rebuild.
, giTools ? null
}:
let m = tools.mesonBuild; inherit (graphics) libffi expat;
  # x86: freetype 2.15.0 (.sig Werner Lemberg E30674707856409FF1948010BE6C3AAC63AD8E3F) and fontconfig 2.18.3 (sha256 = upstream's
  # .sha256sum), the x86 queue's targets. The OI GS patch applies to 2.15.0; freetype2.pc stays 26.x (version_info 26:7:20).
  ftV = if a64Fonts then { v = "2.14.3"; h = "36bc4f1cc413335368ee656c42afca65c5a3987e8768cc28cf11ba775e785a5f"; }
    else { v = "2.15.0"; h = "93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"; };
  fcV = if a64Fonts then { v = "2.18.1"; h = "2300f3dbfa7253b3a44f4feecdbc8dfa45dde5dc2cfb71fceaf31f394cb41031"; }
    else { v = "2.18.3"; h = "4f7b554a38cdf78c033f666c8871f3749e14a094f65a07f630c91ed0b43d35e3"; };
  gi = giTools != null;
in
rec {
  # what a recipe adds for its GIR (empty without introspection, so those drvs keep their text)
  giNative = if gi then [ gobject-introspection ] else [ ];
  giSh = if gi then "\n" + giEnv else "";   # appended to a line: without GI the build text is byte-identical
  giFeat = if gi then "enabled" else "disabled";
  giBool = if gi then "true" else "false";
  # The shell line a GIR-building recipe runs: g-ir-scanner and g-ir-compiler find the GIRs of the recipe's deps (glib's
  # GLib-2.0, harfbuzz's HarfBuzz-0.0, ...) through XDG_DATA_DIRS, as NixOS's gobject-introspection setup hook sets it.
  # HOME is the build directory: g-ir-scanner makes ~/.cache/g-ir-scanner and ~/.local/share, and a builder running as root
  # with no sandbox would create Nix's /homeless-shelter there, after which nix refuses every build.
  giEnv = ''export HOME="$W" XDG_DATA_DIRS="$(for d in $depsArg $linkDepsArg; do printf '%s/share:' "$d"; done)"'';
  # freetype2.pc Requires.private zlib/libpng/libbrotlidec: pkg-config needs them to answer at all (link time only)
  ftPriv = [ zlib libpng nixChain.brotli nixChain.bzip2 ];

  pcre2 = mkSrcPkg {
    pname = "pcre2"; version = "10.49";   # CVE-2026-103111 (High: JIT out-of-bounds write); .sig: Nicholas Wilson 2A98E77EB6F24CA8
    src = { url = "https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.49/pcre2-10.49.tar.gz";
            sha256 = "929f0b20e62879252a15886b06c89f1edef61a363cbd5826fb041080a5e557ae"; };
    deps = [ zlib ];
    build = ''
      # nixpkgs: 16/32-bit libs + JIT (sealloc: Linux memfd only, so off here)
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static \
        --enable-pcre2-16 --enable-pcre2-32 --enable-jit
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install
      find "$out/share/doc" -delete 2>/dev/null || true
      echo abc123 | "$out/bin/pcre2grep" -o '[0-9]+' | grep -qx 123 || { echo "FATAL: pcre2grep" >&2; exit 1; }
    '';
  };

  # glib 2.88 (glib, gobject, gio, gmodule + tools). No introspection (no gobject-introspection yet: nothing in the
  # browser path needs a typelib), no dtrace probes, no xattr (illumos has no getxattr), kqueue/inotify absent so
  # GFileMonitor uses its polling fallback. OI's patches that upstream still lacks: ipv6 getaddrinfo family check
  # and iconv_close(-1) (illumos 14937). libintl from the gate (libc), iconv = libc's (OI and NixOS both use the libc
  # iconv; GNU libiconv's iconv.h declares const char ** and glib's g_iconv fails -Wincompatible-pointer-types, measured).
  # glib 2.88.1. With introspection, as NixOS: gi0 (gobject-introspection on glib0, a glib without it) is the build tool
  # that makes glib's own GLib/GObject/Gio/GModule GIRs; everything else then uses the final gobject-introspection, built on
  # this glib, so one process never loads two libglibs.
  glib = if gi then mkGlib gi0 else glib0;
  glib0 = mkGlib null;
  mkGlib = giTool: mkSrcPkg ({
    pname = "glib"; version = "2.88.1";
    src = { url = "https://download.gnome.org/sources/glib/2.88/glib-2.88.1.tar.xz";
            sha256 = "51ab804c56f6eab3e5045c774d1290ac5e4c923d4f9a3d8e33123bee45c1840e"; };
    deps = [ pcre2 libffi zlib ];
    # libgio/libglib's DWARF names $out (GIO_MODULE_DIR, the charset.alias dir): split-debug-od.sh keeps those .debug files
    # uncompressed, or --check DIFFERS in -debug only (Nix cannot rewrite the scratch out hash inside zlib; glibdbg 2026-11-11)
    # With introspection glib runs g-ir-scanner itself: HOME as giEnv, appended to a line so that glib0's text does not move.
    build = ''
      ${tools.path}${if giTool == null then "" else "\nexport HOME=\"$W\""}
      patch -p1 < ${./patches/glib-2.88.1-illumos-ipv6-check.patch}
      patch -p1 < ${./patches/glib-2.88.1-illumos-iconv-close.patch}
      ${m "-Dxattr=false -Dselinux=disabled -Dlibmount=disabled -Ddtrace=disabled -Dsystemtap=disabled -Dsysprof=disabled -Dintrospection=${if giTool == null then "disabled" else "enabled"} -Dman-pages=disabled -Ddocumentation=false -Dtests=false -Dglib_debug=disabled -Dlibelf=disabled -Dnls=enabled -Dbsymbolic_functions=false '-Dc_link_args=-lsocket -lnsl'"}
      # the python tools (gdbus-codegen, glib-mkenums, glib-genmarshal) name the store python3, as nixpkgs' patchShebangs
      for f in "$out"/bin/*; do head -c 64 "$f" | grep -q '^#!/usr/bin/env python3' && sed -i "1s@.*@#!${python3}/bin/python3@" "$f"; done
      "$out/bin/glib-mkenums" --version | grep -q '2\.88' || { echo "FATAL: glib-mkenums (store python3 shebang)" >&2; exit 1; }
      # a GObject + GMainLoop + GIO round trip, compiled against the installed headers
      cat > "$TMPDIR/t.c" <<'EOF'
    #include <gio/gio.h>
    static gboolean q(gpointer l) { g_main_loop_quit(l); return G_SOURCE_REMOVE; }
    int main(void) { GMainLoop *l = g_main_loop_new(NULL, FALSE); g_timeout_add(10, q, l); g_main_loop_run(l);
      GFile *f = g_file_new_for_path("/etc/passwd"); char *c; gsize n;
      if (!g_file_load_contents(f, NULL, &c, &n, NULL, NULL) || n == 0) return 2;
      GRegex *r = g_regex_new("^root:", G_REGEX_MULTILINE, 0, NULL); if (!g_regex_match(r, c, 0, NULL)) return 3;
      g_print("glib-ok %s\n", g_uri_escape_string("a b", NULL, FALSE)); return 0; }
    EOF
      $CC -I"$out/include/glib-2.0" -I"$out/lib/amd64/glib-2.0/include" "$TMPDIR/t.c" -o "$TMPDIR/t" \
        -L"$out/lib/amd64" -Wl,-R,"$out/lib/amd64" -lgio-2.0 -lgobject-2.0 -lglib-2.0
      CHARSET=UTF-8 "$TMPDIR/t" | grep -qx 'glib-ok a%20b' || { echo "FATAL: glib round trip" >&2; exit 1; }
    '';
  } // (if giTool == null then { } else { nativeTools = [ giTool ];
    # gobject-introspection-1.0.pc Requires glib-2.0: glib0 answers that (the build tool's own glib)
    linkDeps = [ giTool glib0 ]; }));

  # gobject-introspection 1.86.0 (LGPL-2.0-or-later / MIT; nixpkgs' version): g-ir-scanner, g-ir-compiler and libgirepository.
  # Four illumos fixes, each measured on a solnix host: -D__EXTENSIONS__ (flex's scannerlexer.c includes signal.h under a
  # feature macro that hides siginfo_t); glib's .pc private deps on the pc path; distutils, which giscanner imports and Python
  # 3.12 dropped, from setuptools' vendored copy (NixOS propagates setuptools into the scanner's python), linked beside giscanner
  # so the installed g-ir-scanner finds it too; and OI's patch for illumos ld, which has no --no-as-needed and links every -l
  # anyway. Plus nixpkgs' absolute_shlib_path.patch (lib/amd64 here): the GIRs name their libraries by store path, so a typelib
  # loads with no LD_LIBRARY_PATH.
  mkGi = g: mkSrcPkg {
    pname = "gobject-introspection"; version = "1.86.0";
    src = { url = "https://download.gnome.org/sources/gobject-introspection/1.86/gobject-introspection-1.86.0.tar.xz";
            sha256 = "920d1a3fcedeadc32acff95c2e203b319039dd4b4a08dd1a2dfd283d19c0b9ae"; };
    deps = [ g libffi ]; linkDeps = [ pcre2 zlib ];
    nativeTools = [ g giTools.flex giTools.bison python3 ];
    build = ''
      ${tools.path}
      export HOME="$W"   # g-ir-scanner writes under ~ (giEnv)
      patch -p1 < ${./patches/gobject-introspection-1.86.0-illumos-no-as-needed.patch}
      patch -p1 < ${./patches/gobject-introspection-1.86.0-absolute-shlib-path.patch}
      ST=${giTools.setuptools}/lib/python3.13/site-packages
      mkdir -p "$TMPDIR/pydu"; ln -s "$ST/setuptools/_distutils" "$TMPDIR/pydu/distutils"
      # PYTHONPATH skips setuptools' .pth hook that would install the distutils shim; jaraco & co. come from its _vendor
      export PYTHONPATH="$TMPDIR/pydu:$ST:$ST/setuptools/_vendor"
      ${m "-Dcairo=disabled -Ddoctool=disabled -Dgtk_doc=false -Dtests=false -Dbuild_introspection_data=true -Dc_args=-D__EXTENSIONS__"}
      GD="$out/lib/amd64/gobject-introspection"; ln -s "$ST/setuptools/_distutils" "$GD/distutils"; ln -s "$ST/setuptools" "$GD/setuptools"
      for v in "$ST"/setuptools/_vendor/*/; do ln -s "$v" "$GD/$(basename "$v")"; done
      env -u PYTHONPATH "$out/bin/g-ir-scanner" --version | grep -q "^g-ir-scanner 1\\.86\\.0" || { echo "FATAL: g-ir-scanner --version" >&2; exit 1; }
    '';
  };
  gi0 = mkGi glib0;
  gobject-introspection = if gi then mkGi glib else null;

  libpng = mkSrcPkg {
    pname = "libpng"; version = "1.6.58";
    src = { url = "https://downloads.sourceforge.net/libpng/libpng-1.6.58.tar.xz";
            sha256 = "28eb403f51f0f7405249132cecfe82ea5c0ef97f1b32c5a65828814ae0d34775"; };
    deps = [ zlib ];
    build = ''
      ${tools.path}
      # nixpkgs' libpng-apng (Firefox's system libpng must have APNG)
      gzip -dc ${import <nix/fetchurl.nix> { url = "https://downloads.sourceforge.net/sourceforge/libpng-apng/libpng-1.6.58-apng.patch.gz";
        sha256 = "eee7dea22ed502868017971c86c63c4ed1e6085de0baebfdcc3d3322f00f3eb0"; }} | patch -Np1
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static
      gmake -j''${NIX_BUILD_CORES:-8}; gmake pngtest; gmake install   # two goals in one -j run race on the same objects
      grep -q png_get_acTL "$out/include/libpng16/png.h" || { echo "FATAL: no APNG API" >&2; exit 1; }
      ./pngtest pngtest.png "$TMPDIR/o.png" | grep -q PASS || { echo "FATAL: pngtest" >&2; exit 1; }
    '';
  };

  libjpeg-turbo = mkSrcPkg {
    pname = "libjpeg-turbo"; version = "3.1.4.1";
    src = { url = "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/3.1.4.1/libjpeg-turbo-3.1.4.1.tar.gz";
            sha256 = "ecae8008e2cc9ade2f2c1bb9d5e6d4fb73e7c433866a056bd82980741571a022"; };
    linkDeps = [ tools.nasm ];
    build = ''
      # nasm names each object's STT_FILE symbol after its input path as given, and has no prefix map. cmake passes absolute
      # sources, so libjpeg.so's .SUNW_ldynsym named the build dir (gate B8): this wrapper hands nasm the path relative to its cwd.
      printf '%s\n' '#!/usr/bin/bash' \
        'rel() { local d=$PWD up=; while [ "''${1#"$d"/}" = "$1" ]; do d=''${d%/*}; up=../$up; done; printf %s "$up''${1#"$d"/}"; }' \
        "a=(); for x in \"\$@\"; do case \"\$x\" in $SRC/*) x=\$(rel \"\$x\");; esac; a+=(\"\$x\"); done" \
        'exec ${tools.nasm}/bin/nasm "''${a[@]}"' > "$W/nasm"
      chmod +x "$W/nasm"
      ${cmake}/bin/cmake -S . -B _b -DCMAKE_INSTALL_PREFIX="$out" -DCMAKE_INSTALL_LIBDIR=lib/amd64 \
        -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER="$CC" -DENABLE_STATIC=0 -DENABLE_SHARED=1 \
        -DCMAKE_ASM_NASM_COMPILER="$W/nasm" -DREQUIRE_SIMD=1 -DCMAKE_SKIP_RPATH=ON
      gmake -C _b -j''${NIX_BUILD_CORES:-8} install
      find "$out/share/doc" -delete 2>/dev/null || true
      "$out/bin/djpeg" -ppm testimages/testorig.jpg | head -c 2 | grep -qx P6 || { echo "FATAL: djpeg" >&2; exit 1; }
    '';
  };

  # freetype without harfbuzz (nixpkgs builds it so; harfbuzz depends on freetype, not the reverse). OI's GS fix:
  # <sys/regset.h> defines GS on x86 illumos, which clobbers TT_ExecContext's GS member.
  freetype = mkSrcPkg {
    pname = "freetype"; version = ftV.v;
    src = { url = "https://download.savannah.gnu.org/releases/freetype/freetype-${ftV.v}.tar.xz";
            sha256 = ftV.h; };
    deps = [ zlib libpng nixChain.bzip2 nixChain.brotli ];
    build = ''
      ${tools.path}
      patch -p1 < ${./patches/freetype-2.14.3-illumos-gs-conflict.patch}
      GNUMAKE=gmake ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --enable-freetype-config \
        --with-zlib=yes --with-png=yes --with-bzip2=yes --with-brotli=yes --with-harfbuzz=no
      # TOP_DIR=.: builds/unix/unix-def.mk sets TOP_DIR := $(shell cd $(TOP_DIR); pwd), so libtool's -o, and the STT_FILE symbol
      # illumos ld names after it (.SUNW_ldynsym and .symtab), were the absolute build dir (gate B8). A command-line value wins.
      gmake TOP_DIR=. -j''${NIX_BUILD_CORES:-8}; gmake TOP_DIR=. install
      PKG_CONFIG_PATH="$out/lib/amd64/pkgconfig" pkg-config --modversion freetype2 | grep -q '^26\.' || { echo "FATAL: freetype2.pc" >&2; exit 1; }
    '';
  };

  # fontconfig, as nixpkgs: compiled-in sysconfdir /etc, so at run time it reads the system's /etc/fonts/fonts.conf
  # (written by the desktop module); `make install sysconfdir=$out/etc` keeps the default config in the store.
  # Default font dir when no config loads: the store noto-sans (nixpkgs uses dejavu.minimal).
  fontconfig = mkSrcPkg {
    pname = "fontconfig"; version = fcV.v;
    src = { url = "https://gitlab.freedesktop.org/api/v4/projects/890/packages/generic/fontconfig/${fcV.v}/fontconfig-${fcV.v}.tar.xz";
            sha256 = fcV.h; };
    deps = [ freetype expat ];
    linkDeps = ftPriv;
    build = ''
      ${tools.path}
      export PATH=${tools.gperf}/bin:$PATH
      ./configure --prefix="$out" --libdir="$out/lib/amd64" --disable-static --disable-docs \
        --sysconfdir=/etc --localstatedir=/var --with-cache-dir=/var/cache/fontconfig \
        --with-default-fonts=${noto-sans}/share/fonts PYTHON=${python3}/bin/python3
      gmake -j''${NIX_BUILD_CORES:-8}; gmake install fc_cachedir="$TMPDIR/dummy" RUN_FC_CACHE_TEST=false sysconfdir="$out/etc"
      mkdir -p "$out/share/man/man1" "$out/share/man/man5"   # no GNU install on a solnix host (pkgc1 host-tools audit)
      cp doc/fc-*.1 "$out/share/man/man1/"; cp doc/fonts-conf.5 "$out/share/man/man5/"
      FONTCONFIG_FILE="$out/etc/fonts/fonts.conf" "$out/bin/fc-list" : family | grep -q 'Noto Sans' \
        || { echo "FATAL: fc-list does not see the default fonts" >&2; exit 1; }
    '';
  };

  fribidi = mkSrcPkg {
    pname = "fribidi"; version = "1.0.16";
    src = { url = "https://github.com/fribidi/fribidi/releases/download/v1.0.16/fribidi-1.0.16.tar.xz";
            sha256 = "1b1cde5b235d40479e91be2f0e88a309e3214c8ab470ec8a2744d82a5a9ea05c"; };
    build = ''
      ${m "-Ddocs=false -Dtests=false"}
      printf 'abc\n' | "$out/bin/fribidi" --nopad | grep -qx abc || { echo "FATAL: fribidi" >&2; exit 1; }
    '';
  };

  # harfbuzz with glib/gobject + freetype (nixpkgs' flags: no cairo, no icu, no graphite here as OI has none from source).
  harfbuzz = mkSrcPkg {
    pname = "harfbuzz"; version = "13.2.1";
    src = { url = "https://github.com/harfbuzz/harfbuzz/releases/download/13.2.1/harfbuzz-13.2.1.tar.xz";
            sha256 = "6695da3eb7e1be0aa3092fe4d81433a33b47f4519259c759d729e3a9a55c1429"; };
    deps = [ glib freetype ];
    linkDeps = [ pcre2 libffi ] ++ ftPriv ++ giNative;
    nativeTools = [ glib ] ++ giNative;   # glib-mkenums & co. by name, as NixOS nativeBuildInputs (gdk-pixbuf says why)
    build = ''
      ${tools.charset}${giSh}
      ${m "-Dcairo=disabled -Dchafa=disabled -Dicu=disabled -Dgraphite=disabled -Dgraphite2=disabled -Dintrospection=${giFeat} -Ddocs=disabled -Dtests=disabled -Dbenchmark=disabled -Dglib=enabled -Dgobject=enabled -Dfreetype=enabled -Draster=disabled '-Dc_link_args=-lm' '-Dcpp_link_args=-lm'"}
      "$out/bin/hb-shape" test/api/fonts/OpenSans-Regular.ttf 'fi' | grep -q '^\[' || { echo "FATAL: hb-shape" >&2; exit 1; }
    '';
  };
}
