# lx apps test system (test-only, not an image): cloud-ec2 plus the lx apps zone with one of each app kind -- a Flathub
# app (GNOME Text Editor), a Debian-package command app (GNOME Text Editor from Debian), a vendor apt-repo app (Sublime
# Merge), and three direct-.deb apps (Discord, Slack, 1Password) -- for the lxa1 checks on an EC2 host with a headless
# compositor. The Flathub app does not install yet: lx statx lacks STATX_MNT_ID (docs/lx-apps.md).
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
  # Direct vendor .deb apps: Discord, Slack and 1Password ship a standalone .deb download, not an apt repo (1Password's
  # own .deb postinst writes a 1password.sources file, so an aptRepo entry for it collides on a duplicate Signed-By and
  # apt refuses the update).  debUrl fetches each over HTTPS on first launch and apt-installs it with its dependencies.
  solnix.lxApps.discord = {
    command = [ "discord" "--no-sandbox" ];
    debUrl = "https://discord.com/api/download?platform=linux&format=deb";
    desktopEntry = { name = "Discord (Linux)"; categories = [ "Network" "InstantMessaging" ]; };
  };
  solnix.lxApps.slack = {
    command = [ "slack" "--no-sandbox" ];
    # Only the extra lib the .deb omits; slack-desktop itself comes from the .deb, not from an apt repo.
    packages = [ "libxkbfile1" ];
    # A pinned version: Slack publishes no "latest" direct-.deb URL, only versioned ones.  Bump when the zone needs a
    # newer Slack; the packagecloud apt repo cannot serve it (its only suite, jessie, predates the trixie zone base).
    debUrl = "https://downloads.slack-edge.com/desktop-releases/linux/x64/4.44.65/slack-desktop-4.44.65-amd64.deb";
    desktopEntry = { name = "Slack (Linux)"; categories = [ "Network" "InstantMessaging" ]; };
  };
  # 1Password's desktop app, from its standalone .deb.  The desktop app must run for the browser extension's native
  # messaging to unlock the vault; an aptRepo entry is wrong here (duplicate Signed-By, see the comment above).  The
  # renderer currently does not draw in lx (a separate bug), so a window is not expected yet, only a correct install.
  solnix.lxApps."1password" = {
    command = [ "1password" "--no-sandbox" ];
    debUrl = "https://downloads.1password.com/linux/debian/amd64/stable/1password-latest.deb";
    desktopEntry = { name = "1Password (Linux)"; categories = [ "Utility" "Security" ]; };
  };
}
