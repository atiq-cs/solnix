#!/usr/bin/env python3
"""zed-scap-illumos.py <vendordir> -- add an unsupported-capture branch to the vendored
zed-scap crate (screen capture) so it compiles on illumos and every other target that is not
macos/windows/linux/freebsd.

zed-scap (github.com/zed-industries/scap @ 4afea48c, version 0.0.8-zed, MIT) implements screen
capture for exactly three platform families: macos, windows, and the "any(linux, freebsd)" unix
path.  Nine public functions select their body with a chain of #[cfg(target_os = ...)] arms that
covers only those three.  On illumos no arm matches, so each body is empty and the function
implicitly returns () where its signature wants a real type -- nine E0308 "mismatched types".

Screen capture is not essential to run the editor: gpui's screen-capture feature is used by the
collab screen-share path, which illumos does not need.  So each function gets a catch-all arm
`#[cfg(not(any(target_os = "macos", target_os = "windows", target_os = "linux", target_os =
"freebsd")))]` returning the honest "unsupported" value for its type:

  get_output_frame_size -> [0, 0]            (no frame; same as linux's TODO default)
  Engine::new           -> Err(..)           (no capture backend on this OS)
  get_all_targets       -> Ok(Vec::new())    (nothing capturable)
  get_scale_factor      -> 1.0               (identity)
  get_main_display      -> Err(..)           (no display enumeration)
  get_target_dimensions -> (0, 0)            (unknown)
  has_permission        -> false             (no capture, so no permission)
  request_permission    -> false             (cannot grant what does not exist)
  is_supported          -> false             (honest: scap is unsupported here)

Returning Err from Engine::new and get_main_display avoids constructing Engine and Display, whose
fields are themselves cfg-gated to the four handled OSes (on illumos Engine = {options, target}
and Display = {id, title}); a value return would need platform-specific field initialisers.

The catch-all `not(any(...))` shape, rather than an illumos-only arm, is deliberate: it is the
same fix upstream should take to compile on *any* unhandled target (illumos, NetBSD, OpenBSD,
Solaris, ...) with no change to the three supported platforms.  The companion upstream patch uses
exactly these arms.

Each edit asserts its anchor is present exactly as expected and dies otherwise, so a scap bump
that moves an anchor breaks the build loudly rather than silently skipping a function.  scap is a
VENDORED crate, so the caller (zed-build.sh) re-stamps its .cargo-checksum.json after this runs.
"""
import sys

VENDOR = sys.argv[1]
CRATE = f"{VENDOR}/zed-scap"

# The catch-all cfg: every target that is not one of scap's three handled families.
CATCHALL = ('#[cfg(not(any(target_os = "macos", target_os = "windows", '
            'target_os = "linux", target_os = "freebsd")))]')


def edit(path, old, new, count=1):
    """Replace exactly `count` occurrences of `old` with `new` in CRATE/path, or die."""
    p = f"{CRATE}/{path}"
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != count:
        sys.exit(f"FATAL: zed-scap-illumos anchor in {path} found {n} times "
                 f"(want {count}): {old[:70]!r}")
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print(f"zed-scap-illumos {path}: {count} edit(s)", file=sys.stderr)


# --- src/capturer/engine/mod.rs -------------------------------------------------------------
# get_output_frame_size: no capture backend, so no real frame; [0, 0] matches linux's own TODO
# default.
edit("src/capturer/engine/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    {\n'
     '        // TODO: How to calculate this on Linux?\n'
     '        return [0, 0];\n'
     '    }\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    {\n'
     '        // TODO: How to calculate this on Linux?\n'
     '        return [0, 0];\n'
     '    }\n'
     '\n'
     '    // No capture backend on this OS: report an empty frame size.\n'
     '    ' + CATCHALL + '\n'
     '    {\n'
     '        [0, 0]\n'
     '    }\n'
     '}')

