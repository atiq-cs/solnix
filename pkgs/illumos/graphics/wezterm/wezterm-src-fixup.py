#!/usr/bin/env python3
# wezterm-src-fixup.py <srctree>: the solnix illumos source edits for WezTerm.  Run with the
# source tree as cwd, after the vendor dir is in place at ./vendor.
#
# Edits:
#
# 1. The Wayland-only X11 fallback.  solnix is X11-free (input.nix built libxkbcommon without
#    its -x11 variant, and the gate ships no xcb/Xlib headers), but WezTerm's `window` crate
#    compiles its X11 backend unconditionally on every unix-not-macos target (x11/xcb/
#    xkbcommon-x11/xcb-imdkit are non-optional; only `wayland` is a cargo feature).  We build
#    --features wayland and satisfy the X11 symbols with link-only stubs (wezterm-x11-stubs.sh),
#    but a daily-driver terminal must never ENTER the stubbed X11 path at runtime.
#    window/src/os/x_and_wayland.rs Connection::create_new() tries Wayland first and, on any
#    Wayland-init error, falls through to Connection::X11(XConnection::create_new()?).  That
#    fallback is the single runtime entry into the X11 backend (and the only place the
#    xcb-imdkit client is built).  This replaces it with a clean bail, so a Wayland failure
#    reports the missing display and exits instead of crashing in a stub.
#
# 2. lua-src (the bundled-Lua builder mlua-sys uses) panics "don't know how to build Lua for
#    x86_64-unknown-illumos": its target match has no illumos arm and no catch-all before the
#    panic.  illumos is POSIX, so add an arm defining LUA_USE_POSIX (no readline, which an
#    embedded Lua does not need).  The edit is in the vendored crate, so its
#    .cargo-checksum.json is re-stamped for cargo's offline verification.
#
# 3. Gate out the serial:// PTY domain on illumos.  WezTerm's serial-console support pulls the
#    serial 0.4 crate, which pulls ioctl-rs 0.1.6 and termios 0.2.2; neither has an illumos arm
#    (ioctl-rs has no solaris/illumos ioctl constants; termios 0.2.2 has no illumos termios ABI
#    os-module).  solnix wants WezTerm as a GUI terminal, not for the serial:// domain, so the
#    feature is gated off on illumos rather than porting those ABI-sensitive crates.  The LOCAL
#    shell pty (native_pty_system -> pty/src/unix.rs, openpty/forkpty) is INDEPENDENT of
#    pty/src/serial.rs and stays on every platform, so opening a shell in a tab still works.
#
# 14. The Wayland keymap must not abort on a missing Compose file.  WezTerm's
#    Keyboard::new_from_string / new_default build an xkb compose table with
#    xkb::compose::Table::new_from_locale and `?` its error.  On X11-free solnix xkbcommon
#    cannot find a Compose file for locale "C", so that call fails, the whole keymap build
#    returns Err, connection.rs logs-and-swallows it, keyboard_mapper stays None, and the next
#    keyboard event hits window/src/os/wayland/window.rs's .expect("no keymap") and aborts the
#    process (the panic crosses the C wl_keyboard callback).  A compose table only drives
#    dead-key / multi-key compose sequences, which a terminal does not need; its absence must
#    degrade, not fail.  So (a) on a compose-from-locale failure fall back to an empty compose
#    table (built from an empty buffer), keeping the compiled keymap, and (b) make the window
#    keyboard handler skip an event rather than panic if the mapper is somehow still absent.
#
# 15. Default to the WebGpu front_end.  WezTerm's OpenGL path (glium/GLES on Mesa) renders every
#    glyph as a solid block on Intel iris Mesa GLES: freetype's coverage is correct (ls-fonts
#    confirms) but glium's GL glyph-atlas round-trip binarizes it.  WebGpu (wgpu/anv Vulkan)
#    renders anti-aliased text.  Move #[default] from OpenGL to WebGpu; a user wezterm.lua can
#    still override it.
#
# 16. Make the pane-pty socketpair's SO_SNDBUF/SO_RCVBUF setsockopt non-fatal on illumos.
#    illumos rejects those on an AF_UNIX socketpair with EINVAL, which killed read_from_pane_pty
#    so the shell pty never opened.  The buffer sizing is an optimization; warn and continue.
#
# 17. The integrated-buttons MAXIMIZE button does nothing on COSMIC.  The button's click handler
#    (wezterm-gui mouseevent.rs) is a toggle: it reads self.window_state and sends unset_maximized
#    (restore) when it believes the window is already maximized, else set_maximized (maximize).
#    That state comes from the Wayland backend's xdg_toplevel.configure handler
#    (window/src/os/wayland/window.rs), which folds State::Maximized AND State::Tiled{Left,Right,
#    Top,Bottom} all into WindowState::MAXIMIZED.  COSMIC is a tiling compositor: it reports a
#    Tiled state for a normally-placed window, so wezterm thinks the (un-maximized) window is
#    already MAXIMIZED and the button sends unset_maximized -- a no-op.  Minimize and close work
#    because they do not read window_state.  (The maximize Wayland op itself is correct and wired
#    identically to the working minimize: maximize() -> set_maximized() -> toplevel.set_maximized;
#    the fault is the state misclassification, not a missing op.)  Fix: map ONLY State::Maximized
#    to WindowState::MAXIMIZED; tiled is not maximized, so it falls to the no-op catch-all.  A real
#    maximize still reports MAXIMIZED (State::Maximized wins even when sent with a Tiled state), so
#    the maximize/restore toggle round-trips.  Fixing the mapping (one place) keeps every reader of
#    window_state correct, not just the button.
#
# 18. Default window_decorations to INTEGRATED_BUTTONS|RESIZE.  COSMIC's server-side title bar
#    (window_decorations = "TITLE") renders oversized on this stack, so solnix uses WezTerm's own
#    integrated title bar + min/max/close buttons.  WezTerm's compiled default is TITLE|RESIZE;
#    change the WindowDecorations Default impl to INTEGRATED_BUTTONS|RESIZE so a fresh install with
#    no user wezterm.lua gets the correct title bar out of the box.  A user can still override it.
#
# 19. Size the integrated title-bar font like a native title bar.  The integrated title rendered
#    oversized because wezterm-font make_title_font_impl falls back to a per-platform system size
#    (compute_title_font) of 10pt on Windows but 12pt everywhere else, including illumos, when
#    window_frame.font_size is unset.  12pt bold is too large next to COSMIC's native chrome.
#    This is NOT a Wayland scale bug: the pixel size is font_size * dpi / 72, so it already scales
#    with DPI; only the point size default is wrong.  Add illumos to the Windows 10pt branch so
#    the title matches a native title bar at any DPI.  A user can override window_frame.font_size.
#
# Every anchor must match exactly once (FATAL otherwise), so an upstream change that moves it
# fails here rather than silently leaving the hazard in place.
import hashlib
import json
import os
import shutil
import sys

