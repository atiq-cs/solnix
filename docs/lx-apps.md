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

## Install kinds

Each `solnix.lxApps.<name>` is one of four kinds, chosen by which option is set. On the app's first launch the helper
installs it (idempotently, by its `dpkg -s`/`flatpak info` state), then runs `command` (or the Flatpak).

- `command` + `packages`: a plain Debian-repo app. `apt-get install` of `packages`.
- `aptRepo` (a vendor apt repo for an app in neither Debian nor Flathub, such as Sublime Merge): the helper fetches the
  signing key, verifies its primary fingerprint against `keyFingerprint` and fails closed on a mismatch, adds the repo
  with `[signed-by=]`, then `apt-get install`s `packages`. Set `command` and `packages` alongside it.
- `debUrl` (a direct vendor `.deb` download, such as Discord, Slack, or 1Password): the helper fetches the `.deb` over
  HTTPS and installs it with `apt-get install ./file.deb`, which resolves and installs the package's declared
  dependencies. Idempotency is by the app's own binary (`command`'s first word); `packages` here lists only extra
  runtime libraries the `.deb` omits (Slack needs `libxkbfile1`), not the `.deb`'s own package. The vendor's TLS
  endpoint is the trust boundary; there is no fingerprint to pin, because these URLs serve a moving "latest" build
  (Slack is the exception, with only versioned URLs, so its `debUrl` pins a version). Use `debUrl` rather than
  `aptRepo` for a vendor whose `.deb` postinst writes its own apt source: 1Password's does (a `1password.sources`
  file), so an `aptRepo` entry for it collides on a duplicate Signed-By and apt refuses to update.
- `flatpak` (a Flathub id): installed on first launch and run through lx-flatpak-run. Blocked today, see "Flatpak" below.

The helper feeds its multi-step install scripts (the aptRepo key verification and the debUrl fetch+install) to the zone
shell on stdin, not as a `zl /bin/sh -c "..."` argument: zlogin joins its arguments and the zone shell parses the result
again, which breaks the nested quoting of a `trap` or an `awk` program (the symptom was `trap: rm: bad trap` and
`next}: command not found`).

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
