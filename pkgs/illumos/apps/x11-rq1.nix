# apps/x11-rq1.nix -- X11 utilities the build queue has user-request jobs for (lane recipes1, 2026-12-05), as ./x11.nix's xhost:
# each attr's drv pname and version are the x86 queue job's (pname, target). A new file, so no served drv moves. Sources pinned
# by sha256; where nixpkgs fetches a git tag instead of the release tarball, the comment says so.
{ base, world, cli, mkSrcPkg, hostTools, pkgconf, chk, xvfb, ... }:
let
  inherit (base) xorgproto;
  inherit (cli) libx11 libxkbfile libxcb libxau libxdmcp;
  xorg = path: sha256: { url = "https://xorg.freedesktop.org/releases/individual/${path}"; inherit sha256; };
  # X.Org's XORG_MANPAGE_SECTIONS reads the build host (cli/c-recipes4.nix's manSections says why): pin the traditional answer
  manSections = "ac_cv_file__usr_share_man_man7_attributes_7=yes";
  # ./x11.nix's xvfbStart/xvfbStop, verbatim (they live in its let; copied so that file and its drvs stay as they are)
  xvfbStart = xvfb: ''
    mkdir -p "$W/xdg" && chmod 700 "$W/xdg"
    exec 9> "$W/xvfb.fd"
    XDG_RUNTIME_DIR="$W/xdg" ${xvfb}/bin/Xvfb -nolisten unix -listen tcp -displayfd 9 -screen 0 640x480x24 -noreset \
      > "$W/xvfb.log" 2>&1 &
    # (mk-src-pkg's EXIT trap removes $W; this one first stops the server, and keeps the build's exit status)
    echo $! > "$W/xvfb.pid"; trap '_rc=$?; kill $(cat "$W/xvfb.pid") 2>/dev/null || true; cd /; rm -rf "$W"; exit $_rc' EXIT
    exec 9>&-
    for _i in $(seq 1 100); do [ -s "$W/xvfb.fd" ] && break; sleep 0.2; done
    _d=$(tr -d '\n' < "$W/xvfb.fd"); case "$_d" in ""|*[!0-9]*) echo "FATAL: Xvfb did not start" >&2; cat "$W/xvfb.log" >&2; exit 1;; esac
    export DISPLAY=127.0.0.1:$_d
  '';
  xvfbStop = ''kill $(cat "$W/xvfb.pid") 2>/dev/null || true; wait $(cat "$W/xvfb.pid") 2>/dev/null || true; unset DISPLAY'';
in {
  # xwd (MIT): dumps an X window (or the root) to an XWD image file, with XKB (libxkbfile), as nixpkgs. The release tarball, not
  # nixpkgs' GitLab tag archive (that needs autoreconf; same sources). Check: under Xvfb, `xwd -root` writes a dump whose header
  # names the 640x480 depth-24 screen (XWDFileHeader: header_size, file_version 7, format 2 = ZPixmap, depth 24, width, height).
  xwd = mkSrcPkg {
    pname = "xwd"; version = "1.0.10";
    src = xorg "app/xwd-1.0.10.tar.xz" "4909eacc26c4cd5a9afcd1468aec26e7c646544639031bdad4f71173aa82f3c3";
    deps = [ world libx11 libxkbfile ]; linkDeps = [ xorgproto libxcb libxau libxdmcp ];
    nativeTools = [ pkgconf ] ++ hostTools;
    build = ''
      ./configure --prefix="$out" ${manSections}
      gmake -j8; gmake install
      ${xvfbStart xvfb}
      "$out/bin/xwd" -root -silent -out "$W/r.xwd"
      ${xvfbStop}
      ${chk ''od -An -tu1 -j4 -N24 "$W/r.xwd" | tr -s ' \n' ' ' '' "^ 0 0 0 7 0 0 0 2 0 0 0 24 0 0 2 128 0 0 1 224 0 0 0 0 $"}
    '';
  };
}