SRC = sys.argv[1]
FIXUPS = sys.argv[2] if len(sys.argv) > 2 else None


def edit(rel, old, new, want=1):
    """Replace `old` with `new` in SRC/rel; require exactly `want` occurrences."""
    p = os.path.join(SRC, rel)
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != want:
        sys.exit("FATAL: wezterm-src-fixup: %s has %d of anchor, want %d (upstream changed?)"
                 % (rel, n, want))
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print("wezterm-src-fixup %s: %d edit(s)" % (rel, want), file=sys.stderr)


def restamp(crate_rel, file_rel):
    """Re-stamp one file's sha256 in a vendored crate's .cargo-checksum.json after editing it."""
    crate = os.path.join(SRC, crate_rel)
    ck = os.path.join(crate, ".cargo-checksum.json")
    sums = json.load(open(ck, encoding="utf-8"))
    with open(os.path.join(crate, file_rel), "rb") as fh:
        sums["files"][file_rel] = hashlib.sha256(fh.read()).hexdigest()
    json.dump(sums, open(ck, "w", encoding="utf-8"))


# 1. The X11 fallback -> a clean Wayland-only error.
edit(
    "window/src/os/x_and_wayland.rs",
    "        Ok(Connection::X11(XConnection::create_new()?))\n    }",
    "        // solnix is Wayland-only and X11-free; the X11 backend is link-only stub\n"
    "        // scaffolding and must never run.  Fail loudly instead of falling back.\n"
    "        anyhow::bail!(\n"
    "            \"solnix WezTerm is built Wayland-only; could not connect to a Wayland \\\n"
    "             display (WAYLAND_DISPLAY={:?}).  The X11 backend is not available on \\\n"
    "             this platform.\",\n"
    "            std::env::var_os(\"WAYLAND_DISPLAY\")\n"
    "        )\n    }",
)

