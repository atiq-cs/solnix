#!/usr/bin/env python3
"""zed-src-fixup.py <srctree> -- the illumos source edits to Zed's own crates (the
editor + audio source, NOT vendored crates).  Run from the build on the unpacked Zed tree.

Two edits, each asserting its anchor is present exactly as expected and failing loudly
otherwise (so a Zed bump that moved an anchor breaks the build rather than silently skipping):

1. crates/zed/Cargo.toml: drop the "x11" feature from the gpui_platform dependency, leaving
   "wayland".  solnix is X11-free (no xcb/Xlib headers; libxkbcommon built without -x11), so the
   gpui_linux x11 backend (which pulls xcb 1.6.0, xkbcommon/x11, xim as C/X11 deps) must not
   compile.  x11 is a proper cargo feature here (unlike wezterm's window crate, which compiled
   its X11 backend unconditionally and needed link-stubs), so declining the feature is the whole
   X11-free handling -- no stubs needed.

2. crates/audio: add illumos+solaris to the three freebsd-inclusive cfg gates that select the
   no-WebRTC path.  Zed's audio crate pulls libwebrtc (zed-industries/livekit-rust-sdks, a C++
   WebRTC native build) on every target except windows-gnu and freebsd, and uses it only for the
   echo canceller.  illumos has no prebuilt libwebrtc and building it is out of scope for the
   editor, so illumos takes the same no-op EchoCanceller freebsd already uses.  cpal falls back
   to its NullHost on illumos automatically (alsa is gated to linux/dragonfly/freebsd/netbsd), so
   no audio-device fixup is needed; only the libwebrtc dependency is cut.
"""
import sys

SRC = sys.argv[1]


def edit(path, old, new, count=1):
    """Replace exactly `count` occurrences of `old` with `new` in SRC/path, or die."""
    p = f"{SRC}/{path}"
    s = open(p, encoding="utf-8").read()
    n = s.count(old)
    if n != count:
        sys.exit(f"FATAL: zed-src-fixup anchor in {path} found {n} times (want {count}): {old[:70]!r}")
    open(p, "w", encoding="utf-8").write(s.replace(old, new))
    print(f"zed-src-fixup {path}: {count} edit(s)", file=sys.stderr)


# 1. Wayland-only: drop x11 from the editor's gpui_platform features.
edit("crates/zed/Cargo.toml",
     '    "screen-capture",\n'
     '    "font-kit",\n'
     '    "wayland",\n'
     '    "x11",\n'
     ']',
     '    "screen-capture",\n'
     '    "font-kit",\n'
     '    "wayland",\n'
     ']')

# 2. Cut libwebrtc on illumos: the audio crate's dependency target gate.
edit("crates/audio/Cargo.toml",
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd")))\'.dependencies]\n'
     'libwebrtc.workspace = true',
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris")))\'.dependencies]\n'
     'libwebrtc.workspace = true')

# 2b. The echo-canceller cfg arms: illumos joins the no-WebRTC (fake) path.  Four occurrences of
# each gate (the real-impl negated form and the fake-impl positive form, at the mod and the
# pub-use sites), so widen each distinct gate string across all its occurrences.
edit("crates/audio/src/audio_pipeline/echo_canceller.rs",
     '#[cfg(not(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd")))]',
     '#[cfg(not(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris")))]',
     count=2)
edit("crates/audio/src/audio_pipeline/echo_canceller.rs",
     '#[cfg(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd"))]',
     '#[cfg(any(all(target_os = "windows", target_env = "gnu"), target_os = "freebsd", '
     'target_os = "illumos", target_os = "solaris"))]',
     count=2)

# 3. Cut libwebrtc + the real livekit on illumos: the livekit_client crate makes the same
# freebsd-vs-else split as the audio crate.  freebsd gets livekit_api (the lightweight HTTP room
# API, no webrtc) plus a mock_client; non-freebsd gets libwebrtc + the real livekit SDK.  illumos
# joins the freebsd side: the editor builds with the mock livekit client and no WebRTC (so the
# collab call feature has no real audio/video transport on illumos, which is an accepted cut --
# the editor core does not need it).
edit("crates/livekit_client/Cargo.toml",
     '[target.\'cfg(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd"))\'.dependencies]',
     '[target.\'cfg(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris"))\'.dependencies]')
edit("crates/livekit_client/Cargo.toml",
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd")))\'.dependencies]',
     '[target.\'cfg(not(any(all(target_os = "windows", target_env = "gnu"), '
     'target_os = "freebsd", target_os = "illumos", target_os = "solaris")))\'.dependencies]')