# Engine::new: no backend, so refuse with a clear error rather than build an Engine whose
# platform fields do not exist on this OS.
edit("src/capturer/engine/mod.rs",
     '        #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '        {\n'
     '            use linux::LinuxCapturerImpl;\n'
     '            let linux = linux::create_capturer(&options, tx)?;\n'
     '            let target = linux.imp.target().cloned();\n'
     '            Ok(Engine {\n'
     '                linux,\n'
     '                options: (*options).clone(),\n'
     '                target,\n'
     '            })\n'
     '        }\n'
     '    }',
     '        #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '        {\n'
     '            use linux::LinuxCapturerImpl;\n'
     '            let linux = linux::create_capturer(&options, tx)?;\n'
     '            let target = linux.imp.target().cloned();\n'
     '            Ok(Engine {\n'
     '                linux,\n'
     '                options: (*options).clone(),\n'
     '                target,\n'
     '            })\n'
     '        }\n'
     '\n'
     '        // No capture backend on this OS.\n'
     '        ' + CATCHALL + '\n'
     '        {\n'
     '            let _ = tx;\n'
     '            anyhow::bail!("screen capture is not supported on this platform")\n'
     '        }\n'
     '    }')

# --- src/targets/mod.rs ---------------------------------------------------------------------
# Display.width / Display.height are gated to any(linux, freebsd, windows); add illumos+solaris
# so the Display struct on these targets carries the same fields.  gpui's
# scap_screen_capture.rs reads display.width/height on the (widened) freebsd screen-capture path
# that illumos now joins, so without this the gpui crate fails E0609 "no field width/height on
# zed_scap::Display".  The fields are never populated at runtime (get_main_display returns Err
# and get_all_targets returns empty on this OS), so they only need to exist for the type to
# compile.  x_offset/y_offset (gated any(linux, freebsd)) are left alone: gpui does not read them.
edit("src/targets/mod.rs",
     '#[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "windows"))]',
     '#[cfg(any(target_os = "linux", target_os = "freebsd", target_os = "windows", '
     'target_os = "illumos", target_os = "solaris"))]',
     count=2)

# get_all_targets: nothing is capturable, so an empty list.
edit("src/targets/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_all_targets();\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_all_targets();\n'
     '\n'
     '    // No capture backend on this OS: nothing is capturable.\n'
     '    ' + CATCHALL + '\n'
     '    return Ok(Vec::new());\n'
     '}')

# get_scale_factor: identity scale when there is no display backend.
edit("src/targets/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return 1.0;\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return 1.0;\n'
     '\n'
     '    // No display backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    return 1.0;\n'
     '}')

# get_main_display: no display enumeration, so refuse with a clear error (Display's fields are
# cfg-gated to the handled OSes, so there is nothing to construct here).
edit("src/targets/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_main_display();\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_main_display();\n'
     '\n'
     '    // No display backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    anyhow::bail!("screen capture is not supported on this platform");\n'
     '}')

# get_target_dimensions: unknown dimensions when there is no backend.
edit("src/targets/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_target_dimensions(target);\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::get_target_dimensions(target);\n'
     '\n'
     '    // No capture backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    return (0, 0);\n'
     '}')

# --- src/utils/mod.rs -----------------------------------------------------------------------
# has_permission / request_permission / is_supported: scap has no backend here, so report it
# honestly as unsupported (false) rather than claiming a permission that cannot capture anything.
edit("src/utils/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return true;\n'
     '}\n'
     '\n'
     '/// Prompts user',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return true;\n'
     '\n'
     '    // No capture backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    return false;\n'
     '}\n'
     '\n'
     '/// Prompts user')

edit("src/utils/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return true;\n'
     '}\n'
     '\n'
     '/// Checks if scap is supported',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return true;\n'
     '\n'
     '    // No capture backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    return false;\n'
     '}\n'
     '\n'
     '/// Checks if scap is supported')

edit("src/utils/mod.rs",
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::is_supported();\n'
     '}',
     '    #[cfg(any(target_os = "linux", target_os = "freebsd"))]\n'
     '    return linux::is_supported();\n'
     '\n'
     '    // No capture backend on this OS.\n'
     '    ' + CATCHALL + '\n'
     '    return false;\n'
     '}')

print("zed-scap-illumos applied (9 functions)", file=sys.stderr)