# 2. lua-src: add an illumos/solaris arm (LUA_USE_POSIX) before the catch-all panic.
edit(
    "vendor/lua-src/src/lib.rs",
    "            _ => panic!(\"don't know how to build Lua for {}\", target),",
    "            _ if target.contains(\"solaris\") || target.contains(\"illumos\") => {\n"
    "                config.define(\"LUA_USE_POSIX\", None);\n"
    "            }\n"
    "            _ => panic!(\"don't know how to build Lua for {}\", target),",
)
restamp("vendor/lua-src", "src/lib.rs")

# 3a. The serial crate dep becomes target-specific (dropped on illumos) in pty and mux.
SERIAL_DEP_OLD = "serial = \"0.4\"\n"
SERIAL_DEP_PTY = (
    "# serial:// domain: not on illumos (serial 0.4 -> ioctl-rs/termios-0.2.2 have no illumos ABI).\n"
    "[target.'cfg(not(target_os = \"illumos\"))'.dependencies]\n"
    "serial = \"0.4\"\n"
)
# pty's serial dep is the last [dependencies] entry, so a target section may follow it directly.
edit("pty/Cargo.toml", SERIAL_DEP_OLD, SERIAL_DEP_PTY)
# mux's serial dep sits mid-[dependencies], so drop the inline line and add a target section
# before the existing windows target section (a safe anchor) rather than splitting the table.
edit("mux/Cargo.toml", "serial = \"0.4\"\n", "")
edit(
    "mux/Cargo.toml",
    "[target.\"cfg(windows)\".dependencies]",
    "# serial:// domain: not on illumos (see pty/Cargo.toml and wezterm-src-fixup.py).\n"
    "[target.'cfg(not(target_os = \"illumos\"))'.dependencies]\n"
    "serial = \"0.4\"\n\n"
    "[target.\"cfg(windows)\".dependencies]",
)

# 3b. The serial PTY module is cfg'd out on illumos.
edit(
    "pty/src/lib.rs",
    "pub mod win;\n\npub mod serial;",
    "pub mod win;\n\n// The serial:// PTY backend is gated off on illumos; see wezterm-src-fixup.py.\n"
    "#[cfg(not(target_os = \"illumos\"))]\npub mod serial;",
)

# 3c. new_serial_domain: keep the signature so callers compile, but on illumos bail cleanly
#     (the serial crate is unavailable there).
edit(
    "mux/src/domain.rs",
    "    pub fn new_serial_domain(serial_domain: SerialDomain) -> anyhow::Result<Self> {\n"
    "        let port = serial_domain.port.as_ref().unwrap_or(&serial_domain.name);\n"
    "        let mut serial = portable_pty::serial::SerialTty::new(&port);\n"
    "        if let Some(baud) = serial_domain.baud {\n"
    "            serial.set_baud_rate(serial::BaudRate::from_speed(baud));\n"
    "        }\n"
    "        let pty_system = Box::new(serial);\n"
    "        Ok(Self::with_pty_system(&serial_domain.name, pty_system))\n"
    "    }",
    "    #[cfg(not(target_os = \"illumos\"))]\n"
    "    pub fn new_serial_domain(serial_domain: SerialDomain) -> anyhow::Result<Self> {\n"
    "        let port = serial_domain.port.as_ref().unwrap_or(&serial_domain.name);\n"
    "        let mut serial = portable_pty::serial::SerialTty::new(&port);\n"
    "        if let Some(baud) = serial_domain.baud {\n"
    "            serial.set_baud_rate(serial::BaudRate::from_speed(baud));\n"
    "        }\n"
    "        let pty_system = Box::new(serial);\n"
    "        Ok(Self::with_pty_system(&serial_domain.name, pty_system))\n"
    "    }\n\n"
    "    // solnix (illumos) gates out the serial:// domain; the serial crate is unavailable.\n"
    "    #[cfg(target_os = \"illumos\")]\n"
    "    pub fn new_serial_domain(_serial_domain: SerialDomain) -> anyhow::Result<Self> {\n"
    "        anyhow::bail!(\"the serial:// domain is not available on this platform (solnix/illumos)\")\n"
    "    }",
)


# 4. mac_address (via wezterm-blob-leases) gates its os module on linux/macos/freebsd/openbsd
#    only, so on illumos `mod os` is never defined and the os/internal imports fail.  Its unix
#    impl (src/linux.rs) uses nix::ifaddrs::getifaddrs, which supports illumos, so widen both
#    cfg lists to include illumos.  Two occurrences (the mod and the From<nix::Error> impl).
edit(
    "vendor/mac_address/src/lib.rs",
    "    target_os = \"freebsd\",\n    target_os = \"openbsd\"\n))",
    "    target_os = \"freebsd\",\n    target_os = \"openbsd\",\n    target_os = \"illumos\"\n))",
    want=2,
)
restamp("vendor/mac_address", "src/lib.rs")


