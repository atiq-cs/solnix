# desktop/fonts.nix -- the fonts the maintainer's nix-config installs (fonts.packages) that solnix lacked (dd3, 2026-11-18): data
# only, unpacked and copied as nixpkgs' installPhase does, plus terminus (built from BDF by its own Makefile). A new file, so no
# served drv moves. Store tools only, as ./data.nix (hostfixTools = the seed GNU tar/gzip/xz/make + coreutils/findutils/patch/bash,
# then the world): zip through the store python3's zipfile, as ./cosmic-data.nix. Versions: the x86 queue's targets (iosevka-bin
# 34.9.0 and noto-fonts 2026.10.01 are newer than nixpkgs 26.11's 34.3.0 and 2026.07.01); sources pinned by sha256, equal to
# nixpkgs' flat hash where it fetches the same file. Each build checks its file count, so a changed archive layout fails it.
{ tools, world, python3, bdftopcf, mkfontscale }:
let
  fetchurl = import <nix/fetchurl.nix>;
  # data <name> <src> <script>: unpack $src into the build dir, run script, out = $out. extraPath: more store bin dirs on PATH.
  data = { name, src, script, extraPath ? "" }: derivation {
    inherit name src tools world python3; inherit (builtins.parseDrvName name) version; pname = (builtins.parseDrvName name).name; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    args = [ "-c" ''
      set -eu; export PATH="$tools/bin:$world/bin:$world/usr/bin${extraPath}"; /usr/bin/bash ${../path-gate.sh}; mkdir w; cd w
      case "$src" in *.zip) "$python3/bin/python3" -m zipfile -e "$src" . ;; *.tar.xz) xz -dc "$src" | tar xf - ;;
        *) gzip -dc "$src" | tar xf - ;; esac
      ${script}
      n=$(find "$out" -type f | wc -l); [ "$n" -gt 0 ] || { echo "FATAL: ${name}: empty" >&2; exit 1; }
      echo "${name}: $n files" >&2
    '' ];
  };
  # count <dir under $out> <ext> <n>: the build fails unless exactly n files with that extension landed there.
  count = dir: ext: n: ''
    c=$(find "$out/${dir}" -type f -name '*.${ext}' | wc -l)
    [ "$c" -eq ${toString n} ] || { echo "FATAL: $out/${dir}: $c .${ext} files, want ${toString n}" >&2; exit 1; }
  '';
  # nixpkgs' nerd-fonts (data/fonts/nerd-fonts, release v3.4.0): <Folder>.tar.xz's fonts into share/fonts/{opentype,truetype}/
  # NerdFonts/<patchedName>. version = the release + "+" the base font's version (none for symbols-only, whose is "latest").
  nerdFont = { pname, folder, dir, fontVersion ? null, sha256, ttf }: data {
    name = "nerd-fonts-${pname}-3.4.0${if fontVersion == null then "" else "+" + fontVersion}";
    src = fetchurl { url = "https://github.com/ryanoasis/nerd-fonts/releases/download/v3.4.0/${folder}.tar.xz"; inherit sha256; };
    script = ''
      d="$out/share/fonts/truetype/NerdFonts/${dir}"; mkdir -p "$d"; install -m0444 -t "$d" *.ttf
      [ -z "$(find . -name '*.otf')" ] || { echo "FATAL: ${folder}: OTFs, which this recipe does not install" >&2; exit 1; }
      ${count "share/fonts/truetype/NerdFonts/${dir}" "ttf" ttf}
    '';
  };
