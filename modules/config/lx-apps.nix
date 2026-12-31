# modules/config/lx-apps.nix -- solnix.lxApps.<name>: Linux desktop applications run in one shared lx zone and shown on the
# host's Wayland desktop as if they were native apps.
#   solnix.lxApps.text-editor = { flatpak = "org.gnome.TextEditor"; desktopEntry.name = "Text Editor (Linux)"; };
#   solnix.lxApps.foot = { command = [ "foot" ]; packages = [ "foot" ]; };
#   solnix.lxAppsZone.shareHome = [ "Documents" "Downloads" ];
#
# The zone. Every declared app runs in ONE lx zone, `lxapps` (solnix.zones.lxapps: the lx brand, Debian by default). The zone
# is the sandbox boundary; see docs/lx-apps.md for what crosses it. Into the zone go, by lofs: the host's /var/run/user (the
# session runtime dirs, so the Wayland socket, the session bus, PipeWire's and pulse's sockets, and the X11 socket dir a
# session puts there), the read-only /nix/store every solnix zone gets, and, per user, only the home subdirectories listed in
# shareHome. Nothing else of the host's file system is visible.
#
# Launching. Each app gets a desktop entry in the system profile (share/applications), so COSMIC's launcher lists it. Its
# Exec is `solnix-lx-app <name> %U`, which runs the app in the zone as the user with the same name and uid, with the
# session's XDG_RUNTIME_DIR, WAYLAND_DISPLAY, DISPLAY and DBUS_SESSION_BUS_ADDRESS. zlogin needs all privileges (zlogin.c
# priv_isfullset, even with solaris.zone.login), so solnix-lx-app runs one fixed helper through pfexec: the RBAC profile
# "solnix LX Apps" grants that helper alone euid 0 and all privileges (euid, not uid, so the real uid still names the
# caller), plus solaris.zone.manage/lxapps, which zlogin checks against the real user for a non-interactive login.
# lxAppsZone.users lists who holds the profile.
#
# NixOS: there is no NixOS counterpart (NixOS runs Linux apps natively); the shape follows containers.<name> (zones.nix)
# for the zone and xdg.desktopEntries-style entries for the launcher.
{ config, lib, pkgs, ... }:

let
  cfg = config.solnix.lxApps;
  zcfg = config.solnix.lxAppsZone;
  t = lib.types;
  on = cfg != { };
  zoneName = "lxapps";

  appOpts = { name, ... }: {
    options = {
      command = lib.mkOption { type = t.listOf t.str; default = [ ];
        example = [ "gnome-text-editor" ];
        description = "The program and its arguments, run in the zone (resolved on the zone's PATH). Empty: `flatpak` must be set."; };
      flatpak = lib.mkOption { type = t.nullOr t.str; default = null; example = "org.gnome.TextEditor";
        description = ''
          A Flathub application id, run WITHOUT bubblewrap (the lx brand has no user or mount namespaces):
          solnix-lx-app lays out the runtime at /usr and the app at /app and chroots, so the zone is the app's
          sandbox and the Flatpak permission model ([Context] in its metadata) is not enforced.

          Install today is blocked on the lx kernel: `flatpak install` stops at libglnx's STATX_MNT_ID check, which lx
          statx never reports (docs/lx-apps.md, frozen until the next kernel wave). So first launch cannot self-install
          a flatpak app on lx yet; the flatpak must already be present in the zone (installed from a non-lx
          environment). Until then a declared flatpak app shows a launcher entry but will not start; the app's web
          version is the working path meanwhile. A `command`/`aptRepo` app (a Debian or vendor-repo binary) does
          self-install on first launch and is the preferred form for anything available that way.
        ''; };
      aptRepo = lib.mkOption {
        type = t.nullOr (t.submodule {
          options = {
            sourcesLine = lib.mkOption { type = t.str;
              example = "deb https://download.sublimetext.com/ apt/stable/";
              description = ''
                The one-line apt source for the vendor repo, WITHOUT the `[signed-by=...]` option (the helper inserts
                it, pointing at the verified key it just installed). Use the flat form `deb <url> <suite>/` for a flat
                repo, or `deb <url> <suite> <components>` for a component repo.
              ''; };
            keyUrl = lib.mkOption { type = t.str;
              example = "https://download.sublimetext.com/sublimehq-pub.gpg";
              description = "URL of the repo's ASCII-armored or binary OpenPGP signing key (public key material)."; };
            keyFingerprint = lib.mkOption { type = t.str;
              example = "1EDDE2CDFC025D17F6DA9EC0ADAE6AD28A8F901A";
              description = ''
                The 40-hex-character fingerprint of a primary key the downloaded key file MUST contain. The helper
                fails closed if no key in the file matches, so a substituted key is refused. Pin a fingerprint you have
                verified from a source independent of `keyUrl` (a keyserver, a second published copy).
              ''; };
          };
        });
        default = null;
        description = ''
          A vendor apt repo for an app in neither Debian's repos nor Flathub (closed-source vendor repos such as
          Sublime HQ). On first launch the helper verifies the signing key's fingerprint against `keyFingerprint`
          (fail closed), trusts it, adds the repo, then apt-installs `packages`. Set `command` and `packages`
          alongside it (the binary the repo installs and the package name(s)). For a vendor that ships a direct
          `.deb` download rather than an apt repo (Discord, Slack, 1Password), use `debUrl` instead.
        '';
      };
      debUrl = lib.mkOption {
        type = t.nullOr t.str;
        default = null;
        example = "https://discord.com/api/download?platform=linux&format=deb";
        description = ''
          A direct vendor `.deb` download URL for an app published as a standalone package rather than through an
          apt repo or Flathub (Discord, Slack's desktop release, 1Password's standalone deb). On first launch, if the
          app's binary (`command`'s first word) does not already resolve in the zone, the helper fetches the `.deb`
          over HTTPS and installs it with `apt-get install ./file.deb`, which pulls the package's declared
          dependencies and runs its maintainer scripts. The TLS endpoint is the trust boundary (there is no
          fingerprint to pin against a "latest" download). Set `command` alongside it (the binary to run and the
          install idempotency anchor). `packages` here lists only EXTRA apt packages the `.deb` does not declare but
          the app needs at run time (e.g. Slack omits `libxkbfile1`); leave it empty when the `.deb` is
          self-contained (Discord, 1Password). Do NOT list the `.deb`'s own package in `packages`. Mutually
          exclusive with `flatpak` and `aptRepo`.
        '';
      };
      packages = lib.mkOption { type = t.listOf t.str; default = [ ];
        description = "Debian packages the app needs, apt-installed in the zone on its first launch (`command`/`aptRepo` apps)."; };
      env = lib.mkOption { type = t.attrsOf t.str; default = { GSK_RENDERER = "cairo"; };
        description = "Extra environment for the app. The default keeps GTK 4 on its CPU renderer (no GPU in an lx zone)."; };
      desktopEntry = {
        name = lib.mkOption { type = t.str; default = name; description = "The launcher's name for the app."; };
        comment = lib.mkOption { type = t.str; default = "Linux application (lx zone)"; description = "Its tooltip."; };
        icon = lib.mkOption { type = t.str; default = "application-x-executable";
          description = "An icon name from the host's icon theme, or an absolute path. With `iconFile`, the themed name the installed icon is reachable by (defaults to the app's name)."; };
        iconFile = lib.mkOption { type = t.nullOr t.path; default = null;
          example = lib.literalExpression ''./icons/discord.png'';
          description = ''
            A real icon file (.png or .svg) shipped into the host's hicolor icon theme, so COSMIC's launcher shows the
            app's own icon instead of the generic fallback.  An .svg lands in hicolor/scalable/apps; any other file is
            treated as a raster icon and lands in hicolor/256x256/apps (the icon theme's size fallback resolves it at
            the launcher's requested size).  The installed file is named after `icon` (which should then be a plain
            theme name, not a path), so set `icon` to a stable name and point `iconFile` at the file.
          ''; };
        iconSize = lib.mkOption { type = t.str; default = "256x256";
          description = "The hicolor size directory for a raster `iconFile` (ignored for .svg, which goes to scalable)."; };
        startupWMClass = lib.mkOption { type = t.nullOr t.str; default = null; example = "org.telegram";
          description = ''
            The Wayland app id of the app's window (the entry's StartupWMClass). The entry's file is named after the
            attribute, so without this COSMIC finds no entry for the window and shows a generic icon while the app
            runs. The session log names the id it missed: "could not find desktop entry for app id=".
          ''; };
        categories = lib.mkOption { type = t.listOf t.str; default = [ "Utility" ]; description = "freedesktop Categories."; };
        mimeTypes = lib.mkOption { type = t.listOf t.str; default = [ ]; description = "MimeType entries."; };
      };
    };
  };

  # The helper zlogin runs as root, through pfexec. Its arguments come from an unprivileged caller, so it trusts none of
  # them beyond an app name it looks up in the generation's app table; the user is the caller's own (pfexec keeps the
  # real uid), and the environment it passes in is rebuilt from that user's runtime dir.
  # Table columns (TAB-separated): name, kind (flatpak|cmd|aptRepo|debUrl), what (flatpak id, or the escaped command
  # for cmd/aptRepo/debUrl), packages (comma-joined), env (space-joined k=v), then three aptRepo columns (the apt
  # sources line, the signing-key URL, the expected key fingerprint; empty for other kinds), then the debUrl column
  # (the direct .deb download URL; empty for other kinds). None of these can contain a tab, so each is its own column.
  appKind = a: if a.flatpak != null then "flatpak" else if a.aptRepo != null then "aptRepo" else if a.debUrl != null then "debUrl" else "cmd";
  aptRepoCols = a: if a.aptRepo == null then "\t\t" else
    "${a.aptRepo.sourcesLine}\t${a.aptRepo.keyUrl}\t${a.aptRepo.keyFingerprint}";
  appTable = pkgs.writeText "solnix-lx-apps.tsv" (lib.concatStrings (lib.mapAttrsToList (n: a:
    "${n}\t${appKind a}\t${if a.flatpak != null then a.flatpak else lib.escapeShellArgs a.command}\t${
      lib.concatStringsSep "," a.packages}\t${lib.concatStringsSep " " (lib.mapAttrsToList (k: v: "${k}=${v}") a.env)}\t${aptRepoCols a}\t${
      if a.debUrl != null then a.debUrl else ""}\n") cfg));
  helper = pkgs.writeTextFile {
    name = "solnix-lx-app-helper";
    executable = true;
    # The app table, zone, and flatpak-runner store paths are baked in, so pfexec runs this script directly: one
    # authorized exec, one pfexecd lookup (see the header of lx-app-helper.sh for why a second exec would break for a
    # caller who also holds a wildcard profile).
    text = builtins.replaceStrings
      [ "@TABLE@" "@ZONE@" "@FPRUN@" ]
      [ "${appTable}" zoneName "${./lx-flatpak-run.sh}" ]
      (builtins.readFile ./lx-app-helper.sh);
  };
  launcher = pkgs.writeTextFile { name = "solnix-lx-app"; executable = true; destination = "/bin/solnix-lx-app"; text = ''
    #!/usr/bin/ksh93
    # solnix-lx-app <name> [file|uri ...]: run the declared Linux app <name> in the lx zone (solnix.lxApps).
    #
    # Capture the caller's real uid HERE, before pfexec, and hand it to the helper as SOLNIX_LX_REAL_UID.
    # pfexec sets the effective uid from the "solnix LX Apps" exec_attr entry, but a caller who also holds a
    # wildcard profile ("Primary Administrator", cmd `*`, uid=0;gid=0) makes pfexecd's lookup for the pfexec
    # invocation match that wildcard FIRST, so the helper's own `id -ru` would report REAL uid 0 and the
    # desktop-user guard would wrongly reject gburd (who holds both profiles).  This launcher runs as the
    # caller with no pfexec active, so its `id -ru` is the true desktop uid; pfexec preserves the environment,
    # so the helper reads it back uncontaminated.
    export SOLNIX_LX_REAL_UID=$(/usr/xpg4/bin/id -ru)
    exec /usr/bin/pfexec ${helper} "$@"
  ''; };
  desktopItems = pkgs.runCommand "solnix-lx-apps-desktop" { } (''
    mkdir -p $out/share/applications
  '' + lib.concatStrings (lib.mapAttrsToList (n: a:
    let
      # Ship a real icon file into the hicolor theme so Icon= resolves to the app's own icon.  An .svg is scalable;
      # anything else is a raster at iconSize.  The file is named after `icon`, which the .desktop references.
      isSvg = a.desktopEntry.iconFile != null && lib.hasSuffix ".svg" (toString a.desktopEntry.iconFile);
      iconSubdir = if isSvg then "scalable" else a.desktopEntry.iconSize;
      iconExt = if isSvg then "svg" else "png";
      iconDest = "$out/share/icons/hicolor/${iconSubdir}/apps/${a.desktopEntry.icon}.${iconExt}";
    in ''
    cat > $out/share/applications/solnix-lx-${n}.desktop <<'EOF'
    [Desktop Entry]
    Type=Application
    Name=${a.desktopEntry.name}
    Comment=${a.desktopEntry.comment}
    Exec=${launcher}/bin/solnix-lx-app ${n} %U
    Icon=${a.desktopEntry.icon}
    Categories=${lib.concatMapStrings (c: c + ";") a.desktopEntry.categories}
    ${lib.optionalString (a.desktopEntry.startupWMClass != null) "StartupWMClass=${a.desktopEntry.startupWMClass}\n"}${lib.optionalString (a.desktopEntry.mimeTypes != [ ]) "MimeType=${lib.concatMapStrings (m: m + ";") a.desktopEntry.mimeTypes}\n"}Terminal=false
    X-solnix-Generated=solnix.lxApps
    EOF
  '' + lib.optionalString (a.desktopEntry.iconFile != null) ''
    mkdir -p $out/share/icons/hicolor/${iconSubdir}/apps
    cp ${a.desktopEntry.iconFile} ${iconDest}
  '') cfg));
  profile = "solnix LX Apps";
  # The default image: Debian's official trixie amd64 root file system (the debian:trixie-20261104 image's one layer,
  # fetched by digest from Google's public Docker Hub mirror), gunzipped in a FOD as zones.nix does Alpine's.
  debianRootfs = derivation {
    name = "debian-trixie-20261104-amd64-rootfs.tar";
    system = "x86_64-solaris";
    builder = "/usr/bin/bash";
    PATH = "${pkgs.solnix.gzip}/bin:/usr/bin";
    src = import <nix/fetchurl.nix> {
      url = "https://mirror.gcr.io/v2/library/debian/blobs/sha256:a6dd1c05fbba4f9028078a11f143cbb625d2408921eb8207bfa1dd1ad301276f";
      sha256 = "a6dd1c05fbba4f9028078a11f143cbb625d2408921eb8207bfa1dd1ad301276f";
      name = "debian-trixie-20261104-amd64-rootfs.tar.gz";
    };
    outputHashMode = "flat";
    outputHashAlgo = "sha256";
    outputHash = "f487d0da9ce0cd3b17ddb89deff39644274b08f2ff71e321a9e0e476ec2d46fe";
    args = [ "-c" "gzip -dc < $src > $out" ];
  };
in
{
  options.solnix.lxApps = lib.mkOption {
    type = t.attrsOf (t.submodule appOpts);
    default = { };
    description = "Linux desktop applications run in the shared lx zone `lxapps`, by name (see modules/config/lx-apps.nix).";
  };
  options.solnix.lxAppsZone = {
    image = lib.mkOption { type = t.package; default = debianRootfs;
      defaultText = "Debian 13 (trixie) amd64 root file system, debian:trixie-20261104";
      description = "The zone's Linux root file system (an uncompressed tar, as solnix.zones.<n>.lxRootfs)."; };
    address = lib.mkOption { type = t.str; default = "10.231.0.250/24";
      description = "The zone's address on the zones etherstub (apt and Flathub downloads go out through the host's NAT)."; };
    users = lib.mkOption { type = t.listOf t.str; default = [ ];
      description = "Host users who may launch lx apps (they get the RBAC profile `${profile}`). Each needs a uid."; };
    shareHome = lib.mkOption { type = t.listOf t.str; default = [ ]; example = [ "Documents" "Downloads" ];
      description = ''
        Subdirectories of each listed user's host home shared read-write into the zone, at the same path under the
        zone user's home. Nothing else of the host home is visible in the zone. Ignored for a user covered by
        `shareHomeFull`, which already mounts the whole home.
      ''; };
    shareHomeFull = lib.mkOption { type = t.bool; default = false;
      description = ''
        Share each listed user's WHOLE host home read-write into the zone, at the same path, instead of only the
        `shareHome` subdirectories. Needed when an app's file picker must reach anywhere under the home for
        upload/download (Discord, Slack, Sublime Merge). This drops the per-subdirectory sandbox to the whole home:
        an app in the zone can then read and write every file under the user's home. `shareHome` is a no-op when this
        is on.
      ''; };
    extraDirs = lib.mkOption { type = t.listOf t.str; default = [ ]; example = [ "/tmp" ];
      description = ''
        Extra absolute host directories shared read-write into the zone at the same path (e.g. `/tmp` for scratch
        files). Each must exist on the host at zone boot (zoneadm verifies every lofs source). These widen what an
        app can read and write beyond the home; add only directories the apps genuinely need.
      ''; };
  };

  config = lib.mkIf on {
    assertions = [
      # Each app is exactly one kind: a Flathub id, or a command (optionally backed by a vendor apt repo or a direct
      # .deb download). flatpak and command are mutually exclusive; aptRepo and debUrl are install sources for a
      # command app, so each requires command and cannot pair with flatpak or with each other.
      { assertion = lib.all (a: (a.command != [ ]) != (a.flatpak != null)) (lib.attrValues cfg);
        message = "solnix.lxApps.<name>: set exactly one of `command` and `flatpak`."; }
      { assertion = lib.all (a: a.aptRepo == null || (a.command != [ ] && a.packages != [ ])) (lib.attrValues cfg);
        message = "solnix.lxApps.<name>: `aptRepo` needs `command` (the binary to run) and `packages` (what to apt-install)."; }
      { assertion = lib.all (a: a.debUrl == null || a.command != [ ]) (lib.attrValues cfg);
        message = "solnix.lxApps.<name>: `debUrl` needs `command` (the binary to run and the install idempotency anchor); `packages` is optional (extra apt deps the .deb omits)."; }
      { assertion = lib.all (a: a.aptRepo == null || a.debUrl == null) (lib.attrValues cfg);
        message = "solnix.lxApps.<name>: set at most one of `aptRepo` and `debUrl` (two install sources for one command app)."; }
      { assertion = lib.all (a: a.aptRepo == null || builtins.match "[0-9A-Fa-f]{40}" a.aptRepo.keyFingerprint != null)
          (lib.attrValues cfg);
        message = "solnix.lxApps.<name>.aptRepo.keyFingerprint: a 40-hex-character OpenPGP v4 fingerprint."; }
      { assertion = lib.all (n: builtins.match "[a-z0-9][a-z0-9_.-]*" n != null) (lib.attrNames cfg);
        message = "solnix.lxApps.<name>: a name is [a-z0-9][a-z0-9_.-]* (it names a desktop file and a table key)."; }
      { assertion = lib.all (u: config.users.users ? ${u} && config.users.users.${u}.uid != null) zcfg.users;
        message = "solnix.lxAppsZone.users: every user must be declared in users.users with a uid."; }
      { assertion = lib.all (d: builtins.match "[A-Za-z0-9][A-Za-z0-9 _.-]*" d != null) zcfg.shareHome;
        message = "solnix.lxAppsZone.shareHome: plain directory names under the home, no `/` or `..`."; }
      { assertion = lib.all (d: builtins.match "/[^.].*" d != null && builtins.match ".*[.][.].*" d == null) zcfg.extraDirs;
        message = "solnix.lxAppsZone.extraDirs: absolute host paths with no `..` component (e.g. /tmp)."; }
    ];
    solnix.enableZones = true;
    solnix.zones.${zoneName} = {
      brand = "lx";
      lxRootfs = zcfg.image;
      lxKernelVersion = "5.10.0";
      inherit (zcfg) address;
      bindMounts = {
        "/run/user" = { hostPath = "/var/run/user"; isReadOnly = false; };
      }
      # Per-user home sharing: the whole home when shareHomeFull, else only the named shareHome subdirectories.
      // lib.listToAttrs (lib.concatMap (u: let h = config.users.users.${u}.home; in
        if zcfg.shareHomeFull
        then [ (lib.nameValuePair "/home/${u}" { hostPath = h; isReadOnly = false; }) ]
        else map (d: lib.nameValuePair "/home/${u}/${d}" { hostPath = "${h}/${d}"; isReadOnly = false; }) zcfg.shareHome
      ) zcfg.users)
      # Extra host directories (e.g. /tmp), shared read-write at the same path for every app in the zone.
      // lib.listToAttrs (map (d: lib.nameValuePair d { hostPath = d; isReadOnly = false; }) zcfg.extraDirs);
    };
    environment.systemPackages = [ launcher desktopItems ];
    environment.pathsToLink = [ "/share/applications" "/share/icons" ];
    # zoneadm verifies every lofs source before it installs or boots the zone, so the runtime-dir root (a tmpfs, empty
    # at boot) and each shared home subdirectory must exist first: made here, before site/solnix-zones.
    smf.services.solnix-lx-apps-dirs = {
      enable = true;
      category = "site";
      description = "solnix lx apps: the host directories the lx apps zone mounts (/var/run/user, shared home dirs)";
      model = "transient";
      # solnix-create-homes exists only when some user has createHome = true (users.nix guards it with mkIf); depending
      # on it for every zone user left this service offline with the dependency absent on a host whose users' homes
      # already exist (lixi's gburd, createHome = false).  Depend on it only when a zone user actually drives it.
      requires = [ "svc:/system/filesystem/local:default" ]
        ++ lib.optional (lib.any (u: config.users.users.${u}.createHome) zcfg.users) "svc:/site/solnix-create-homes:default";
      dependents = [ "svc:/site/solnix-zones:default" ];
      # Pre-create each shareHome subdirectory (zoneadm verifies every lofs source exists before it boots the zone).
      # shareHomeFull mounts the whole home, whose source is the home itself (already present), so there are no
      # subdirectories to make; extraDirs (e.g. /tmp) must already exist on the host and are not created here.
      start.exec = "/usr/bin/ksh93 -c ${lib.escapeShellArg (''
        /usr/bin/mkdir -p -m 0755 /var/run/user
      '' + lib.optionalString (!zcfg.shareHomeFull) (lib.concatMapStrings (u: let uu = config.users.users.${u}; in lib.concatMapStrings (d: ''
        [[ -d ${lib.escapeShellArg "${uu.home}/${d}"} ]] || { /usr/bin/mkdir -m 0700 ${lib.escapeShellArg "${uu.home}/${d}"} && /usr/bin/chown ${u}:${uu.group} ${lib.escapeShellArg "${uu.home}/${d}"}; }
      '') zcfg.shareHome) zcfg.users))}";
      stop.exec = ":true";
    };
    # The RBAC profile: the helper alone, as euid 0 with all privileges. i.rbac (svc:/system/rbac) merges a fragment only when it is newer than
    # the target file, and store files are dated 1970, so solnix-lx-apps-rbac copies them in with a fresh mtime.
    smf.services.solnix-lx-apps-rbac = {
      enable = true;
      category = "site";
      description = "solnix lx apps: the RBAC profile that lets the launcher's helper zlogin into the lx apps zone";
      model = "transient";
      requires = [ "svc:/system/rbac:default" ];
      start.exec = "/usr/bin/ksh93 -c ${lib.escapeShellArg ''
        printf '%s\n' ${lib.escapeShellArg "${profile}:solaris:cmd:::${helper}:euid=0;privs=all"} > /etc/security/exec_attr.d/solnix-lx-apps
        printf '%s\n' ${lib.escapeShellArg "${profile}:::Run solnix.lxApps applications in the lx apps zone:auths=solaris.zone.manage/${zoneName}"} > /etc/security/prof_attr.d/solnix-lx-apps
        /usr/sbin/svcadm refresh svc:/system/rbac:default
      ''}";
      stop.exec = ":true";
    };
    users.users = lib.genAttrs zcfg.users (_: { profiles = [ profile ]; });
  };
}