# 5. mac_address also gates its `nix` dependency on the same four OSes in Cargo.toml, so the
#    widened code (edit 4) would reference a `nix` crate that is not a dependency on illumos.
#    Widen the nix dep's target cfg too.  nix supports illumos and is already vendored.
edit(
    "vendor/mac_address/Cargo.toml",
    'cfg(any(target_os = \\"linux\\", target_os = \\"macos\\", target_os = \\"freebsd\\", target_os = \\"openbsd\\"))',
    'cfg(any(target_os = \\"linux\\", target_os = \\"macos\\", target_os = \\"freebsd\\", target_os = \\"openbsd\\", target_os = \\"illumos\\"))',
)
restamp("vendor/mac_address", "Cargo.toml")


# 6. mac_address's iter/mod.rs gates `mod internal` on the same four OSes (the impl is the same
#    getifaddrs-based src/iter/linux.rs), so widen it to illumos too.
edit(
    "vendor/mac_address/src/iter/mod.rs",
    "    target_os = \"freebsd\",\n    target_os = \"openbsd\"\n))",
    "    target_os = \"freebsd\",\n    target_os = \"openbsd\",\n    target_os = \"illumos\"\n))",
)
restamp("vendor/mac_address", "src/iter/mod.rs")


# 7. time 0.3.31 fails to compile on rustc 1.99 (a type-inference change): the Box<_> element
#    type in parse_owned's collect cannot be inferred ("type annotations needed for Box<_>").
#    This is not illumos-specific (it fails on any platform with this rustc); the upstream fix
#    (time#636) annotates the slice element type.  Box<_> -> Box<[_]>.
edit(
    "vendor/time/src/format_description/parse/mod.rs",
    ".collect::<Result<Box<_>, _>>()?;",
    ".collect::<Result<Box<[_]>, _>>()?;",
)
restamp("vendor/time", "src/format_description/parse/mod.rs")


# 8. wayland-commons 0.29.5 uses nix's MsgFlags::MSG_CMSG_CLOEXEC, which nix does not define on
#    illumos (it is Linux/BSD only).  Build the recvmsg flags without it on illumos.
edit(
    "vendor/wayland-commons/src/socket.rs",
    '        let msg = socket::recvmsg::<()>(\n            self.fd,\n            &mut iov[..],\n            Some(&mut cmsg),\n            socket::MsgFlags::MSG_DONTWAIT\n                | socket::MsgFlags::MSG_CMSG_CLOEXEC\n                | socket::MsgFlags::MSG_NOSIGNAL,\n        )?;',
    '        // illumos\' nix has no MSG_CMSG_CLOEXEC (it is Linux/BSD only); build the recv\n        // flags without it there.  Received fds are then not auto-CLOEXEC, which a\n        // terminal tolerates (it does not exec across a wayland fd handoff).\n        #[cfg(not(target_os = "illumos"))]\n        let recv_flags = socket::MsgFlags::MSG_DONTWAIT\n            | socket::MsgFlags::MSG_CMSG_CLOEXEC\n            | socket::MsgFlags::MSG_NOSIGNAL;\n        #[cfg(target_os = "illumos")]\n        let recv_flags = socket::MsgFlags::MSG_DONTWAIT | socket::MsgFlags::MSG_NOSIGNAL;\n        let msg = socket::recvmsg::<()>(\n            self.fd,\n            &mut iov[..],\n            Some(&mut cmsg),\n            recv_flags,\n        )?;',
)
restamp("vendor/wayland-commons", "src/socket.rs")


