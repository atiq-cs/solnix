# fonts -- fonts.packages, fonts.enableDefaultPackages and fonts.fontconfig, NixOS's option names
# (nixos/modules/config/fonts/{packages,fontconfig}.nix), made the way NixOS makes them: fontconfig's own conf.d set
# (hinting, metric aliases such as Arial -> Liberation Sans, the latin/nonlatin fallback lists), a
# 10-nixos-rendering.conf, the fonts.fontconfig.defaultFonts aliases in 52-nixos-default-fonts.conf, and a font
# cache made at build time (NixOS's makeFontsCache) so no program scans every font at start.
#
# How this departs from NixOS, and why:
#   * fonts.fontconfig.enable defaults to fonts.packages != [ ] (NixOS: true). A headless system then gains
#     nothing: fontconfig and its libraries would not fit in the installer's ramdisk, and nothing there reads fonts.
#   * /etc/fonts/fonts.conf is a generated file that includes the conf tree in the store (NixOS links all of
#     /etc/fonts to it): solnix's /etc carrier (environment.generatedEtc) holds files, not links.
#   * Options NixOS has that nothing here needs yet are not declared (localConf, includeUserConf, allowBitmaps,
#     allowType1, useEmbeddedBitmaps, cache32Bit, confPackages, fontDir). Their NixOS defaults are what this writes.
{ config, lib, pkgs, ... }:
let
  cfg = config.fonts;
  fc = cfg.fontconfig;
  inherit (lib) mkOption mkIf types concatMapStrings optionalString;
  s = pkgs.solnix;
  fontconfig = s.fontconfig;
  fcBool = x: "<bool>${lib.boolToString x}</bool>";
  header = ''
    <?xml version='1.0'?>
    <!DOCTYPE fontconfig SYSTEM 'urn:fontconfig:fonts.dtd'>
  '';

  # The cache of every font in fonts.packages (nixpkgs' make-fonts-cache.nix): fc-cache writes it into $out, and
  # 00-nixos-cache.conf names it as a cachedir, so a program finds every font already scanned. It includes
  # fontconfig's conf.d by store path, not fontconfig's fonts.conf as nixpkgs does: that one's relative conf.d
  # include resolves against /etc/fonts, which here is the build host's (no sandbox), and it adds its own default
  # font dir and ~/.fonts.
  fontDirs = concatMapStrings (f: "  <dir>${f}</dir>\n") cfg.packages;
  cache = pkgs.runCommand "fc-cache" { } ''
    export FONTCONFIG_FILE=$PWD/fonts.conf
    {
      printf '%s' ${lib.escapeShellArg header}
      echo '<fontconfig>'
      echo '  <include>${fontconfig}/etc/fonts/conf.d</include>'
      echo "  <cachedir>$out</cachedir>"
      printf '%s' ${lib.escapeShellArg fontDirs}
      echo '</fontconfig>'
    } > fonts.conf
    mkdir -p $out
    ${fontconfig}/bin/fc-cache -s
    rm -f $out/CACHEDIR.TAG
    [ -n "$(ls $out)" ] || { echo "FATAL: fc-cache wrote no cache" >&2; exit 1; }
  '';
  # NB: fontconfig writes a new cache to the FIRST writable <cachedir> (fccache.c FcDirCacheWrite), and root can write
  # the store here (no read-only store mount on illumos, unlike NixOS), so a root fc-match for a font dir the cache
  # lacks rewrote the cache store path (measured: verify-path "was modified"). The writable dirs go first; fontconfig
  # still reads every listed cachedir, so the build-time cache is found.
  cacheConf = pkgs.writeText "fc-00-nixos-cache.conf" ''
    ${header}<fontconfig>
    ${fontDirs}  <cachedir prefix="xdg">fontconfig</cachedir>
      <cachedir>/var/cache/fontconfig</cachedir>
      <cachedir>${cache}</cachedir>
    </fontconfig>
  '';
  renderConf = pkgs.writeText "fc-10-nixos-rendering.conf" ''
    ${header}<fontconfig>
      <match target="pattern">
        <edit mode="append" name="hinting">${fcBool fc.hinting.enable}</edit>
        <edit mode="append" name="autohint">${fcBool fc.hinting.autohint}</edit>
      </match>
    </fontconfig>
  '';
  alias = name: fonts: optionalString (fonts != [ ]) ''
      <alias binding="same">
        <family>${name}</family>
        <prefer>
    ${concatMapStrings (f: "      <family>${f}</family>\n") fonts}    </prefer>
      </alias>
  '';
  defaultFontsConf = pkgs.writeText "fc-52-nixos-default-fonts.conf" ''
    ${header}<fontconfig>
    ${alias "sans-serif" fc.defaultFonts.sansSerif}${alias "serif" fc.defaultFonts.serif}${alias "monospace" fc.defaultFonts.monospace}${alias "emoji" fc.defaultFonts.emoji}</fontconfig>
  '';
  # NixOS's 53-no-bitmaps.conf and 53-nixos-reject-type1.conf at its defaults (bitmaps allowed, embedded bitmaps
  # used, Type 1 rejected).
  bitmapsConf = pkgs.writeText "fc-53-no-bitmaps.conf" ''
    ${header}<fontconfig>
      <match target="font">
        <edit name="embeddedbitmap" mode="assign">${fcBool true}</edit>
      </match>
    </fontconfig>
  '';
  rejectType1 = pkgs.writeText "fc-53-nixos-reject-type1.conf" ''
    ${header}<fontconfig>
      <selectfont>
        <rejectfont>
          <pattern><patelt name="fontformat"><string>Type 1</string></patelt></pattern>
        </rejectfont>
      </selectfont>
    </fontconfig>
  '';

  # The conf tree (NixOS's confPkg): fontconfig's fonts.conf with its conf.d include made absolute, fontconfig's
  # default conf.d links with the rendering variants swapped as NixOS swaps them, then the generated files.
  swap = from: to: ''
    rm "$d/${from}"; ln -s ${fontconfig}/share/fontconfig/conf.avail/${to} "$d/"
  '';
  confTree = pkgs.runCommand "fontconfig-conf" { } ''
    d=$out/etc/fonts/conf.d; mkdir -p "$d"
    sed 's|<include ignore_missing="yes">conf.d</include>|<include ignore_missing="yes">'"$d"'</include>|' \
      ${fontconfig}/etc/fonts/fonts.conf > $out/etc/fonts/fonts.conf
    grep -qF "<include ignore_missing=\"yes\">$d</include>" $out/etc/fonts/fonts.conf \
      || { echo "FATAL: fontconfig's fonts.conf has no conf.d include to rewrite" >&2; exit 1; }
    for f in ${fontconfig}/etc/fonts/conf.d/*.conf; do
      ln -s ${fontconfig}/share/fontconfig/conf.avail/"''${f##*/}" "$d/"
    done
    [ -e "$d/30-metric-aliases.conf" ] || { echo "FATAL: fontconfig's default conf.d is missing" >&2; exit 1; }
    ${optionalString (!fc.antialias) (swap "10-yes-antialias.conf" "10-no-antialias.conf")}
    ${optionalString (fc.hinting.style != "slight") (swap "10-hinting-slight.conf" "10-hinting-${fc.hinting.style}.conf")}
    ${optionalString (fc.subpixel.rgba != "none") (swap "10-sub-pixel-none.conf" "10-sub-pixel-${fc.subpixel.rgba}.conf")}
    ${optionalString (fc.subpixel.lcdfilter != "default")
      (swap "11-lcdfilter-default.conf" "11-lcdfilter-${fc.subpixel.lcdfilter}.conf")}
    ln -s ${cacheConf} "$d/00-nixos-cache.conf"
    ln -s ${renderConf} "$d/10-nixos-rendering.conf"
    ln -s ${defaultFontsConf} "$d/52-nixos-default-fonts.conf"
    ln -s ${bitmapsConf} "$d/53-no-bitmaps.conf"
    ln -s ${rejectType1} "$d/53-nixos-reject-type1.conf"
  '';
  fontList = description: default: mkOption { type = types.listOf types.str; inherit default description; };
