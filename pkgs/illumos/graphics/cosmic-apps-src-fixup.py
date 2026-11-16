#!/usr/bin/env python3
# cosmic-apps-src-fixup.py <app> <src>: illumos source edits for the COSMIC apps in cosmic.nix,
# each GUARDED (a missing anchor FAILS, so an upstream bump cannot silently skip a fix).
import sys, os
app, root = sys.argv[1], sys.argv[2]
done = []
def edit(path, old, new, count=1):
    p = os.path.join(root, path); s = open(p).read()
    if s.count(old) != count:
        sys.exit("FATAL: %s: anchor x%d (want %d) in %s: %r" % (app, s.count(old), count, path, old[:90]))
    open(p, "w").write(s.replace(old, new)); done.append(path)

# illumos libc has no memfd_create(2): the POSIX-shm fallback the apps already carry for
# non-Linux, with the name made absolute (illumos shm_open needs a leading '/').
MEMFD = 'let Ok(fd) = rustix::fs::memfd_create(name, rustix::fs::MemfdFlags::CLOEXEC) else {'
# shm_open + shm_unlink: an anonymous shm fd, as cosmic-workspaces' own create_memfile fallback.
MEMFD_SHM = ('let Ok(fd) = (|| { let n = format!("/{}-{}-{}", name.to_str().unwrap_or("cosmic"), std::process::id(),'
             ' std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0));'
             ' let fd = rustix::shm::open(n.as_str(), rustix::shm::OFlags::CREATE | rustix::shm::OFlags::EXCL'
             ' | rustix::shm::OFlags::RDWR, rustix::fs::Mode::RUSR | rustix::fs::Mode::WUSR)?;'
             ' rustix::shm::unlink(n.as_str()).map(|_| fd) })() else {')

if app == "cosmic-session":
    # autostart without systemd: run the XDG autostart scan unconditionally (no systemd to do it).
    edit("src/main.rs", "\tif !*is_systemd_used() {\n\t\tinfo!(\"looking for autostart folders\");",
         "\t#[cfg(feature = \"systemd\")]\n\tlet run_autostart = !*is_systemd_used();\n"
         "\t#[cfg(not(feature = \"systemd\"))]\n\tlet run_autostart = true;\n"
         "\tif run_autostart {\n\t\tinfo!(\"looking for autostart folders\");")
    # cosmic-greeter run as the user is the screen locker. Without logind (NixOS's build waits for logind's
    # Lock signal) it locks at once (locker.rs), and its PAM unlock runs unprivileged, which illumos
    # pam_unix_auth refuses (no unix_chkpwd): a lock at login that cannot be unlocked (measured on the X1 Extreme Gen 5).
    edit("src/main.rs", '\tlet span = info_span!(parent: None, "cosmic-greeter");\n\tstart_component("cosmic-greeter", span, &process_manager, &env_vars).await;\n',
         '\t#[cfg(not(target_os = "illumos"))]\n\t{\n\t\tlet span = info_span!(parent: None, "cosmic-greeter");\n'
         '\t\tstart_component("cosmic-greeter", span, &process_manager, &env_vars).await;\n\t}\n')