# 3b. livekit_client/lib.rs: five multi-line cfg blocks select the real client vs the mock.  Each
# carries the line pair `all(windows-gnu),` then `target_os = "freebsd"`; widen that fragment so
# illumos+solaris land on the freebsd (mock) side in every block.
edit("crates/livekit_client/src/lib.rs",
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd"',
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd",\n'
     '        target_os = "illumos",\n'
     '        target_os = "solaris"',
     count=5)

# 4. increase_open_file_limit(): the nix crate (0.30.1) gates sys::resource out of solarish
# (src/sys/mod.rs: `not(any(redox, fuchsia, solarish, haiku))`), so nix::sys::resource does not
# exist on illumos/solaris even with the "resource" feature on, and the #[cfg(unix)] function
# fails with E0433/E0432.  getrlimit/setrlimit/RLIMIT_NOFILE are POSIX and present in illumos
# libc, which the util crate already depends on, so narrow the nix version off solarish and add a
# libc version with the same behaviour (raise the soft NOFILE limit toward the target, never
# above the hard limit, never lowering an inherited higher soft limit).
edit("crates/util/src/util.rs",
     '#[cfg(unix)]\n'
     'pub fn increase_open_file_limit() -> Result<()> {\n'
     '    use anyhow::Context as _;\n'
     '    use nix::sys::resource::{Resource::RLIMIT_NOFILE, getrlimit, setrlimit};',
     '#[cfg(all(unix, any(target_os = "illumos", target_os = "solaris")))]\n'
     'pub fn increase_open_file_limit() -> Result<()> {\n'
     '    // nix 0.30 excludes solarish from sys::resource, so call libc getrlimit/setrlimit\n'
     '    // directly (both are POSIX on illumos).  Same policy as the nix path below.\n'
     '    use anyhow::Context as _;\n'
     '\n'
     '    let mut rl = libc::rlimit {\n'
     '        rlim_cur: 0,\n'
     '        rlim_max: 0,\n'
     '    };\n'
     '    if unsafe { libc::getrlimit(libc::RLIMIT_NOFILE, &mut rl) } != 0 {\n'
     '        return Err(std::io::Error::last_os_error()).context("getrlimit(RLIMIT_NOFILE)");\n'
     '    }\n'
     '    let soft_limit = rl.rlim_cur;\n'
     '    let hard_limit = rl.rlim_max;\n'
     '    // These are startup targets, not OS ceilings. Preserve higher inherited limits.\n'
     '    let target: libc::rlim_t = 65_536;\n'
     '    let mut requested_limit = hard_limit.min(target);\n'
     '\n'
     '    while requested_limit > soft_limit {\n'
     '        let mut set = rl;\n'
     '        set.rlim_cur = requested_limit;\n'
     '        if unsafe { libc::setrlimit(libc::RLIMIT_NOFILE, &set) } == 0 {\n'
     '            log::info!("raised open file soft limit from {soft_limit} to {requested_limit}");\n'
     '            return Ok(());\n'
     '        }\n'
     '        let error = std::io::Error::last_os_error();\n'
     '        // Some systems enforce a ceiling below the reported hard limit.\n'
     '        if error.raw_os_error() != Some(libc::EINVAL) || requested_limit == soft_limit + 1 {\n'
     '            return Err(error).context("setrlimit(RLIMIT_NOFILE)");\n'
     '        }\n'
     '        requested_limit = soft_limit + (requested_limit - soft_limit) / 2;\n'
     '    }\n'
     '\n'
     '    Ok(())\n'
     '}\n'
     '\n'
     '#[cfg(all(unix, not(any(target_os = "illumos", target_os = "solaris"))))]\n'
     'pub fn increase_open_file_limit() -> Result<()> {\n'
     '    use anyhow::Context as _;\n'
     '    use nix::sys::resource::{Resource::RLIMIT_NOFILE, getrlimit, setrlimit};')

