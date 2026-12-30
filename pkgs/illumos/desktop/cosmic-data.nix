# desktop/cosmic-data.nix -- the fonts and icon themes COSMIC defaults to (moved here from graphics/cosmic-data.nix, which
# graphics/cosmic.nix's fixups = ./. hashes into every COSMIC app), built with STORE tools only, so a solnix host (no /usr/gnu,
# no unzip, no GNU install, illumos tar that execs the absent /usr/bin/gzcat) rebuilds them bit for bit (NixOS: fetchurl +
# stdenv's store tools). The scripts are graphics/cosmic-data.nix's. Unpack: GNU tar from the seed tools (auto-decompresses
# through the seed gzip/xz), zip through the store python3's zipfile (NixOS uses store unzip; no from-source unzip here yet).
{ fetchurl, src, tools, world, python3 }:
let
  # data <name> <src> <script>: unpack $src into the build dir, run script, out = $out.
  data = name: s: script: derivation {
    inherit name tools world python3; inherit (builtins.parseDrvName name) version; pname = (builtins.parseDrvName name).name; system = "x86_64-solaris"; builder = "/usr/bin/bash"; src = s;
    args = [ "-c" ''
      set -eu; export PATH="$tools/bin:$world/bin:$world/usr/bin"; mkdir w; cd w
      case "$src" in *.zip) "$python3/bin/python3" -m zipfile -e "$src" . ;; *) tar xf "$src" ;; esac
      ${script}
      n=$(find "$out" -type f | wc -l); [ "$n" -gt 0 ] || { echo "FATAL: $name: empty" >&2; exit 1; }
      echo "$name: $n files" >&2
    '' ];
  };
  fonts = dir: ''mkdir -p "$out/share/fonts/${dir}"; install -m0444 -t "$out/share/fonts/${dir}" '';