elif app == "cosmic-settings":
    # B19 (scripts/linux-package-hints.tsv): the power page tells the user to install system76-power or
    # power-profiles-daemon, Linux packages solnix doesn't have. The en message names the solnix service; every other
    # locale's translation of the old text is dropped, so i18n-embed falls back to en (fluent.rs get_attr_args_fluent:
    # find_map over the bundles). Bluetooth's "Is BlueZ installed?" goes the same way.
    import glob, re
    edit("i18n/en/cosmic_settings.ftl", "    .no-backend = Backend not found. Install system76-power or power-profiles-daemon.\n",
         "    .no-backend = No power profiles service is running. On solnix, set services.solnix-power.enable = true in the system configuration.\n")
    edit("i18n/en/cosmic_settings.ftl", "    .unknown = The Bluetooth service could not be activated. Is BlueZ installed?\n",
         "    .unknown = The Bluetooth service could not be activated. Bluetooth is not available on solnix yet.\n")
    n = 0
    for f in sorted(glob.glob(os.path.join(root, "i18n", "*", "cosmic_settings.ftl"))):
        if f.endswith(os.path.join("en", "cosmic_settings.ftl")): continue
        s = open(f).read()
        t = re.sub(r"(?m)^    \.no-backend = .*(?:system76-power|power-profiles-daemon).*\n", "", s)
        t = re.sub(r"(?m)^    \.unknown = .*BlueZ.*\n", "", t)
        if t != s: open(f, "w").write(t); n += 1; done.append(os.path.relpath(f, root))
    if n < 30: sys.exit("FATAL: cosmic-settings: only %d locales carried the B19 lines (want >= 30)" % n)
elif app == "cosmic-applets":
    for f in ("cosmic-app-list/src/wayland_handler.rs", "cosmic-applet-minimize/src/wayland_handler.rs"):
        edit(f, MEMFD, MEMFD_SHM)
    # bluer (BlueZ) is compile_error! on non-Linux: the multicall binary drops the bluetooth applet.
    edit("cosmic-applets/Cargo.toml", 'cosmic-applet-bluetooth = { path = "../cosmic-applet-bluetooth" }\n', "")
    edit("cosmic-applets/src/main.rs", '        "cosmic-applet-bluetooth" => cosmic_applet_bluetooth::run(),\n', "")
elif app == "cosmic-greeter":
    # epoch-1.11.0 asks image for avif-native (dav1d-sys -> a system libdav1d via pkg-config); solnix has no dav1d, so
    # the greeter's wallpaper decoder drops AVIF, as cosmic-bg and cosmic-settings already do (png/jpeg/webp/hdr/jxl stay).
    if "    \"avif-native\",\n" in open(os.path.join(root, "Cargo.toml")).read():
        edit("Cargo.toml", '    "avif-native",\n    "jpeg",\n', '    "jpeg",\n')
elif app == "cosmic-panel":
    # Linux abstract-namespace socket (SocketAddrExt::from_abstract_name) for the applets'
    # privileged wayland socket. illumos has none: a 0700-dir filesystem socket in
    # XDG_RUNTIME_DIR, unlinked once both ends hold fds (as the solnix-pkgs panel patch did).
    f = "cosmic-panel-bin/src/xdg_shell_wrapper/client/handlers/wp_security_context.rs"
    edit(f, "use std::os::linux::net::SocketAddrExt;\n",
         "#[cfg(not(target_os = \"illumos\"))]\nuse std::os::linux::net::SocketAddrExt;\n")
    edit(f, """        let addr = SocketAddr::from_abstract_name(s)?;
        // this also listens on the socket
        let listener = UnixListener::bind_addr(&addr)?;""",
         """        #[cfg(not(target_os = "illumos"))]
        let addr = SocketAddr::from_abstract_name(s)?;
        #[cfg(target_os = "illumos")]
        let addr = SocketAddr::from_pathname(format!(
            "{}/cosmic-panel-sec-{}",
            std::env::var("XDG_RUNTIME_DIR").unwrap_or_else(|_| "/tmp".into()),
            s
        ))?;
        // this also listens on the socket
        let listener = UnixListener::bind_addr(&addr)?;""")
    edit(f, """        let conn = UnixStream::connect_addr(&addr)?;
""", """        let conn = UnixStream::connect_addr(&addr)?;
        #[cfg(target_os = "illumos")]
        if let Some(p) = addr.as_pathname() {
            let _ = std::fs::remove_file(p); // both ends hold fds now
        }
""")
print("%s illumos source fixup: %s" % (app, " ".join(sorted(set(done))) or "none"), file=sys.stderr)
