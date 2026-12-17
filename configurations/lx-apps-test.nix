# lx apps test system (test-only, not an image): cloud-ec2 plus the lx apps zone with two Linux apps, a Debian package (foot)
# and a Flathub app (GNOME Text Editor), for the lxa1 checks on an EC2 host with a headless compositor. The Flathub app does
# not install yet: lx statx lacks STATX_MNT_ID (docs/lx-apps.md).
{ ... }: {
  imports = [ ./cloud-ec2.nix ];
  solnix.zonesNetwork.uplinks = [ "ena0" ];
  users.users.lxt = { uid = 1000; home = "/export/home/lxt"; createHome = true; };
  # lxt2 holds BOTH "solnix LX Apps" (via lxAppsZone.users) AND "Primary Administrator" (a wildcard, uid=0 profile).
  # A user with both must still launch lx apps: the helper runs euid 0 for zlogin but keeps the real uid the caller's,
  # so the "run it as a desktop user, not root" guard must pass. This regresses the double-pfexec bug (the old two-line
  # helper wrapper's second exec re-entered pfexecd, where "Primary Administrator" matched and set the real uid to 0).
  users.users.lxt2 = { uid = 1001; home = "/export/home/lxt2"; createHome = true; profiles = [ "Primary Administrator" ]; };
  # shareHomeFull shares each user's WHOLE home rw into the zone (file pickers reach anywhere under the home), and
  # extraDirs adds /tmp for scratch.  These supersede per-subdirectory shareHome (a no-op while shareHomeFull is on).
  solnix.lxAppsZone = { users = [ "lxt" "lxt2" ]; shareHome = [ "Documents" ]; shareHomeFull = true; extraDirs = [ "/tmp" ]; };
  solnix.lxApps.text-editor = {
    flatpak = "org.gnome.TextEditor";
    # iconFile ships a real icon into the hicolor theme so Icon= resolves to the app's own icon, not the generic fallback.
    desktopEntry = { name = "Text Editor (Linux)"; icon = "solnix-lx-text-editor"; iconFile = ./lx-apps-test-icon.svg;
      categories = [ "Utility" "TextEditor" ]; };
  };
  solnix.lxApps.gnome-text-editor-deb = {
    command = [ "gnome-text-editor" "--standalone" ];
    packages = [ "gnome-text-editor" ];
    desktopEntry.name = "Text Editor (Debian)";
  };
  # A vendor apt repo app: Sublime Merge is Linux-only, closed-source, and in neither Debian nor Flathub; it lives only
  # in Sublime HQ's own apt repo (a flat repo). The signing key's fingerprint is pinned and verified on first launch.
  solnix.lxApps.sublime-merge = {
    command = [ "sublime_merge" ];
    packages = [ "sublime-merge" ];
    aptRepo = {
      sourcesLine = "deb https://download.sublimetext.com/ apt/stable/";
      keyUrl = "https://download.sublimetext.com/sublimehq-pub.gpg";
      keyFingerprint = "1EDDE2CDFC025D17F6DA9EC0ADAE6AD28A8F901A";
    };
    desktopEntry = { name = "Sublime Merge (Linux)"; categories = [ "Development" "RevisionControl" ]; };
  };
  # 1Password's desktop app is likewise vendor-only (its own apt repo). The install path is declarative here; the
  # renderer currently does not draw in lx (a separate bug), so a window is not expected yet, only a correct install.
  solnix.lxApps."1password" = {
    command = [ "1password" ];
    packages = [ "1password" ];
    aptRepo = {
      sourcesLine = "deb https://downloads.1password.com/linux/debian/amd64 stable main";
      keyUrl = "https://downloads.1password.com/linux/keys/1password.asc";
      keyFingerprint = "3FEF9748469ADBE15DA7CA80AC2D62742012EA22";
    };
    desktopEntry = { name = "1Password (Linux)"; categories = [ "Utility" "Security" ]; };
  };
}
