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


# 15. The glyph atlas must be a LINEAR RGBA8 texture, not GL_SRGB8_ALPHA8, on this platform.
#     WezTerm's glyph/color atlas is a glium SrgbTexture2d (SrgbFormat::U8U8U8U8 -> internal
#     format GL_SRGB8_ALPHA8).  WezTerm rasterizes grayscale text so the glyph COVERAGE lives in
#     the texel's alpha channel (linear), and the fragment shader reads colorMask.a for coverage;
#     the RGB channels carry the same coverage sRGB-encoded so an sRGB texture decodes them back.
#     On lixi's Intel iris Mesa GLES path, sampling an SRGB8_ALPHA8 texture distorts the sampled
#     value: intermediate alpha (anti-aliased glyph coverage) saturates toward 1.0, so every glyph
#     renders as a solid full-coverage quad while the solid cursor sprite (alpha 0xff) and the
#     IS_SOLID_COLOR cell backgrounds (which never sample the atlas) render correctly.  WezTerm's
#     own shader already carries an "On Intel hardware/drivers we recompute the alpha" workaround
#     for the IS_GRAY_SCALE path (upstream issue #1180), so Intel sRGB-sampling weirdness on this
#     atlas is a known class; here it hits the normal glyph path, which has no such compensation.
#     A runtime probe on lixi confirmed the whole SAMPLE is wrong (forcing the dual-source
#     subpixel path, which reads the sampled colorMask instead of color.a, was still solid), so a
#     shader channel change cannot fix it -- the sRGB sampler itself must be taken out of the glyph
#     path.
#
#     Fix: allocate the glium atlas as a LINEAR Texture2d (UncompressedFloatFormat::U8U8U8U8 ->
#     GL_RGBA8), so the sampler returns the true texel bytes.  The coverage paths (IS_GLYPH,
#     IS_GRAY_SCALE) read the alpha byte (already linear) and now sample correctly.  The two paths
#     that treat the atlas RGB as COLOR (IS_COLOR_EMOJI, IS_BG_IMAGE) relied on the sRGB texture's
#     automatic sRGB->linear decode on sample; a linear texture does not decode, so apply the
#     decode explicitly in the shader for exactly those two paths.  Text (which reads only alpha)
#     needs no shader change.  This mirrors how the data is stored (RGB sRGB-encoded, A linear) and
#     keeps emoji / background-image colors correct.

# 15a. Allocate the glium glyph atlas as a linear RGBA8 texture instead of an sRGB texture.
edit(
    "wezterm-gui/src/renderstate.rs",
    "                use crate::glium::texture::SrgbTexture2d;\n"
    "                let surface: Rc<dyn Texture2d> = Rc::new(SrgbTexture2d::empty_with_format(\n"
    "                    context,\n"
    "                    glium::texture::SrgbFormat::U8U8U8U8,\n"
    "                    glium::texture::MipmapsOption::NoMipmap,\n"
    "                    size as u32,\n"
    "                    size as u32,\n"
    "                )?);",
    "                // solnix: a LINEAR RGBA8 atlas, not GL_SRGB8_ALPHA8.  Intel iris Mesa GLES\n"
    "                // distorts the alpha of an sRGB texture (anti-aliased glyph coverage\n"
    "                // saturates to 1.0 -> solid blocks); a linear texture samples the true\n"
    "                // bytes.  The shader applies the sRGB->linear decode for the color paths\n"
    "                // that the sRGB texture used to do automatically (see glyph-frag.glsl).\n"
    "                use crate::glium::texture::Texture2d as GliumTexture2d;\n"
    "                let surface: Rc<dyn Texture2d> = Rc::new(GliumTexture2d::empty_with_format(\n"
    "                    context,\n"
    "                    glium::texture::UncompressedFloatFormat::U8U8U8U8,\n"
    "                    glium::texture::MipmapsOption::NoMipmap,\n"
    "                    size as u32,\n"
    "                    size as u32,\n"
    "                )?);",
)

