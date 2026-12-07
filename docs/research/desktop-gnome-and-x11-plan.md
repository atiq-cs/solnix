# solnix GNOME and X11 desktop options: scope and plan

Lane gnome1, 2026-12-07. Written against solnix origin/main `ad6a386d`.
For docs/research/ (destination name: `docs/research/desktop-gnome-and-x11-plan.md`).

Maintainer directive (2026-12-01): GNOME as a desktop, and an X11 session, must
eventually be supported options on solnix, done the NixOS way, so a user writes
the same config they would on NixOS.  Not a priority today.  This file is the
plan and the effort assessment; the only groundwork proposed for landing now is
a no-op option skeleton (see section 6).

## 1. The option surface, the NixOS way

### What is actually live today (correcting the brief's assumption)

The brief proposed a `solnix.desktop.<cosmic|gnome>` enable option.  That is not
how the live COSMIC desktop is wired, and copying it for GNOME would diverge from
NixOS, which is the opposite of the directive.

solnix has two desktop namespaces at `ad6a386d`:

  * `services.desktopManager.cosmic` (modules/config/desktop-cosmic.nix, 83
    lines, with the config half in desktop-cosmic-config.nix).  This is the
    NixOS-identical option name (NixOS has
    nixos/modules/services/desktop-managers/cosmic.nix).  It is DEFAULT OFF, it
    carries the real wiring (greetd, seatd, cosmic-greeter, dbus, pipewire,
    xdg.portal, fonts, the session environment), and every other module that
    touches the desktop (pam.nix, pipewire.nix, graphics-gpu.nix, speechd.nix,
    the installer) references it.  This is the one to mirror.

  * `solnix.desktop.cosmic` (modules/config/cosmic-desktop.nix, 117 lines).  An
    older, honest-scope declarative seam: it installs the COSMIC apps and sets
    the session env vars, but its compositor is a string path to an external
    binary and its own header says the compositor "does not work on illumos at
    all".  It is still imported from module-list.nix but it is superseded by
    services.desktopManager.cosmic.  A GNOME option must NOT follow this one.

NixOS's desktop option shape, which solnix already half-adopts, is:

  * `services.desktopManager.<name>.enable` for each desktop environment
    (NixOS 24.05+ moved these out of services.xserver.desktopManager; cosmic,
    gnome, plasma6, xfce all live at services.desktopManager.* now).
  * `services.displayManager.<name>` for the login greeter (gdm, sddm,
    lightdm; cosmic-greeter).  NixOS also has the abstract
    `services.displayManager.defaultSession` naming the session a fresh login
    picks, and the greeter offers every installed session.
  * `services.xserver.enable` for the X server itself, which the X11-based
    desktops and display managers turn on.

### Proposed solnix option surface

Mirror NixOS exactly, so a solnix host config is byte-identical to a NixOS one
for these knobs:

```nix
# GNOME (NixOS: nixos/modules/services/x11/desktop-managers/gnome.nix)
services.desktopManager.gnome.enable = true;

# the X server, for X11 desktops and X-based display managers
# (NixOS: nixos/modules/services/x11/xserver.nix)
services.xserver.enable = true;

# the login greeter (NixOS: services/x11/display-managers/gdm.nix, lightdm.nix)
services.displayManager.gdm.enable = true;      # or lightdm
services.displayManager.defaultSession = "gnome";   # or "cosmic", "none+<wm>"
```

Default stays COSMIC: every `*.enable` above is `mkEnableOption` (default
false).  A host enables exactly one desktopManager; if two are enabled the
greeter's session list offers both and defaultSession breaks the tie, as on
NixOS.  COSMIC remains the only desktop a fresh install turns on, because the
installer configs enable only `services.desktopManager.cosmic`.

Where solnix must depart from NixOS (and why), the same departures the COSMIC
module already documents:

  * No systemd/logind.  gdm on NixOS is a systemd service that owns the seat
    through logind; on solnix the display manager runs under greetd+seatd as an
    SMF service, exactly as cosmic-greeter does today.  A solnix "gdm.enable"
    would therefore wire greetd to launch gdm's greeter (or, more realistically,
    keep greetd itself as the login manager and have it offer the gnome session;
    see section 3 on the greeter).
  * The session chooser.  Today greetd has a single hardcoded `default_session`
    (cosmic-greeter).  Supporting more than one desktop needs greetd to present
    a session list, the way cosmic-greeter already reads
    /share/wayland-sessions and /share/xsessions (desktop-cosmic-config.nix
    already links /share/wayland-sessions into the system path).  This is the
    one piece of new greeter plumbing that GNOME-or-X11 forces, and it is small
    and shared: both new desktops and the existing COSMIC session benefit.

