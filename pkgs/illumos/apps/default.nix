# apps/ -- the desktop applications the maintainer's nix-config installs and solnix lacked (dd2, 2026-11-18): Xwayland and the
# X11/Wayland utilities first (./x11.nix). A new dir, so no served drv moves: graphics/ is every COSMIC app's fixups input
# (cosmic.nix fixups = ./.), and cli/ and desktop/gtk/ are other lanes' files. x86 only. Store-only builds (mk-src-pkg
# nativeTools), each with an in-build check that runs the program; the X clients run against the Xvfb built here, over TCP on
# 127.0.0.1, so no check binds a socket in the build host's /tmp/.X11-unix.
{ base, world, graphics, cli, gtk, inputStack }:
let
  inherit (base) mkSrcPkg hostTools pkgconf;
  # fail the build unless <cmd> prints <regex> (cli/default.nix's chk)
  chk = cmd: re: ''
    ( ${cmd} ) > "$W/chk.out" 2>&1 || true
    grep -Eq '${re}' "$W/chk.out" || { echo "FATAL: in-build check failed (want /${re}/), got:" >&2; head -5 "$W/chk.out" >&2; exit 1; }
    echo "CHECK-OK: $(head -1 "$W/chk.out")" >&2
  '';
  # fail unless <file> holds exactly <n> lines with <fixed string> (an anchor for a sed edit)
  anchor = file: n: s: ''[ "$(grep -cF -- '${s}' ${file})" = ${toString n} ] || { echo 'FATAL: anchor ${file}: ${s}' >&2; exit 1; }'';
  # a C test program against the just-installed library: <src> <link flags>
  tprog = src: libs: ''
    cat > "$W/t.c" <<'TPROG'
${src}
TPROG
    "$CC" -I"$out/include" "$W/t.c" -L"$out/lib/amd64" ${libs} -Wl,-R,"$out/lib/amd64" -o "$W/t"
  '';
  # NixOS's autoreconfHook (cli/default.nix's autoreconf): `autoreconf -fi` on the store autotools, ACLOCAL_PATH from every PATH
  # entry's and dep's share/aclocal, so no host /usr/share/aclocal is read
  autoreconfTools = with cli; [ autoconf automake libtool gnum4 perl ];
  autoreconf = ''
    _acl=""
    for _d in $(echo "$PATH" | tr ':' ' ') $depsArg $linkDepsArg; do _d=''${_d%/bin}; _d=''${_d%/sbin}
      if [ -d "$_d/share/aclocal" ]; then _acl="$_acl:$_d/share/aclocal"; fi
    done
    ACLOCAL_PATH="''${_acl#:}" LIBTOOLIZE="$BASH ${cli.libtool}/bin/libtoolize" autoreconf -fi >&2
  '';
  mesonTools = [ gtk.meson_1_10 graphics.samurai cli.python3 pkgconf gtk.gtkTools ] ++ hostTools;
  mesonBuild = flags: ''
    export PYTHONDONTWRITEBYTECODE=1
    meson setup _b --prefix="$out" --libdir=lib/amd64 --buildtype=release --wrap-mode=nodownload -Db_ndebug=true ${flags}
    samu -C _b -j''${NIX_BUILD_CORES:-8}
    samu -C _b install
  '';
  # GObject introspection (wave11): g-ir-scanner on the build PATH and the deps' GIRs on XDG_DATA_DIRS (desktop/gtk/base.nix giEnv)
  giNative = [ gtk.gobject-introspection ];
  giSh = "\n" + ''export XDG_DATA_DIRS="$(for d in $depsArg $linkDepsArg; do printf '%s/share:' "$d"; done)"'';
  h = { inherit base world graphics cli gtk inputStack mkSrcPkg hostTools pkgconf chk anchor tprog autoreconfTools autoreconf mesonTools mesonBuild
    giNative giSh; };
in
let x11 = import ./x11.nix h; in
x11 // import ./gtk3.nix h // import ./gtk4.nix h // import ./weston.nix h
  // import ./x11-rq1.nix (h // { inherit (x11) xvfb; })   # rq1: X utilities the queue has user-request jobs for (a new file)
