// xcb-imdkit stub crate (solnix, wezterm1) -- a pure-Rust, no-op replacement for the real
// wez/xcb-imdkit-rs git crate that WezTerm's `window` crate depends on for X11 input-method
// support.
//
// WHY: the real xcb-imdkit-rs compiles a bundled C library (deps/xcb-imdkit/src/*.c) and links
// libxcb + libxcb-util.  solnix is X11-free (no xcb/Xlib headers in the gate, libxkbcommon
// built without -x11), so that C cannot build here.  The `window` crate only ever constructs
// an ImeClient inside XConnection::create_new(), which on solnix is unreachable (the Wayland-
// only fallback in x_and_wayland.rs is patched to bail before it; see wezterm-src-fixup.py).
// So every method here is dead code at runtime; it exists only to satisfy the compiler and
// linker.  Each method that could in principle run panics loudly rather than returning a
// plausible-but-wrong value, so any future change that reaches it fails immediately instead
// of corrupting IME state.
//
// This replaces the git crate wholesale in the cargo vendor dir (see wezterm-build.sh), which
// is deterministic and survives `nix-build --check`: the source is these fixed files, stamped
// into the vendor FOD, not a one-off edit.

use bitflags::bitflags;
use std::pin::Pin;
use xcb::x::Window;

bitflags! {
    /// Input style flags.  Mirrors the real crate's InputStyle so the `window` crate's
    /// `InputStyle::PREEDIT_CALLBACKS` / `InputStyle::DEFAULT` references compile.
    pub struct InputStyle: u32 {
        const DEFAULT            = 0x0000_0004 | 0x0000_0400;
        const PREEDIT_CALLBACKS  = 0x0000_0008;
        const PREEDIT_POSITION   = 0x0000_0004;
        const PREEDIT_NOTHING    = 0x0000_0010;
        const STATUS_CALLBACKS   = 0x0000_0200;
        const STATUS_NOTHING     = 0x0000_0400;
    }
}

bitflags! {
    /// Per-character feedback flags.  Unused on solnix but kept for API compatibility.
    pub struct InputFeedback: u32 {
        const REVERSE    = 0x0000_0001;
        const UNDERLINE  = 0x0000_0002;
        const HIGHLIGHT  = 0x0000_0004;
        const PRIMARY    = 0x0000_0008;
        const SECONDARY  = 0x0000_0010;
        const TERTIARY   = 0x0000_0020;
    }
}

const DEAD: &str = "xcb-imdkit (solnix stub): the X11 input-method path is unreachable on this \
                    Wayland-only build; this should never be called";

/// Preedit draw information.  On solnix the preedit-draw callback never fires, so every
/// accessor panics.
pub struct PreeditInfo<'a> {
    _marker: std::marker::PhantomData<&'a ()>,
}

impl<'a> PreeditInfo<'a> {
    pub fn status(&self) -> u32 {
        unreachable!("{}", DEAD)
    }
    pub fn caret(&self) -> u32 {
        unreachable!("{}", DEAD)
    }
    pub fn chg_first(&self) -> u32 {
        unreachable!("{}", DEAD)
    }
    pub fn chg_length(&self) -> u32 {
        unreachable!("{}", DEAD)
    }
    pub fn text(&self) -> String {
        unreachable!("{}", DEAD)
    }
    pub fn feedback_array(&self) -> &[u32] {
        unreachable!("{}", DEAD)
    }
}

/// X11 input-method client.  Constructed only inside the (unreachable) X11 backend.
pub struct ImeClient {
    _not_send: std::marker::PhantomData<*const ()>,
}

impl ImeClient {
    /// Install a global logger.  The real crate stores it for its C callbacks; here it is a
    /// no-op because no C code ever logs.  Kept non-panicking: the `window` crate calls this
    /// before the (unreachable) client is built, and a panic here would be reached on the way
    /// to a path that is itself dead, which is more confusing than simply doing nothing.
    pub fn set_logger<F>(_f: F)
    where
        F: for<'a> FnMut(&'a str) + Send + 'static,
    {
    }

    /// Construct a client.  Unreachable on solnix (XConnection::create_new() never runs).
    ///
    /// # Safety
    /// Matches the real crate's unsafe signature; never actually invoked here.
    pub unsafe fn unsafe_new(
        _conn: &xcb::Connection,
        _screen_id: i32,
        _input_style: InputStyle,
        _im_name: Option<&str>,
    ) -> Pin<Box<Self>> {
        unreachable!("{}", DEAD)
    }

    pub fn process_event(&mut self, _event: &xcb::Event) -> bool {
        unreachable!("{}", DEAD)
    }

    pub fn update_pos(&mut self, _win: Window, _x: i16, _y: i16) -> bool {
        unreachable!("{}", DEAD)
    }

    pub fn set_commit_string_cb<F>(&mut self, _f: F)
    where
        F: for<'a> FnMut(Window, &'a str) + 'static,
    {
        unreachable!("{}", DEAD)
    }

    pub fn set_forward_event_cb<F>(&mut self, _f: F)
    where
        F: for<'a> FnMut(Window, &'a xcb::Event) + 'static,
    {
        unreachable!("{}", DEAD)
    }

    pub fn set_preedit_draw_cb<F>(&mut self, _f: F)
    where
        F: for<'a> FnMut(Window, PreeditInfo<'a>) + 'static,
    {
        unreachable!("{}", DEAD)
    }

    pub fn set_preedit_done_cb<F>(&mut self, _f: F)
    where
        F: FnMut(Window) + 'static,
    {
        unreachable!("{}", DEAD)
    }
}