## 2. GNOME on illumos: the dependency gap

GNOME is a far larger userland than COSMIC.  COSMIC is one Rust/Wayland stack
(smithay + the cosmic-* crates); GNOME is a C/GObject stack with a long tail of
daemons and introspection data.  Honest effort: **L to XL**, and larger than
everything in the current graphics track combined.

### What solnix already builds (helps GNOME)

  * glib (and by extension GObject), gtk3, gtk4, gdk-pixbuf, pango, cairo,
    harfbuzz, graphene, at-spi2, fontconfig, freetype.  The GTK app class works;
    gsettings-desktop-schemas is present (pulled by gtk3).
  * pipewire + wireplumber + pipewire-pulse (COSMIC uses them).
  * A working Wayland stack: wayland, wayland-protocols, libxkbcommon,
    xkeyboard-config, libinput-equivalent input routing, seatd, the i915 DRM/KMS
    port (src/drm-port/i915), Mesa EGL/GBM.  GNOME on Wayland (mutter) needs the
    same substrate COSMIC runs on, and that substrate exists.
  * XWayland 24.1.14 (for X11 apps inside a Wayland session).
  * gnome-keyring (listed in pkgs/illumos/meta/packages.json), xdg-utils,
    xdg-user-dirs, the freedesktop sound/icon themes.
  * dbus as an illumos (SMF) service.

### The GNOME gap (what must be ported or recipe'd)