# 15b. Implement the window-crate Texture2d trait for glium's linear Texture2d (the sRGB impl
#      stays for any other user).  Same body as the SrgbTexture2d impl, just the glium type.
edit(
    "window/src/bitmaps/mod.rs",
    "use glium::texture::SrgbTexture2d;\n"
    "use std::cell::RefCell;",
    "use glium::texture::SrgbTexture2d;\n"
    "use glium::texture::Texture2d as GliumTexture2d;\n"
    "use std::cell::RefCell;",
)
edit(
    "window/src/bitmaps/mod.rs",
    "    fn width(&self) -> usize {\n"
    "        SrgbTexture2d::width(self) as usize\n"
    "    }\n"
    "\n"
    "    fn height(&self) -> usize {\n"
    "        SrgbTexture2d::height(self) as usize\n"
    "    }\n"
    "}",
    "    fn width(&self) -> usize {\n"
    "        SrgbTexture2d::width(self) as usize\n"
    "    }\n"
    "\n"
    "    fn height(&self) -> usize {\n"
    "        SrgbTexture2d::height(self) as usize\n"
    "    }\n"
    "}\n"
    "\n"
    "// solnix: the glyph atlas is a LINEAR glium Texture2d (see renderstate.rs); the same\n"
    "// upload path as the sRGB impl above, just the linear texture type.\n"
    "impl Texture2d for GliumTexture2d {\n"
    "    fn write(&self, rect: Rect, im: &dyn BitmapImage) {\n"
    "        let (im_width, im_height) = im.image_dimensions();\n"
    "\n"
    "        let source = glium::texture::RawImage2d {\n"
    "            data: std::borrow::Cow::Borrowed(im.pixels()),\n"
    "            width: im_width as u32,\n"
    "            height: im_height as u32,\n"
    "            format: glium::texture::ClientFormat::U8U8U8U8,\n"
    "        };\n"
    "\n"
    "        GliumTexture2d::write(\n"
    "            self,\n"
    "            glium::Rect {\n"
    "                left: rect.min_x() as u32,\n"
    "                bottom: rect.min_y() as u32,\n"
    "                width: rect.size.width as u32,\n"
    "                height: rect.size.height as u32,\n"
    "            },\n"
    "            source,\n"
    "        )\n"
    "    }\n"
    "\n"
    "    fn read(&self, _rect: Rect, _im: &mut dyn BitmapImage) {\n"
    "        unimplemented!();\n"
    "    }\n"
    "\n"
    "    fn width(&self) -> usize {\n"
    "        GliumTexture2d::width(self) as usize\n"
    "    }\n"
    "\n"
    "    fn height(&self) -> usize {\n"
    "        GliumTexture2d::height(self) as usize\n"
    "    }\n"
    "}",
)