# 9. zbus 3.14.1 get_unix_pid/get_unix_uid have per-OS arms (linux, the BSDs) but none for
#    illumos, so on illumos the function body is empty and the return type mismatches.  Add
#    illumos arms returning Ok(None) (peer creds optional; zbus still authenticates).
edit("vendor/zbus/src/raw/socket.rs", '    #[cfg(any(\n        target_os = "macos",\n        target_os = "ios",\n        target_os = "freebsd",\n        target_os = "dragonfly",\n        target_os = "openbsd",\n        target_os = "netbsd"\n    ))]\n    {\n        let _ = fd;\n        // FIXME\n        Ok(None)\n    }\n}', '    #[cfg(any(\n        target_os = "macos",\n        target_os = "ios",\n        target_os = "freebsd",\n        target_os = "dragonfly",\n        target_os = "openbsd",\n        target_os = "netbsd"\n    ))]\n    {\n        let _ = fd;\n        // FIXME\n        Ok(None)\n    }\n\n    // illumos: peer PID over getpeerucred is not wired here; zbus treats None as\n    // "unavailable" and still authenticates, so return None (as the BSD arm does).\n    #[cfg(target_os = "illumos")]\n    {\n        let _ = fd;\n        Ok(None)\n    }\n}')
edit("vendor/zbus/src/raw/socket.rs", '        nix::unistd::getpeereid(fd)\n            .map(|(uid, _)| Some(uid.into()))\n            .map_err(|e| e.into())\n    }\n}', '        nix::unistd::getpeereid(fd)\n            .map(|(uid, _)| Some(uid.into()))\n            .map_err(|e| e.into())\n    }\n\n    // illumos: see get_unix_pid; return None rather than depend on getpeereid here.\n    #[cfg(target_os = "illumos")]\n    {\n        let _ = fd;\n        Ok(None)\n    }\n}')
restamp("vendor/zbus", "src/raw/socket.rs")

# 10. starship-battery (via lua-api-crates/battery -> env-bootstrap) has no illumos platform
#     and compile_error!s on unknown OSes.  Drop in a stub illumos platform that reports no
#     batteries (WezTerm's battery status is an optional status-bar indicator) and add the
#     cfg_if arm.
_battery = os.path.join(SRC, "vendor/starship-battery")
if FIXUPS and os.path.isdir(_battery):
    shutil.copyfile(
        os.path.join(FIXUPS, "starship-battery-illumos.rs"),
        os.path.join(_battery, "src/platform/illumos.rs"),
    )
    edit("vendor/starship-battery/src/platform/mod.rs", '    } else {\n        compile_error!("Support for this target OS is not implemented yet!\\n \\\n            You may want to create an issue: https://github.com/svartalf/rust-battery/issues/new");\n    }', '    } else if #[cfg(target_os = "illumos")] {\n        mod illumos;\n\n        pub type Manager = illumos::StubManager;\n        pub type Iterator = illumos::StubIterator;\n        pub type Device = illumos::StubDevice;\n    } else {\n        compile_error!("Support for this target OS is not implemented yet!\\n \\\n            You may want to create an issue: https://github.com/svartalf/rust-battery/issues/new");\n    }')
    restamp("vendor/starship-battery", "src/platform/mod.rs")
    restamp("vendor/starship-battery", "src/platform/illumos.rs")


# 11. config::update_ulimit uses nix::sys::resource (getrlimit/setrlimit), whose nix module does
#     not compile on illumos (nix 0.26's resource.rs has no illumos arm, and RLIMIT_NPROC is not
#     an illumos resource).  Raising ulimits is best-effort, so make update_ulimit a no-op on
#     illumos by excluding it from both rlimit cfg blocks.
edit(
    "config/src/config.rs",
    "    pub fn update_ulimit(&self) -> anyhow::Result<()> {\n        #[cfg(unix)]\n        {\n            use nix::sys::resource::{getrlimit, rlim_t, setrlimit, Resource};\n            use std::convert::TryInto;\n\n            let (no_file_soft, no_file_hard) = getrlimit(Resource::RLIMIT_NOFILE)?;",
    "    pub fn update_ulimit(&self) -> anyhow::Result<()> {\n        // illumos: nix::sys::resource does not build there and raising ulimits is best-effort.\n        #[cfg(all(unix, not(target_os = \"illumos\")))]\n        {\n            use nix::sys::resource::{getrlimit, rlim_t, setrlimit, Resource};\n            use std::convert::TryInto;\n\n            let (no_file_soft, no_file_hard) = getrlimit(Resource::RLIMIT_NOFILE)?;",
)
edit(
    "config/src/config.rs",
    "        #[cfg(all(unix, not(target_os = \"macos\")))]\n        {\n            use nix::sys::resource::{getrlimit, rlim_t, setrlimit, Resource};\n            use std::convert::TryInto;\n\n            let (nproc_soft, nproc_hard) = getrlimit(Resource::RLIMIT_NPROC)?;",
    "        #[cfg(all(unix, not(target_os = \"macos\"), not(target_os = \"illumos\")))]\n        {\n            use nix::sys::resource::{getrlimit, rlim_t, setrlimit, Resource};\n            use std::convert::TryInto;\n\n            let (nproc_soft, nproc_hard) = getrlimit(Resource::RLIMIT_NPROC)?;",
)