Ranked roughly by size and risk:

  * **mutter** (the compositor) -- L.  The GNOME Wayland compositor.  It is
    Clutter/Cogl + a Wayland backend + a native KMS backend (drm/gbm/libinput).
    The KMS/GBM/libinput substrate exists from the COSMIC work, so this is a
    porting-and-recipe problem, not a blocked one, but mutter is a big, tightly
    GObject-coupled codebase and leans on logind for seat and session (needs a
    seatd/elogind-shim path, like COSMIC's).  This is the single biggest piece.

  * **gnome-shell** -- L.  The shell is mutter-plus-GJS (GNOME's SpiderMonkey
    JavaScript binding) plus the extension machinery.  Requires GJS, which
    requires a working mozjs (SpiderMonkey) build on illumos -- a mega-C++ build
    in the Firefox family, itself probably M-L and not yet attempted.  gnome-shell
    without GJS/mozjs is a non-starter.

  * **gnome-session** -- M.  The session manager and its .desktop/.session files;
    depends on gsettings, dbus, and the registered components.  Mostly a recipe
    once its dependencies are present; the session-chooser integration from
    section 1 covers how greetd offers it.

  * **gdm** -- M, and OPTIONAL.  GNOME's display manager is systemd+logind-bound.
    The NixOS-honest path on solnix is NOT to port gdm's systemd integration but
    to keep greetd as the login manager and have it launch the gnome session
    (the same way cosmic-greeter is greetd-launched).  gdm-the-package can be a
    later nicety; it is not required to run GNOME.  Treat "services.displayManager.gdm"
    as an alias that, on solnix, configures greetd to present GNOME, until/unless
    a real gdm port is justified.

  * The dependency tail -- M in aggregate, many small recipes:
    gobject-introspection (the .gir/.typelib machinery many GNOME libs need at
    build time; already partly present via gtk), gsettings-desktop-schemas
    (present), gvfs (virtual filesystem; FUSE/gio backends, some needing illumos
    equivalents), gnome-settings-daemon, mutter's and the shell's own data
    (icons, themes -- adwaita is present), libadwaita (GTK4, buildable),
    gcr/libsecret (keyring front; gnome-keyring present), and tracker/
    tracker-miners (the file indexer -- large, and arguably droppable for a first
    GNOME, as NixOS lets you).

  * Things that are a genuine question mark, not just a recipe:
    - **mozjs/GJS**: the hardest single dependency.  Without it, no gnome-shell.
    - **systemd user services**: GNOME upstream increasingly assumes a systemd
      user instance to start session components.  solnix has no systemd; the
      components must start the pre-systemd way (gnome-session's own
      RequiredComponents, dbus activation) or via SMF user services, which solnix
      does not yet have (the daily-driver gap review found no SMF-user bridge).  This is design
      work, not just packaging.

### Is there a reference?

github.com/isoriano1968/GNOME_3_for_OpenIndiana ships GNOME 45 on X11 +
ConsoleKit as oi-userland components (Oracle solaris-userland-derived patches
plus the author's own; no top-level licence, so licence-clear each component
before vendoring).  That reference is X11-based (not Wayland/mutter-native) and
ConsoleKit-based (not logind), which maps better to a solnix X11 session than to
a Wayland GNOME.  It is the right crib for the illumos-specific build patches
(the Solaris portability deltas GNOME needs), and it proves modern-ish GNOME has
run on an illumos-family OS.  OpenIndiana's own shipped desktop is MATE, not
GNOME 3/45 (desktop-gpu-research.md), so OI-Hipster is a reference for Xorg and
the X11 toolkit stack, not for GNOME itself.

## 3. The X11 session: the near-term increment

X11 is a much smaller first step than GNOME, and most of it is already in-tree.

### What exists

  * The full X11 client library graph (~20 libs) is built and durable.
  * xorg-server 21.1.24 source already builds, today, as the Xvfb DDX only
    (pkgs/illumos/apps/x11.nix builds it with `-Dxorg=false -Dxvfb=true`).
  * xterm 412 and luit are current and built.
  * A nix-native G0 X11 desktop (xorg-server, twm, dwm, xterm, mesa-softpipe
    llvmpipe-less software GL) WAS built and published once
    (post-stable-backlog.md PS-DESKTOP-ISO: xorg-server 95v3s1kb, dwm xqzxh526,
    xterm isv62jd4, mesa-softpipe bgh83x75).  Those outs are likely stale now,
    but it proves the native Xorg-DDX-on-illumos path works end to end.

### Two X11 paths, smallest first

  (a) **X11 apps under COSMIC via XWayland (available now).**  XWayland 24.1.14
      is already built and wired into the COSMIC session (cfg.xwayland.enable,
      default true; greetd makes /tmp/.X11-unix).  X11 applications already run
      inside the COSMIC Wayland session today.  This is not an "X11 session" in
      the login-chooser sense, but it is the X11-apps capability, at zero new
      cost.  Document it as satisfied.

  (b) **A real X11 session (Xorg DDX + a window manager), choosable at login.**
      This is the near-term win the directive asks for.  Pieces:
      - Flip the existing xorg-server recipe to also build the Xorg DDX
        (`-Dxorg=true`) with the modesetting driver over the i915 KMS node the
        COSMIC work already attaches, OR start with the software path (the G0
        stack's mesa-softpipe) for a GPU-independent first boot.  The server
        source, pixman, libxkbfile, the xkb data, fonts are all present.  The
        open question is the DDX's input and seat: Xorg wants to open the DRM
        node and the input devices, which on solnix means going through seatd
        (as COSMIC does) rather than Xorg's Linux evdev/logind paths.  This is
        the real porting work in the X11 path, and it is bounded (seatd + the
        kbd/mouse device model), not blocked.
      - A window manager: twm (trivial, in the X source) or a small WM like dwm
        (built once already).  This is a recipe, not a port.
      - A greetd xsession entry (/share/xsessions/*.desktop) and the session
        chooser from section 1, so the login offers "X11 session" alongside
        "COSMIC".

  X11 effort: **M** for path (b), versus **L-XL** for GNOME.  Path (a) is done.

### Does solnix have Xorg at all?

Yes, the server source already builds (as Xvfb).  Turning on the full Xorg DDX
is a recipe-flag plus the seat/input porting above.  We do not need to vendor
OpenIndiana's Xorg (and must not: the north star is "exactly Nix", and the
earlier host-sourced OI-Xorg ISO was explicitly rejected as a non-Nix PoC).  OI's
oi-userland Xorg recipe is a reference for the illumos build flags, not a package
to take.

## 4. Why the Wayland "blocked" items are no longer blocked

The desktop-gpu-research.md feasibility table (R6 input, R7 seat/session, R8
Wayland DRM backend) marked those BLOCKED in August.  The live COSMIC desktop
has since solved all three: seatd runs as an SMF service and owns the seat,
libinput-equivalent input routing works, and the i915 DRM/KMS port drives a real
Wayland compositor.  So the substrate a Wayland GNOME (mutter) would need is
present.  The GNOME gap is now userland size (mutter, mozjs/GJS, the GObject
tail, the no-systemd session model), not a missing kernel capability.  Record
this correction; the old table is stale.

## 5. Recommended sequence

Ordered by value-per-effort, each gated on the prior where noted:

  1. **Option skeleton (no-op, landable now).**  Reserve the NixOS-shaped option
     names, defaulting off, moving no package.  Section 6.  Effort: trivial.
  2. **greetd session chooser.**  Teach the greeter to offer more than one
     session from /share/{wayland,x}sessions, with defaultSession breaking ties.
     Benefits COSMIC too.  Effort: S.  Prerequisite for any second desktop.
  3. **X11 session (path b): Xorg DDX + a WM, choosable at login.**  The
     near-term desktop-option win.  Effort: M.  Gated on (2).
  4. **GNOME dependency tail**, bottom-up: gobject-introspection completeness,
     gvfs, gsettings tooling, libadwaita, gcr/libsecret.  Effort: M, parallelable
     with (3).
  5. **mutter.**  The Wayland GNOME compositor, on the existing COSMIC substrate.
     Effort: L.  Gated on (4).
  6. **mozjs/GJS, then gnome-shell + gnome-session.**  The shell and its JS
     engine.  Effort: L-XL (mozjs is the risk).  Gated on (5).
  7. **GNOME as a choosable session**, greetd-launched (no gdm port required).
     Effort: S once (6) lands.  Gated on (6) and (2).
  8. **(Optional) a real gdm port.**  Only if the greetd-presents-GNOME path
     proves insufficient; it is systemd/logind-bound and low value.

Near-term deliverable: steps 1-3 (option skeleton, session chooser, X11
session).  GNOME proper (4-7) is the L-XL long-horizon track, correctly ranked
after the hybrid-GPU work per the 2026-12-01 note.

## 6. Landable groundwork now

The only genuinely no-op, no-package-move change is an option SKELETON that
reserves the NixOS-shaped names and asserts they are not yet implemented, so a
host config that sets them fails the build with a clear message instead of
silently doing nothing.  It mirrors how desktop-cosmic.nix already refuses to
enable on a platform it was not built for.

Shape (illustrative, to be reviewed before landing):

```nix
# modules/config/desktop-gnome.nix -- RESERVED.  GNOME is not yet available on
# solnix; this module reserves the NixOS-identical option name and fails the
# build if a host enables it, so the surface is stable and the gap is explicit.
# See docs/research/desktop-gnome-and-x11-plan.md.
{ config, lib, ... }:
let cfg = config.services.desktopManager.gnome; in {
  options.services.desktopManager.gnome.enable =
    lib.mkEnableOption "the GNOME desktop (NOT yet available on solnix; reserved)";
  config = lib.mkIf cfg.enable {
    assertions = [{
      assertion = false;
      message = "services.desktopManager.gnome is reserved but not yet "
        + "implemented on solnix; see docs/research/desktop-gnome-and-x11-plan.md. "
        + "Use services.desktopManager.cosmic.";
    }];
  };
}
```

An analogous `services.xserver.enable` reservation is NOT proposed to land yet:
`services.xserver` is a large NixOS option tree, and a one-line stub there would
be misleading about what is reserved.  The X11-session option is better added
together with the real xsession plumbing in step 3.

Whether even the GNOME stub should land now is a judgement call: it moves no
package and makes the surface explicit, but it also adds a module that does
nothing but refuse.  If the maintainer prefers the surface stay absent until the
work starts, the stub is dropped and this plan is the whole deliverable.  The
lane will land the stub only as a clearly-labelled no-op skeleton, signed, with
an eval-only lane-push-check proving it moves no store path; otherwise plan only.

## Summary

  * Mirror NixOS's live names: `services.desktopManager.gnome`,
    `services.xserver.enable`, `services.displayManager.*`,
    `services.displayManager.defaultSession`.  Do NOT invent
    `solnix.desktop.gnome`; that namespace is the older, superseded COSMIC seam.
  * COSMIC stays the default; new desktops are opt-in `mkEnableOption`s.
  * X11 session is the near-term win: XWayland-under-COSMIC gives X11 apps today;
    a choosable Xorg-DDX + WM session is M effort and mostly in-tree.
  * GNOME is L-XL: mutter, mozjs/GJS + gnome-shell, gnome-session, the GObject
    tail, and the no-systemd session model.  The Wayland substrate it needs is
    already present (COSMIC solved seat/input/DRM); the gap is userland size.
  * One small shared prerequisite unlocks any second desktop: a greetd session
    chooser.  Build it once.
  * Landable now: an optional no-op GNOME option stub that reserves the name and
    fails loudly.  Everything else is plan.
