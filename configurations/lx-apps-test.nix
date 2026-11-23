# lx apps test system (test-only, not an image): cloud-ec2 plus the lx apps zone with two Linux apps, a Debian package (foot)
# and a Flathub app (GNOME Text Editor), for the lxa1 checks on an EC2 host with a headless compositor. The Flathub app does
# not install yet: lx statx lacks STATX_MNT_ID (docs/lx-apps.md).
{ ... }: {
  imports = [ ./cloud-ec2.nix ];
  solnix.zonesNetwork.uplinks = [ "ena0" ];
  users.users.lxt = { uid = 1000; home = "/export/home/lxt"; createHome = true; };
  solnix.lxAppsZone = { users = [ "lxt" ]; shareHome = [ "Documents" ]; };
  solnix.lxApps.text-editor = {
    flatpak = "org.gnome.TextEditor";
    desktopEntry = { name = "Text Editor (Linux)"; icon = "org.gnome.TextEditor"; categories = [ "Utility" "TextEditor" ]; };
  };
  solnix.lxApps.gnome-text-editor-deb = {
    command = [ "gnome-text-editor" "--standalone" ];
    packages = [ "gnome-text-editor" ];
    desktopEntry.name = "Text Editor (Debian)";
  };
}