# 5. gpui emoji font families: svg_renderer.rs defines EMOJI_FONT_FAMILIES once per platform
# family.  The widener added illumos to the any(linux, freebsd) arm, but the catch-all
# not(any(macos, windows, linux, freebsd)) arm is multi-line, so the widener's single-line
# substring did not reach it and illumos still matches it too, defining the const twice (E0428).
# Add illumos+solaris to the exclusion so only the linux/freebsd arm defines it on illumos.
edit("crates/gpui/src/svg_renderer.rs",
     '#[cfg(not(any(\n'
     '    target_os = "macos",\n'
     '    target_os = "windows",\n'
     '    target_os = "linux",\n'
     '    target_os = "freebsd",\n'
     ')))]',
     '#[cfg(not(any(\n'
     '    target_os = "macos",\n'
     '    target_os = "windows",\n'
     '    target_os = "linux",\n'
     '    target_os = "freebsd",\n'
     '    target_os = "illumos",\n'
     '    target_os = "solaris",\n'
     ')))]')

# 6. gpui PlatformScreenCaptureFrame: platform.rs aliases it to scap::frame::Frame only on
# any(windows, linux) + the screen-capture feature.  The widener joined illumos to the freebsd
# screen-capture module gate, so gpui compiles scap_screen_capture on illumos, but the frame type
# alias (no freebsd arm, so the widener did not touch it) stays undefined on illumos and
# ScreenCaptureFrame(pub PlatformScreenCaptureFrame) fails E0425.  scap::frame::Frame exists on
# illumos (scap's ChannelItem = Frame on every non-macos target), so add illumos+solaris.
edit("crates/gpui/src/platform.rs",
     '#[cfg(all(\n'
     '    any(target_os = "windows", target_os = "linux"),\n'
     '    feature = "screen-capture"\n'
     '))]\n'
     'pub(crate) type PlatformScreenCaptureFrame = scap::frame::Frame;',
     '#[cfg(all(\n'
     '    any(target_os = "windows", target_os = "linux", target_os = "illumos", '
     'target_os = "solaris"),\n'
     '    feature = "screen-capture"\n'
     '))]\n'
     'pub(crate) type PlatformScreenCaptureFrame = scap::frame::Frame;')

