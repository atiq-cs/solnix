# Linux desktop apps in an lx zone (solnix.lxApps)

solnix runs Linux GUI applications in one shared lx-branded zone, `lxapps`, and shows them on the host's Wayland desktop
like native apps. The module is modules/config/lx-apps.nix; the launcher is `solnix-lx-app <name>`, and each app gets a
desktop entry in the system profile, so COSMIC's launcher lists it.

```nix
solnix.lxAppsZone = { users = [ "alice" ]; shareHome = [ "Documents" "Downloads" ]; };
solnix.lxApps.text-editor-deb = { command = [ "gnome-text-editor" ]; packages = [ "gnome-text-editor" ]; };
solnix.lxApps.text-editor = { flatpak = "org.gnome.TextEditor"; };   # blocked today, see "Flatpak" below
```

## What works (measured on EC2, 2026-11-22/23, Debian 13 in the zone, weston 15 headless as the host compositor)

- Wayland clients in the zone draw on the host compositor through the host's runtime dir, lofs-mounted at /run/user.
  wl_shm buffers work: memfd_create(2) returns ENOSYS in lx, and the clients fall back to a file. GTK 4 uses shm_open on
  /dev/shm, and weston's clients and libwayland-cursor use $XDG_RUNTIME_DIR. SCM_RIGHTS fd passing crosses the zone
  boundary. Tested with GTK 4 (gnome-text-editor 48), weston-simple-shm, and an X11 client (xmessage) under Xwayland.
- Clipboard: wl-copy/wl-paste through the host compositor. D-Bus: a session bus socket in the runtime dir is reachable
  from both sides. Fonts: the zone's own (Debian fonts-dejavu).
- The launcher path: an unprivileged host user runs the desktop entry. The app is apt-installed on its first launch, then
  runs as the same-named, same-uid user in the zone.

## The sandbox boundary

The zone is the boundary. Apps in it see, from the host, only: the session runtime dirs (/var/run/user, which carries the
Wayland, D-Bus, PipeWire and pulse sockets, so a zone app can talk to anything the session exposes there), the read-only
/nix/store, and the home subdirectories listed in shareHome (read-write). The zone has its own network stack (a VNIC
NATed through the host; it cannot reach the host's own addresses), its own users, and its own /etc. Inside the zone there
is no further isolation between apps: no namespaces, no seccomp. A Flatpak app's [Context] permissions are not enforced,
and Chromium/Electron apps need `--no-sandbox`. Treat every app in the zone as able to read every other app's data and
everything in the shared dirs. The launcher's helper runs as euid 0 through the RBAC profile "solnix LX Apps" (zlogin
requires all privileges). It takes only an app name from its caller, and looks that name up in the generation's table.

## What does not work, and why (kernel changes are frozen: HOLD-next-wave)

- GPU: lx has no DRM ioctl class and no /dev/dri, so everything renders on the CPU (GSK_RENDERER=cairo by default).
- foot and any other client whose Linux build calls memfd_create(2) with no fallback fail to start.
- Flatpak: `flatpak install` and `flatpak run` both stop at libglnx's statx check (lx statx never reports STATX_MNT_ID),
  and bubblewrap then fails at clone(CLONE_NEWNS) = EPERM. Apps installed elsewhere run without bwrap through
  lx-flatpak-run, which chroots into the runtime and app trees (measured: org.gnome.TextEditor 51 on GNOME Platform 51).
- Electron/Chromium: the zygote's namespace sandbox fails (EPERM). With `--no-sandbox` the GPU process dies. 1Password
  8.12 stays up with `--no-sandbox --no-zygote --in-process-gpu --disable-gpu`, but did not map a window in the test.
- An lx zone with a Debian root runs no Linux init (lxinit is PID 1), so its fstab is not applied. The launcher mounts
  /dev/shm itself.