# 12. config/src/lua.rs make_lua_context fails on rustc 1.99 "this function depends on never type
#     fallback being ()": the package.searchers chunk is eval'd with its result discarded, so the
#     type cannot be inferred.  Annotate the eval as () (not illumos-specific; a rustc-2024
#     never-type change).
edit(
    "config/src/lua.rs",
    "        .set_name(\"=searcher\")\n        .eval()\n        .context(\"replace package.searchers\")?;",
    "        .set_name(\"=searcher\")\n        .eval::<()>()\n        .context(\"replace package.searchers\")?;",
)

# 14a. The xkb compose table is optional (it only drives compose/dead-key sequences): on a
#      from-locale failure, fall back to an empty compose table so the compiled keymap still
#      yields a working Keyboard instead of failing the whole mapper.  The same three-line block
#      appears in Keyboard::new_from_string and Keyboard::new_default (and a third keyboard
#      constructor), so replace all occurrences.
edit(
    "window/src/os/x11/keyboard.rs",
    "        let table =\n"
    "            xkb::compose::Table::new_from_locale(&context, locale, xkb::compose::COMPILE_NO_FLAGS)\n"
    "                .map_err(|_| anyhow!(\"Failed to acquire compose table from locale\"))?;",
    "        // solnix is X11-free, so xkbcommon finds no Compose file for some locales (e.g. \"C\").\n"
    "        // A compose table only drives dead-key / multi-key sequences a terminal does not need,\n"
    "        // so fall back to an empty compose table rather than failing the whole keymap.\n"
    "        let table = xkb::compose::Table::new_from_locale(\n"
    "            &context,\n"
    "            locale,\n"
    "            xkb::compose::COMPILE_NO_FLAGS,\n"
    "        )\n"
    "        .or_else(|_| {\n"
    "            xkb::compose::Table::new_from_buffer(\n"
    "                &context,\n"
    "                &b\"\"[..],\n"
    "                \"C\",\n"
    "                xkb::compose::FORMAT_TEXT_V1,\n"
    "                xkb::compose::COMPILE_NO_FLAGS,\n"
    "            )\n"
    "        })\n"
    "        .map_err(|_| anyhow!(\"Failed to acquire compose table from locale\"))?;",
    want=3,
)

# 14b. A keyboard event must never abort the terminal: if keyboard_mapper is still None (a future
#      keymap-step failure), skip the event with a warning instead of .expect()-panicking across
#      the C wl_keyboard callback.
edit(
    "window/src/os/wayland/window.rs",
    "        let mut mapper = conn.keyboard_mapper.borrow_mut();\n"
    "        let mapper = mapper.as_mut().expect(\"no keymap\");",
    "        let mut mapper = conn.keyboard_mapper.borrow_mut();\n"
    "        // No keymap installed (e.g. the compositor keymap failed to build): drop the event\n"
    "        // rather than panic, which would abort across the C wl_keyboard callback.\n"
    "        let mapper = match mapper.as_mut() {\n"
    "            Some(mapper) => mapper,\n"
    "            None => {\n"
    "                log::warn!(\"no keymap installed; ignoring keyboard event\");\n"
    "                return;\n"
    "            }\n"
    "        };",
)

# 13. deps/fontconfig/build.rs relies on a pkg_config probe that cargo's cross detection
#     refuses on illumos (so -lfontconfig is dropped and wezterm_font's Fc* symbols are
#     undefined at link).  Add an explicit fallback that links fontconfig from the store lib
#     dir the builder passes in WEZTERM_FONTCONFIG_LIB.
edit("deps/fontconfig/build.rs", '    } else {\n        // deliberately not erroring out here as fontconfig is an\n        // optional dependency that can be activated in test builds.\n        // I don\'t like this but don\'t want to solve this right now.\n        // panic!("no fontconfig");\n    }\n}', '    } else if let Ok(libdir) = std::env::var("WEZTERM_FONTCONFIG_LIB") {\n        // solnix: cargo\'s cross detection makes the pkg_config probe above refuse to run, so\n        // link fontconfig explicitly from the store lib dir the builder provides.\n        println!("cargo:rustc-link-search=native={}", libdir);\n        println!("cargo:rustc-link-lib=fontconfig");\n    } else {\n        // deliberately not erroring out here as fontconfig is an\n        // optional dependency that can be activated in test builds.\n        // I don\'t like this but don\'t want to solve this right now.\n        // panic!("no fontconfig");\n    }\n}')