in rec {
  # The four Nerd Font families nix-config's fonts.packages names (FiraCode, SauceCodePro, UbuntuMono, Symbols), not all 70.
  nerd-fonts-fira-code = nerdFont { pname = "fira-code"; folder = "FiraCode"; dir = "FiraCode"; fontVersion = "6.2"; ttf = 18;
    sha256 = "d83fb093e0e05a531cd6f19886a6ceb884a4fa5ea3b53cf099fc1f30c5b3e47d"; };
  nerd-fonts-sauce-code-pro = nerdFont { pname = "sauce-code-pro"; folder = "SourceCodePro"; dir = "SauceCodePro";
    fontVersion = "2.042"; ttf = 42; sha256 = "d52d97b66c4c5d6d9d99c88df55148faf39738f244485026f22f8e47407744f4"; };
  nerd-fonts-ubuntu-mono = nerdFont { pname = "ubuntu-mono"; folder = "UbuntuMono"; dir = "UbuntuMono"; fontVersion = "0.80";
    ttf = 12; sha256 = "a13cf890ef10517c59e812ced167245f2db47d37d2b03c9fb43ddef023a3e776"; };
  nerd-fonts-symbols-only = nerdFont { pname = "symbols-only"; folder = "NerdFontsSymbolsOnly"; dir = "Symbols"; ttf = 2;
    sha256 = "7f8c090da3b0eaa7108646bf34cbbb6ed13d5358a72460522108b06c7ecd716a"; };

  # FiraGO (nixpkgs fira-go: installFonts over the whole zip). The zip's __MACOSX/._* AppleDouble files end in .otf/.ttf too, and
  # nixpkgs installs them beside the fonts; they are not fonts, so only the Fonts/ tree is taken. Its woff/woff2 (nixpkgs' webfont
  # output) are left out, as fira-sans does.
  fira-go = data {
    name = "fira-go-1.001";
    src = fetchurl { url = "https://carrois.com/downloads/FiraGO/Download_Folder_FiraGO_1001.zip";
      sha256 = "d3866120498c496931265a7b199dc0a54f44330170dde1178bb982fffcc6bb52"; };
    script = ''
      F=Download_Folder_FiraGO_1001/Fonts
      mkdir -p "$out/share/fonts/opentype" "$out/share/fonts/truetype"
      install -m0444 -t "$out/share/fonts/opentype" $F/FiraGO_OTF_1001/*/*.otf
      install -m0444 -t "$out/share/fonts/truetype" $F/FiraGO_TTF_1001/*/*.ttf
      ${count "share/fonts/opentype" "otf" 30}${count "share/fonts/truetype" "ttf" 30}
    '';
  };

  # Source Serif 4 (nixpkgs source-serif): OTF -> opentype, TTF -> truetype, VAR/*.otf -> variable.
  source-serif = data {
    name = "source-serif-4.005";
    src = fetchurl { url = "https://github.com/adobe-fonts/source-serif/archive/refs/tags/4.005R.zip";
      sha256 = "abdae4c2e880b920026d22eb3590fecc8554fc1b30a0b4263c36dc01ef3e31b4"; };
    script = ''
      cd source-serif-4.005R; mkdir -p "$out/share/fonts/opentype" "$out/share/fonts/truetype" "$out/share/fonts/variable"
      install -m0444 -t "$out/share/fonts/opentype" OTF/*.otf; install -m0444 -t "$out/share/fonts/truetype" TTF/*.ttf
      install -m0444 -t "$out/share/fonts/variable" VAR/*.otf
      ${count "share/fonts/opentype" "otf" 60}${count "share/fonts/truetype" "ttf" 60}${count "share/fonts/variable" "otf" 2}
    '';
  };

  # Work Sans (nixpkgs work-sans): the variable and static TTFs, into share/fonts/opentype as nixpkgs puts them.
  work-sans = data {
    name = "work-sans-2.010";
    src = fetchurl { url = "https://github.com/weiweihuanghuang/Work-Sans/archive/refs/tags/v2.010.zip";
      sha256 = "44e05ffb17d97205ec85feb82edcb2f6f99ef0874074096cec0d64f1b5af1973"; };
    script = ''
      cd Work-Sans-2.010; mkdir -p "$out/share/fonts/opentype"
      install -m0444 -t "$out/share/fonts/opentype" fonts/variable/*.ttf fonts/static/TTF/*.ttf
      ${count "share/fonts/opentype" "ttf" 20}
    '';
  };

  # Ubuntu Classic 0.83 (nixpkgs ubuntu-classic: launchpad's git import/0.83-6ubuntu2, whose 14 TTFs are byte-identical to this
  # upstream zip's; measured on a workstation). The zip's __MACOSX copies are skipped.
  ubuntu-classic = data {
    name = "ubuntu-classic-0.83-6ubuntu2";
    src = fetchurl { url = "https://assets.ubuntu.com/v1/0cef8205-ubuntu-font-family-0.83.zip";
      sha256 = "61a2b342526fd552f19fef438bb9211a8212de19ad96e32a1209c039f1d68ecf"; };
    script = ''
      d="$out/share/fonts/truetype/ubuntu"; mkdir -p "$d"; install -m0444 -t "$d" ubuntu-font-family-0.83/*.ttf
      ${count "share/fonts/truetype/ubuntu" "ttf" 14}
    '';
  };

  # Font Awesome 7 (nixpkgs font-awesome = font-awesome_7): the three OTFs.
  font-awesome = data {
    name = "font-awesome-7.2.0";
    src = fetchurl { name = "Font-Awesome-7.2.0.tar.gz"; url = "https://codeload.github.com/FortAwesome/Font-Awesome/tar.gz/refs/tags/7.2.0";
      sha256 = "8f433b74d3d4bbba2a6374a0a0ddf53be8e127809341e4c2578719229b43903a"; };
    script = ''
      mkdir -p "$out/share/fonts/opentype"; install -m0444 -t "$out/share/fonts/opentype" Font-Awesome-7.2.0/otfs/*.otf
      ${count "share/fonts/opentype" "otf" 3}
    '';
  };

  # Iosevka, the release's TTC package (nixpkgs iosevka-bin, default variant). The name is the attr's (nixpkgs: Iosevka-bin), so the
  # builder's drv_for finds it by the queue's pname.
  iosevka-bin = data {
    name = "iosevka-bin-34.9.0";
    src = fetchurl { url = "https://github.com/be5invis/Iosevka/releases/download/v34.9.0/PkgTTC-Iosevka-34.9.0.zip";
      sha256 = "31013220cfa0cc275a986a514d89785ef698f1a9f410465d5699d2d8eac70d7a"; };
    script = ''
      mkdir -p "$out/share/fonts/truetype"; install -m0444 -t "$out/share/fonts/truetype" *.ttc
      ${count "share/fonts/truetype" "ttc" 9}
    '';
  };

  # All of Noto (nixpkgs noto-fonts): per family the unhinted variable TTFs, else the OTFs, else the TTFs, into share/fonts/noto,
  # then the "[axes]" part of each name dropped (nixpkgs' rename 's/\[.*\]//'). nixpkgs' second output, megamerge (experimental
  # merged fonts), is not built. The source is the release tag's GitHub archive (1.1 GB), flat-hashed.
  noto-fonts = data {
    name = "noto-fonts-2026.10.01";
    src = fetchurl { name = "notofonts.github.io-noto-monthly-release-2026.10.01.tar.gz";
      url = "https://codeload.github.com/notofonts/notofonts.github.io/tar.gz/refs/tags/noto-monthly-release-2026.10.01";
      sha256 = "65493b5967fd11372c1566e87f38a05c8c80a0e7f1fee4644fcaad23731a7b8e"; };
    script = ''
      cd */; o="$out/share/fonts/noto"; mkdir -p "$o"
      for f in fonts/*/; do
        if [ -d "''${f}unhinted/variable-ttf" ]; then install -m0444 -t "$o" "''${f}"unhinted/variable-ttf/*.ttf
        elif [ -d "''${f}unhinted/otf" ]; then install -m0444 -t "$o" "''${f}"unhinted/otf/*.otf
        else install -m0444 -t "$o" "''${f}"unhinted/ttf/*.ttf; fi
      done
      shopt -s nullglob
      for f in "$o"/*\[*\]*; do b=''${f##*/}; mv -n "$f" "$o/''${b%%\[*}''${b##*]}"; done
      [ "$(ls "$o" | wc -l)" -eq 229 ] && [ -z "$(ls "$o" | grep -F '[')" ] || { echo "FATAL: noto-fonts: want 229 fonts, no [axes] names" >&2; exit 1; }
    '';
  };

  # GNU Unifont (nixpkgs unifont, one of NixOS's fonts.enableDefaultPackages): the release's OpenType and PCF files, as
  # nixpkgs installs them. Not built: nixpkgs' unifont.otb (fonttosfnt from the PCF) and the BDF, which only an X core-font
  # server reads; fontconfig takes the OTF and the PCF. Its own derivation, as the two files are not an archive for ./data.
  unifont = derivation {
    name = "unifont-17.0.04"; pname = "unifont"; version = "17.0.04"; system = "x86_64-solaris"; builder = "/usr/bin/bash";
    inherit tools;
    otf = fetchurl { url = "https://ftp.gnu.org/gnu/unifont/unifont-17.0.04/unifont-17.0.04.otf";
      sha256 = "d1f664a9753b9c6b7ff357128749e32b5d3eee90c7c03618363fabd43a39b5b7"; };
    pcf = fetchurl { url = "https://ftp.gnu.org/gnu/unifont/unifont-17.0.04/unifont-17.0.04.pcf.gz";
      sha256 = "db584d40c82519d7cfaf1f1558fde5313fbf1ae81aeeea0a6e6ef632a5e3c496"; };
    args = [ "-c" ''
      set -eu; export PATH="$tools/bin"; /usr/bin/bash ${../path-gate.sh}
      install -m0444 -D "$pcf" "$out/share/fonts/unifont.pcf.gz"
      install -m0444 -D "$otf" "$out/share/fonts/opentype/unifont.otf"
    '' ];
  };

  # Terminus (nixpkgs terminus_font): its Makefile builds the PSF console fonts, PCF and OTB from the BDFs (python3, bdftopcf),
  # then fonts.scale/fonts.dir. As nixpkgs: its SOURCE_DATE_EPOCH patch for the OTB timestamps, gzip -n, no fc-cache. mkfontdir is
  # a #!/bin/sh wrapper around `mkfontscale -b -s -l`, so the Makefile calls that directly, and configure runs under the store bash
  # (no host shell); make runs recipes with the store bash too. The PSF fonts are Linux console fonts; the illumos console's
  # Terminus is the loader's /boot/fonts/*.fnt.
  terminus_font = data {
    name = "terminus-font-4.49.1";
    src = fetchurl { url = "https://downloads.sourceforge.net/project/terminus-font/terminus-font-4.49/terminus-font-4.49.1.tar.gz";
      sha256 = "d961c1b781627bf417f9b340693d64fc219e0113ad3a3af1a3424c7aa373ef79"; };
    extraPath = ":${python3}/bin:${bdftopcf}/bin:${mkfontscale}/bin";
    script = ''
      cd terminus-font-4.49.1
      patch -p1 < ${fetchurl { url = "https://raw.githubusercontent.com/NixOS/nixpkgs/7f81d69cbd67048635c5d30cd2649e4d018976bc/pkgs/by-name/te/terminus_font/SOURCE_DATE_EPOCH-for-otb.patch";
        sha256 = "eef67b797e506f9067ff44de568ef23bf1cabec1b0c7880d27a8e48cf1034341"; }}
      sed -i -e 's/fc-cache/#fc-cache/g' -e 's/gzip/gzip -n/g' -e 's/^\tmkfontdir /\tmkfontscale -b -s -l /' Makefile
      export SOURCE_DATE_EPOCH=315532800
      # nix.conf cores = 0 (solnix's default) sets NIX_BUILD_CORES=0, and make rejects -j0: the CPU count then, as mk-src-pkg does
      [ "''${NIX_BUILD_CORES:-0}" -gt 0 ] 2>/dev/null || NIX_BUILD_CORES=$(nproc)
      bash ./configure --prefix="$out"
      make SHELL="$tools/bin/bash" -j''${NIX_BUILD_CORES:-4}
      make SHELL="$tools/bin/bash" install install-otb fontdir
      ${count "share/consolefonts" "psf.gz" 238}${count "share/fonts/terminus" "pcf.gz" 18}${count "share/fonts/terminus" "otb" 18}
      [ "$(head -1 "$out/share/fonts/terminus/fonts.dir")" -gt 0 ] || { echo "FATAL: terminus: empty fonts.dir" >&2; exit 1; }
    '';
  };
}