in
{
  options.fonts = {
    packages = mkOption {
      type = types.listOf types.path;
      default = [ ];
      example = lib.literalExpression "[ pkgs.solnix.noto-fonts pkgs.solnix.fira ]";
      description = "Font packages fontconfig finds (NixOS fonts.packages).";
    };
    enableDefaultPackages = mkOption {
      type = types.bool;
      default = false;
      description = ''
        Add NixOS's default font set (DejaVu, FreeFont, TeX Gyre, Liberation, Unifont, Noto Color Emoji) to
        fonts.packages. A graphical desktop turns it on, as NixOS's graphical-desktop.nix does.
      '';
    };
    fontconfig = {
      enable = mkOption {
        type = types.bool;
        default = cfg.packages != [ ];
        defaultText = lib.literalExpression "config.fonts.packages != [ ]";
        description = "Write /etc/fonts and install fontconfig (NixOS: on by default; here when there are fonts).";
      };
      antialias = mkOption { type = types.bool; default = true; description = "Antialias glyphs."; };
      defaultFonts = {
        sansSerif = fontList "Families sans-serif resolves to, in order." [ "DejaVu Sans" ];
        serif = fontList "Families serif resolves to, in order." [ "DejaVu Serif" ];
        monospace = fontList "Families monospace resolves to, in order." [ "DejaVu Sans Mono" "FreeMono" ];
        emoji = fontList "Families emoji resolves to, in order." [ "Noto Color Emoji" ];
      };
      hinting = {
        enable = mkOption { type = types.bool; default = true; description = "Hint glyphs."; };
        autohint = mkOption { type = types.bool; default = false; description = "Use the autohinter."; };
        style = mkOption {
          type = types.enum [ "none" "slight" "medium" "full" ];
          default = "slight";
          description = "Hint style (fontconfig's 10-hinting-<style>.conf).";
        };
      };
      subpixel = {
        rgba = mkOption {
          type = types.enum [ "rgb" "bgr" "vrgb" "vbgr" "none" ];
          default = "none";
          description = "Subpixel order (fontconfig's 10-sub-pixel-<rgba>.conf).";
        };
        lcdfilter = mkOption {
          type = types.enum [ "none" "default" "light" "legacy" ];
          default = "default";
          description = "LCD filter (fontconfig's 11-lcdfilter-<filter>.conf).";
        };
      };
    };
  };

  options.system.build.fontconfigConf = mkOption {
    type = types.package;
    internal = true;
    readOnly = true;
    default = confTree;
    description = "The fontconfig conf tree (etc/fonts/fonts.conf); its closure holds fontconfig, the cache and the fonts.";
  };

  config = lib.mkMerge [
    (mkIf cfg.enableDefaultPackages {
      fonts.packages = with s; [ dejavu-fonts freefont-ttf gyre-fonts liberation-fonts unifont noto-fonts-color-emoji ];
    })
    (mkIf fc.enable {
      environment.systemPackages = [ fontconfig ];
      environment.generatedEtc."fonts/fonts.conf" = ''
        ${header}<fontconfig>
          <include>${confTree}/etc/fonts/fonts.conf</include>
        </fontconfig>
      '';
    })
  ];
}