# 15c. The atlas no longer auto-decodes sRGB on sample, so apply the sRGB->linear decode in the
#      shader for the two paths that read the atlas RGB as COLOR: IS_COLOR_EMOJI (full-color
#      glyph) and IS_BG_IMAGE (background image).  Add a to_linear() inverse of the existing
#      to_srgb().  Text paths read only the (linear) alpha and are unchanged.
edit(
    "wezterm-gui/src/glyph-frag.glsl",
    "vec4 to_srgb(vec4 linearRGB)\n"
    "{\n"
    "  bvec3 cutoff = lessThan(linearRGB.rgb, vec3(0.0031308));\n"
    "  vec3 higher = vec3(1.055)*pow(linearRGB.rgb, vec3(1.0/2.4)) - vec3(0.055);\n"
    "  vec3 lower = linearRGB.rgb * vec3(12.92);\n"
    "\n"
    "  return vec4(mix(higher, lower, cutoff), linearRGB.a);\n"
    "}",
    "vec4 to_srgb(vec4 linearRGB)\n"
    "{\n"
    "  bvec3 cutoff = lessThan(linearRGB.rgb, vec3(0.0031308));\n"
    "  vec3 higher = vec3(1.055)*pow(linearRGB.rgb, vec3(1.0/2.4)) - vec3(0.055);\n"
    "  vec3 lower = linearRGB.rgb * vec3(12.92);\n"
    "\n"
    "  return vec4(mix(higher, lower, cutoff), linearRGB.a);\n"
    "}\n"
    "\n"
    "// solnix: the glyph/color atlas is a LINEAR RGBA8 texture (not sRGB; see renderstate.rs),\n"
    "// so the sampler no longer decodes sRGB->linear automatically.  Decode here for the paths\n"
    "// that read the atlas RGB as colour (color emoji, background image).  Inverse of to_srgb;\n"
    "// alpha passes through unchanged.\n"
    "vec4 from_srgb(vec4 srgb)\n"
    "{\n"
    "  bvec3 cutoff = lessThan(srgb.rgb, vec3(0.04045));\n"
    "  vec3 higher = pow((srgb.rgb + vec3(0.055)) / vec3(1.055), vec3(2.4));\n"
    "  vec3 lower = srgb.rgb / vec3(12.92);\n"
    "\n"
    "  return vec4(mix(higher, lower, cutoff), srgb.a);\n"
    "}",
)
# IS_COLOR_EMOJI: the full-colour glyph texel RGB is sRGB-encoded; decode it now.
edit(
    "wezterm-gui/src/glyph-frag.glsl",
    "    // the texture is full color info (eg: color emoji glyph)\n"
    "    color = texture(atlas_nearest_sampler, o_tex);\n"
    "    // this is the alpha\n"
    "    colorMask = color.aaaa;",
    "    // the texture is full color info (eg: color emoji glyph)\n"
    "    color = texture(atlas_nearest_sampler, o_tex);\n"
    "    // solnix: linear atlas, so decode the sRGB-encoded colour RGB explicitly.\n"
    "    color = from_srgb(color);\n"
    "    // this is the alpha\n"
    "    colorMask = color.aaaa;",
)
# IS_BG_IMAGE: the background-image texel RGB is sRGB-encoded; decode it now.
edit(
    "wezterm-gui/src/glyph-frag.glsl",
    "    // The window background attachment\n"
    "    color = texture(atlas_linear_sampler, o_tex);\n"
    "    // Apply window_background_image_opacity to the background image",
    "    // The window background attachment\n"
    "    color = texture(atlas_linear_sampler, o_tex);\n"
    "    // solnix: linear atlas, so decode the sRGB-encoded image RGB explicitly.\n"
    "    color = from_srgb(color);\n"
    "    // Apply window_background_image_opacity to the background image",
)

# 15d. The glium painter downcasts the atlas back to its concrete texture type to build the
#      glium sampler.  call_draw_glium (wezterm-gui/src/termwindow/render/draw.rs) does
#      `tex.downcast_ref::<SrgbTexture2d>().unwrap()`.  Edit 15a made the atlas a linear
#      glium Texture2d, so the downcast to SrgbTexture2d now returns None and the unwrap panics
#      at the first paint (draw.rs:157), before any window shows.  Point the downcast at the
#      linear Texture2d so it resolves and the painter binds the real atlas.  glium generates
#      the AsUniformValue impl for Sampler<Texture2d> exactly as for Sampler<SrgbTexture2d>, so
#      the downstream Sampler::new / uniforms.add code is unchanged.
edit(
    "wezterm-gui/src/termwindow/render/draw.rs",
    "        use window::glium::texture::SrgbTexture2d;\n"
    "\n"
    "        let gl_state = self.render_state.as_ref().unwrap();\n"
    "        let tex = gl_state.glyph_cache.borrow().atlas.texture();\n"
    "        let tex = tex.downcast_ref::<SrgbTexture2d>().unwrap();",
    "        // solnix: the glyph atlas is a LINEAR glium Texture2d (see renderstate.rs edit\n"
    "        // 15a), not an SrgbTexture2d, so the painter downcasts to the linear type.  The\n"
    "        // old SrgbTexture2d downcast returned None here and panicked at the first paint.\n"
    "        use window::glium::texture::Texture2d as GliumTexture2d;\n"
    "\n"
    "        let gl_state = self.render_state.as_ref().unwrap();\n"
    "        let tex = gl_state.glyph_cache.borrow().atlas.texture();\n"
    "        let tex = tex.downcast_ref::<GliumTexture2d>().unwrap();",
)