# 7. crates/fs/src/fs.rs: the FileHandle::current_path trait method is implemented for
# std::fs::File with one body per OS (macos, linux, freebsd, windows), so on illumos the impl is
# empty and E0046 "missing current_path" fires.  illumos exposes an open fd's path through
# /proc/self/path/<fd> (a symlink to the real file, the illumos analogue of Linux's
# /proc/self/fd/<fd>), so add an illumos+solaris arm mirroring the Linux one (read_link the proc
# path, reject a " (deleted)" target).  Inserted after the linux arm.
edit("crates/fs/src/fs.rs",
     '    #[cfg(target_os = "linux")]\n'
     '    fn current_path(&self, _: &Arc<dyn Fs>) -> Result<PathBuf> {\n'
     '        let fd = self.as_fd();\n'
     '        let fd_path = format!("/proc/self/fd/{}", fd.as_raw_fd());\n'
     '        let new_path = std::fs::read_link(fd_path)?;\n'
     '        if new_path\n'
     '            .file_name()\n'
     '            .is_some_and(|f| f.to_string_lossy().ends_with(" (deleted)"))\n'
     '        {\n'
     '            anyhow::bail!("file was deleted")\n'
     '        };\n'
     '\n'
     '        Ok(new_path)\n'
     '    }\n',
     '    #[cfg(target_os = "linux")]\n'
     '    fn current_path(&self, _: &Arc<dyn Fs>) -> Result<PathBuf> {\n'
     '        let fd = self.as_fd();\n'
     '        let fd_path = format!("/proc/self/fd/{}", fd.as_raw_fd());\n'
     '        let new_path = std::fs::read_link(fd_path)?;\n'
     '        if new_path\n'
     '            .file_name()\n'
     '            .is_some_and(|f| f.to_string_lossy().ends_with(" (deleted)"))\n'
     '        {\n'
     '            anyhow::bail!("file was deleted")\n'
     '        };\n'
     '\n'
     '        Ok(new_path)\n'
     '    }\n'
     '\n'
     '    // illumos/Solaris expose an open fd\'s path via /proc/self/path/<fd> (a symlink to the\n'
     '    // file), the analogue of Linux\'s /proc/self/fd/<fd>.\n'
     '    #[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     '    fn current_path(&self, _: &Arc<dyn Fs>) -> Result<PathBuf> {\n'
     '        let fd = self.as_fd();\n'
     '        let fd_path = format!("/proc/self/path/{}", fd.as_raw_fd());\n'
     '        let new_path = std::fs::read_link(fd_path)?;\n'
     '        if new_path\n'
     '            .file_name()\n'
     '            .is_some_and(|f| f.to_string_lossy().ends_with(" (deleted)"))\n'
     '        {\n'
     '            anyhow::bail!("file was deleted")\n'
     '        };\n'
     '\n'
     '        Ok(new_path)\n'
     '    }\n')

# 8. crates/settings/src/vscode_import.rs: the `platform` string used to read VSCode's
# terminal.integrated.env.<platform> / <platform>Exec settings is defined once per OS
# (windows/linux/osx/freebsd), so on illumos it is undefined and the two uses fail E0425.  illumos
# is a Linux-equivalent unix desktop for terminal settings here (VSCode has no illumos key, so the
# value only needs to be a sensible string), so add an illumos+solaris arm using "linux".
edit("crates/settings/src/vscode_import.rs",
     '        #[cfg(target_os = "freebsd")]\n'
     '        let platform = "freebsd";\n',
     '        #[cfg(target_os = "freebsd")]\n'
     '        let platform = "freebsd";\n'
     '        #[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     '        let platform = "linux";\n')

# 9. crates/client/src/telemetry.rs: os_name() -> String is a chain of per-OS #[cfg] blocks
# (macos/linux/freebsd/windows), so on illumos the body is empty and returns () (E0308).  Add an
# illumos+solaris arm mirroring the linux/freebsd ones ("illumos <compositor>").  (os_version()
# just below uses any(linux, freebsd), which zed-widen-freebsd.py already widens to illumos.)
edit("crates/client/src/telemetry.rs",
     '    #[cfg(target_os = "freebsd")]\n'
     '    {\n'
     '        format!("FreeBSD {}", gpui::guess_compositor())\n'
     '    }\n',
     '    #[cfg(target_os = "freebsd")]\n'
     '    {\n'
     '        format!("FreeBSD {}", gpui::guess_compositor())\n'
     '    }\n'
     '    #[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     '    {\n'
     '        format!("illumos {}", gpui::guess_compositor())\n'
     '    }\n')

# 10. crates/call/src/call_impl/diagnostics.rs: compute_remote_audio_stats and extract_metrics
# each have a stub arm (test/windows-gnu/freebsd) and a real arm (the negation) that uses
# livekit_client::RtcStats variants (InboundRtp/CandidatePair/RemoteInboundRtp).  illumos takes the
# mock livekit client (zed-src-fixup edit 3 puts it on freebsd's no-webrtc side), whose RtcStats
# lacks those variants, but the cfg gates only name freebsd, so illumos falls on the REAL arm and
# fails E0599.  Widen the windows-gnu/freebsd fragment (four occurrences: two stub arms, two real
# arms) so illumos+solaris join freebsd on the stub side, matching edit 3.
edit("crates/call/src/call_impl/diagnostics.rs",
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd"',
     '        all(target_os = "windows", target_env = "gnu"),\n'
     '        target_os = "freebsd",\n'
     '        target_os = "illumos",\n'
     '        target_os = "solaris"',
     count=4)

# 11. gpui crate: gpui_linux (the Wayland backend, which illumos uses via the widened platform
# gates) imports PriorityQueueReceiver/Sender, the layer_shell module and the WindowKind::LayerShell
# variant from gpui, but gpui gates all of those to linux (+windows/wasm for the queue), so on
# illumos they are configured out and gpui_linux fails E0432/E0599.  Widen the gates to include
# illumos+solaris: the priority-queue export, and the three all(linux, wayland) layer-shell gates
# (the module, the set_exclusive_edge default method, and the WindowKind variant).
edit("crates/gpui/src/gpui.rs",
     '#[cfg(any(target_os = "windows", target_os = "linux", target_family = "wasm"))]\n'
     'pub use queue::{PriorityQueueReceiver, PriorityQueueSender};',
     '#[cfg(any(target_os = "windows", target_os = "linux", target_os = "illumos", '
     'target_os = "solaris", target_family = "wasm"))]\n'
     'pub use queue::{PriorityQueueReceiver, PriorityQueueSender};')
edit("crates/gpui/src/platform.rs",
     '#[cfg(all(target_os = "linux", feature = "wayland"))]',
     '#[cfg(all(any(target_os = "linux", target_os = "illumos", target_os = "solaris"), '
     'feature = "wayland"))]',
     count=3)

# 12. gpui mod queue: widening the priority-queue re-export (edit 11) requires the queue module
# itself to be declared on illumos.  Its #[cfg(any(...))] gate names windows/linux/wasm (plus the
# test/bench features) but not illumos, so the re-export failed E0432 "unresolved import queue".
# Add illumos+solaris to the mod gate so the module compiles where the re-export now needs it.
edit("crates/gpui/src/gpui.rs",
     '#[cfg(any(\n'
     '    test,\n'
     '    target_os = "windows",\n'
     '    target_os = "linux",\n'
     '    target_family = "wasm",\n'
     '    feature = "test-support",\n'
     '    feature = "bench-support"\n'
     '))]\n'
     '#[expect(missing_docs)]\n'
     'pub mod queue;',
     '#[cfg(any(\n'
     '    test,\n'
     '    target_os = "windows",\n'
     '    target_os = "linux",\n'
     '    target_os = "illumos",\n'
     '    target_os = "solaris",\n'
     '    target_family = "wasm",\n'
     '    feature = "test-support",\n'
     '    feature = "bench-support"\n'
     '))]\n'
     '#[expect(missing_docs)]\n'
     'pub mod queue;')

# 13. gpui_linux dispatcher spawn_realtime(): calls libc::pthread_setschedparam to raise a thread
# to SCHED_FIFO.  illumos libc exports pthread_setschedparam (verified in libc.so.1), but the Rust
# libc crate has no solarish binding for it, so the call fails E0425.  Declare the extern locally
# on illumos+solaris (libc already provides pthread_t and sched_param for solarish) and use it;
# other targets keep the libc:: path.  The result is already best-effort (a non-zero return only
# logs a warning), so this preserves behaviour.
edit("crates/gpui_linux/src/linux/dispatcher.rs",
     '            // SAFETY: sched_param is a valid initialized structure\n'
     '            let result = unsafe { libc::pthread_setschedparam(thread_id, policy, &sched_param) };',
     '            // SAFETY: sched_param is a valid initialized structure\n'
     '            #[cfg(not(any(target_os = "illumos", target_os = "solaris")))]\n'
     '            let result = unsafe { libc::pthread_setschedparam(thread_id, policy, &sched_param) };\n'
     '            // illumos libc exports pthread_setschedparam but the libc crate has no solarish\n'
     '            // binding; declare it directly (same signature POSIX defines).\n'
     '            #[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     '            let result = {\n'
     '                unsafe extern "C" {\n'
     '                    fn pthread_setschedparam(\n'
     '                        target_thread: libc::pthread_t,\n'
     '                        policy: libc::c_int,\n'
     '                        param: *const libc::sched_param,\n'
     '                    ) -> libc::c_int;\n'
     '                }\n'
     '                unsafe { pthread_setschedparam(thread_id, policy, &sched_param) }\n'
     '            };')

# 14. crates/languages: the Rust/Ty/Ruff LSP adapters define GITHUB_ASSET_KIND and ARCH_SERVER_NAME
# in per-OS impl blocks (macos/linux/freebsd/windows) used to pick the prebuilt language-server
# binary to download from GitHub.  illumos matches none, so the consts are undefined and the
# languages crate fails E0599.  Add an illumos+solaris impl mirroring the freebsd arm
# ("unknown-illumos", same AssetKind); the download would 404 (no illumos server release), but the
# adapter still compiles and an illumos user points Zed at a local server.  One edit per adapter,
# anchored on its freebsd impl block.
edit("crates/languages/src/rust.rs",
     '#[cfg(target_os = "freebsd")]\n'
     'impl RustLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::Gz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}',
     '#[cfg(target_os = "freebsd")]\n'
     'impl RustLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::Gz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}\n'
     '#[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     'impl RustLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::Gz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-illumos";\n'
     '}')
edit("crates/languages/src/python.rs",
     '#[cfg(target_os = "freebsd")]\n'
     'impl TyLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}',
     '#[cfg(target_os = "freebsd")]\n'
     'impl TyLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}\n'
     '#[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     'impl TyLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-illumos";\n'
     '}')
edit("crates/languages/src/python.rs",
     '#[cfg(target_os = "freebsd")]\n'
     'impl RuffLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}',
     '#[cfg(target_os = "freebsd")]\n'
     'impl RuffLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-freebsd";\n'
     '}\n'
     '#[cfg(any(target_os = "illumos", target_os = "solaris"))]\n'
     'impl RuffLspAdapter {\n'
     '    const GITHUB_ASSET_KIND: AssetKind = AssetKind::TarGz;\n'
     '    const ARCH_SERVER_NAME: &str = "unknown-illumos";\n'
     '}')

print("zed-src-fixup applied", file=sys.stderr)