# 15. Default to the WebGpu front_end, not OpenGL.  WezTerm's OpenGL path (glium = GL ES over
#     EGL on Mesa) renders every glyph as a SOLID block on lixi's Intel iris Mesa GLES: freetype
#     rasterizes correct grayscale anti-aliased coverage (confirmed with
#     `wezterm ls-fonts --text E --rasterize-ascii`, which reads the in-memory CPU glyph bitmap
#     and shows a proper graded 'E'), but glium's GL glyph-atlas round-trip loses it -- the
#     rendered coverage comes back strictly BINARY (every pixel full foreground or full
#     background, no gradient), on BOTH the iris hardware driver AND Mesa llvmpipe
#     (front_end = "Software" is still the glium GL path with LIBGL_ALWAYS_SOFTWARE=1).  The
#     WebGpu front_end (wgpu over the Intel anv Vulkan driver, with its own WGSL shaders and
#     texture path, bypassing glium) renders readable anti-aliased text on the same machine.
#     So make WebGpu the compiled-in default; a user can still override it in their own
#     wezterm.lua (`front_end = "OpenGL"`).  Move the `#[default]` attribute from OpenGL to
#     WebGpu on the FrontEndSelection enum.
edit(
    "config/src/frontend.rs",
    "    #[default]\n"
    "    OpenGL,\n"
    "    WebGpu,",
    "    OpenGL,\n"
    "    // solnix default: glium's GL glyph atlas renders binary (solid-block) glyphs on Intel\n"
    "    // iris Mesa GLES; WebGpu (wgpu/anv Vulkan) renders anti-aliased text.  See\n"
    "    // wezterm-src-fixup.py edit 15.  Overridable in a user wezterm.lua.\n"
    "    #[default]\n"
    "    WebGpu,",
)


# 16. The pane PTY reader must not die when setsockopt(SO_SNDBUF/SO_RCVBUF) fails.  mux/src/lib.rs
#     allocate_socketpair() sets a larger send/recv buffer on the AF_UNIX socketpair that carries
#     a pane's pty output.  illumos rejects setsockopt(SO_SNDBUF) (and SO_RCVBUF) on a Unix-domain
#     socketpair with EINVAL (errno 22), unlike Linux.  The `?` there made that EINVAL fatal, so
#     allocate_socketpair returned Err, read_from_pane_pty bailed, and the pane showed
#     "Unable to allocate a socketpair: SO_SNDBUF: setsockopt: Invalid argument" instead of a
#     shell prompt -- the PTY never came up.  The buffer sizing is an optimization, not a
#     correctness requirement, so on illumos warn and keep the default socket buffers rather
#     than failing.  Other platforms keep the strict behaviour.
edit(
    "mux/src/lib.rs",
    "fn allocate_socketpair() -> anyhow::Result<(FileDescriptor, FileDescriptor)> {\n"
    "    let (mut tx, mut rx) = socketpair().context(\"socketpair\")?;\n"
    "    set_socket_buffer(&mut tx, SO_SNDBUF, BUFSIZE).context(\"SO_SNDBUF\")?;\n"
    "    set_socket_buffer(&mut rx, SO_RCVBUF, BUFSIZE).context(\"SO_RCVBUF\")?;\n"
    "    Ok((tx, rx))\n"
    "}",
    "fn allocate_socketpair() -> anyhow::Result<(FileDescriptor, FileDescriptor)> {\n"
    "    let (mut tx, mut rx) = socketpair().context(\"socketpair\")?;\n"
    "    // illumos rejects setsockopt(SO_SNDBUF/SO_RCVBUF) on an AF_UNIX socketpair with EINVAL;\n"
    "    // the larger buffers are an optimization, not a correctness requirement, so a failure\n"
    "    // there must not sink the pane's pty.  Warn and keep the default buffer sizes.\n"
    "    #[cfg(target_os = \"illumos\")]\n"
    "    {\n"
    "        if let Err(err) = set_socket_buffer(&mut tx, SO_SNDBUF, BUFSIZE) {\n"
    "            log::warn!(\"SO_SNDBUF not set on socketpair (illumos): {err:#}; using default\");\n"
    "        }\n"
    "        if let Err(err) = set_socket_buffer(&mut rx, SO_RCVBUF, BUFSIZE) {\n"
    "            log::warn!(\"SO_RCVBUF not set on socketpair (illumos): {err:#}; using default\");\n"
    "        }\n"
    "    }\n"
    "    #[cfg(not(target_os = \"illumos\"))]\n"
    "    {\n"
    "        set_socket_buffer(&mut tx, SO_SNDBUF, BUFSIZE).context(\"SO_SNDBUF\")?;\n"
    "        set_socket_buffer(&mut rx, SO_RCVBUF, BUFSIZE).context(\"SO_RCVBUF\")?;\n"
    "    }\n"
    "    Ok((tx, rx))\n"
    "}",
)