in rec {
  # the Debian orig tarball from snapshot.debian.org (content-addressed by its sha1, 209f55de...): salsa's generated archive of the
  # same tag no longer serves the pinned bytes (truncated gzip, a different size per try; recipes3 2026-11-08). Its 13 OpenSans-*.ttf
  # are byte-identical to the old pin's.
  open-sans = data "open-sans-1.11" (fetchurl {
    url = "https://snapshot.debian.org/file/209f55dec9c1ddd88694cf1029a072f250a2cbe0";
    name = "fonts-open-sans_1.11.orig.tar.xz";
    sha256 = "cca86565f4869c1896d461d4fb38463601b5e799dac00336b74769037182f677"; })
    "${fonts "truetype"} */OpenSans-*.ttf";
  # noto-fonts: the Latin/Greek/Cyrillic Sans + Sans Mono families (NixOS ships all of Noto;
  # these two are what COSMIC names). Unhinted TTF, as nixpkgs picks.
  noto-sans = data "noto-sans-2.015" (fetchurl {
    url = "https://github.com/notofonts/latin-greek-cyrillic/releases/download/NotoSans-v2.015/NotoSans-v2.015.zip";
    sha256 = "0c34df072a3fa7efbb7cbf34950e1f971a4447cffe365d3a359e2d4089b958f5"; })
    "${fonts "noto"} NotoSans/unhinted/ttf/*.ttf";
  noto-sans-mono = data "noto-sans-mono-2.014" (fetchurl {
    url = "https://github.com/notofonts/latin-greek-cyrillic/releases/download/NotoSansMono-v2.014/NotoSansMono-v2.014.zip";
    sha256 = "090cf6c5e03f337a755630ca888b1fef463e64ae7b33ee134e9309c05f978732"; })
    "${fonts "noto"} NotoSansMono/unhinted/ttf/*.ttf";
  fira-mono = data "fira-mono-3.2" (fetchurl {
    url = "https://carrois.com/downloads/Fira/Fira_Mono_3_2.zip";
    sha256 = "77b83feda1f1c5b8e8da07498aff6fa0f9d2d16bbfa2095dd7e7696c887c6128"; })
    "${fonts "opentype"} Fira_Mono_3_2/Fonts/FiraMono_OTF_32/*.otf";
  # fira-sans: the OTFs of all three widths (nixpkgs' installFonts also adds the TTFs and a webfont output); pkgs.fira
  # (default.nix) joins it with fira-mono, as nixpkgs' symlinkJoin does. The count catches two widths sharing a file name.
  fira-sans = data "fira-sans-4.301" (fetchurl {
    url = "https://carrois.com/downloads/Fira/Download_Folder_FiraSans_4301.zip";
    sha256 = "ff966173d53fc55cca9661fbdedb08a91a2f3984d5415b51cfb31c2bc4c18f19"; }) ''
      ${fonts "opentype"} Download_Folder_FiraSans_4301/Fonts/Fira_Sans_OTF_4301/*/*/*.otf
      [ "$(ls "$out/share/fonts/opentype" | wc -l)" -eq 92 ] || { echo "FATAL: fira-sans: want 92 OTFs" >&2; exit 1; }
    '';
  # TeX Gyre (nixpkgs gyre-fonts, in NixOS's fonts.enableDefaultPackages): metric substitutes for the PostScript base fonts.
  gyre-fonts = data "gyre-fonts-2.501" (fetchurl {
    url = "https://www.gust.org.pl/projects/e-foundry/tex-gyre/whole/tg2_501otf.zip";
    sha256 = "d7f8be5317bec4e644cf16c5abf876abeeb83c43dbec0ccb4eee4516b73b1bbe"; })
    "${fonts "opentype"} tg2_501otf/*.otf";
  # Noto CJK (NixOS's fonts.enableDefaultPackages): nixpkgs installs the tag's {Sans,Serif}/Variable/OTC/*.otf.ttc; the
  # release's OTF-VF zip carries the same files under Variable/OTC (one 225-260 MB zip instead of a sparse git checkout).
  noto-fonts-cjk-sans = data "noto-fonts-cjk-sans-2.004" (fetchurl {
    url = "https://github.com/notofonts/noto-cjk/releases/download/Sans2.004/01_NotoSansCJK-OTF-VF.zip";
    sha256 = "d5e33aebad9f8a0c0896a4a29199ef85ca966134db164426c74e83e6f13c43cd"; })
    "${fonts "opentype/noto-cjk"} Variable/OTC/*.otf.ttc";
  noto-fonts-cjk-serif = data "noto-fonts-cjk-serif-2.003" (fetchurl {
    url = "https://github.com/notofonts/noto-cjk/releases/download/Serif2.003/02_NotoSerifCJK-OTF-VF.zip";
    sha256 = "7898cfb54156cc0d8a2f2c00d5645c573ff367d03d29085bb495966d99d2529e"; })
    "${fonts "opentype/noto-cjk"} Variable/OTC/*.otf.ttc";

  # GNU FreeFont (nixpkgs freefont_ttf: the same zip, and in NixOS's fonts.enableDefaultPackages). cosmic-text (COSMIC
  # Terminal) draws braille (U+2800-28FF, btm's and htop's graphs) in FreeMono only. No other monospace font here has those
  # glyphs, so it fell back to the proportional DejaVu Sans (0.732 em against 0.600), which misaligned every graph row
  # (the X1E5, BE solnix-51).
  freefont-ttf = data "freefont-ttf-20120503" (fetchurl {
    url = "https://ftp.gnu.org/gnu/freefont/freefont-ttf-20120503.zip";
    sha256 = "7c85baf1bf82a1a1845d1322112bc6ca982221b484e3b3925022e25b5cae89af"; }) ''
      ${fonts "truetype"} */*.ttf
      [ "$(ls "$out/share/fonts/truetype" | wc -l)" -eq 12 ] && [ -f "$out/share/fonts/truetype/FreeMono.ttf" ] \
        || { echo "FATAL: freefont: want 12 TTFs, FreeMono.ttf among them" >&2; exit 1; }
    '';

  hicolor-icon-theme = data "hicolor-icon-theme-0.18" (fetchurl {
    url = "https://icon-theme.freedesktop.org/releases/hicolor-icon-theme-0.18.tar.xz";
    sha256 = "db0e50a80aa3bf64bb45cbca5cf9f75efd9348cf2ac690b907435238c3cf81d7"; })
    ''install -Dm0644 */index.theme "$out/share/icons/hicolor/index.theme"'';
  pop-icon-theme = data "pop-icon-theme-3.5.0" (fetchurl {
    name = "pop-icon-theme-3.5.0.tar.gz"; url = "https://codeload.github.com/pop-os/icon-theme/tar.gz/refs/tags/v3.5.0";
    sha256 = "917f5e300e927fe2557355717793f3284aee869a6ae0b81cd31507f20090d796"; })
    ''mkdir -p "$out/share/icons"; cp -R */Pop "$out/share/icons/"'';
  # cosmic-icons (epoch-1.5.0): the COSMIC theme; its index.theme Inherits=Pop,hicolor.
  cosmic-icons = data "cosmic-icons-1.5.0" (src "cosmic-icons" "e6caffc4c93f5afdaae3fbda4f3cc14363d3539cda1b0c5f478d32a8bb141c4c") ''
    cd */; d="$out/share/icons/Cosmic"; mkdir -p "$d"
    cp -R freedesktop/scalable "$d/"; cp -R extra/scalable/. "$d/scalable/"; install -m0644 index.theme "$d/index.theme"
  '';
}