# 17. The integrated MAXIMIZE button is a no-op on COSMIC because the Wayland configure handler
#     conflates tiled with maximized.  COSMIC (a tiling compositor) sends a State::Tiled* in
#     xdg_toplevel.configure for a normally-placed window; this handler mapped every Tiled* state
#     (and Maximized) to WindowState::MAXIMIZED, so wezterm believed the window was already
#     maximized and the button sent unset_maximized (a visible no-op) instead of set_maximized.
#     Map ONLY State::Maximized to MAXIMIZED and let the Tiled* states fall to the catch-all, so
#     window_state reflects the real xdg maximized state and the button's maximize/restore toggle
#     works.  A genuine maximize still carries State::Maximized (which wins even if a Tiled state
#     is also present), so the restore-on-second-click half of the toggle is unaffected.
edit(
    "window/src/os/wayland/window.rs",
    "                        State::Maximized\n"
    "                        | State::TiledLeft\n"
    "                        | State::TiledRight\n"
    "                        | State::TiledTop\n"
    "                        | State::TiledBottom => {\n"
    "                            state |= WindowState::MAXIMIZED;\n"
    "                        }",
    "                        // solnix: map ONLY a real Maximized state to WindowState::MAXIMIZED.\n"
    "                        // COSMIC is a tiling compositor and sends a Tiled* state for a\n"
    "                        // normally-placed window; folding Tiled* into MAXIMIZED made the\n"
    "                        // integrated maximize button's toggle read \"already maximized\" and\n"
    "                        // send unset_maximized (a no-op).  Tiled is not maximized, so let the\n"
    "                        // Tiled* states fall to the catch-all below.  A genuine maximize still\n"
    "                        // carries State::Maximized, which sets the bit here.\n"
    "                        State::Maximized => {\n"
    "                            state |= WindowState::MAXIMIZED;\n"
    "                        }",
)


# 18. Default window_decorations to INTEGRATED_BUTTONS|RESIZE (compiled default is TITLE|RESIZE).
#     solnix uses WezTerm's own integrated title bar because COSMIC's server-side title renders
#     oversized on this stack.  Change the WindowDecorations Default impl so a fresh install with
#     no user wezterm.lua gets the integrated title bar; a user can still override it.
edit(
    "wezterm-input-types/src/lib.rs",
    "impl Default for WindowDecorations {\n"
    "    fn default() -> Self {\n"
    "        WindowDecorations::TITLE | WindowDecorations::RESIZE\n"
    "    }\n"
    "}",
    "impl Default for WindowDecorations {\n"
    "    fn default() -> Self {\n"
    "        // solnix default: COSMIC's server-side title renders oversized on this stack, so use\n"
    "        // WezTerm's integrated title bar with its own min/max/close buttons.  Overridable in a\n"
    "        // user wezterm.lua (window_decorations = \"TITLE|RESIZE\").\n"
    "        WindowDecorations::INTEGRATED_BUTTONS | WindowDecorations::RESIZE\n"
    "    }\n"
    "}",
)


# 19. Size the integrated title-bar font like a native title bar.  make_title_font_impl falls back
#     to compute_title_font's system size when window_frame.font_size is unset, which is 10pt on
#     Windows but 12pt on every other platform, including illumos -- too large next to COSMIC's
#     native chrome.  This is a point-size default, not a Wayland scale bug: the rendered pixel
#     size is font_size * dpi / 72, so it already scales with DPI.  Add illumos to the 10pt branch.
edit(
    "wezterm-font/src/lib.rs",
    "        let font_size = if cfg!(windows) { 10. } else { 12. };",
    "        // solnix: match a native title bar; the non-Windows 12pt default is too large next to\n"
    "        // COSMIC's chrome on the integrated title bar.  Still DPI-scaled (pixel_size uses dpi).\n"
    "        let font_size = if cfg!(windows) || cfg!(target_os = \"illumos\") { 10. } else { 12. };",
)
