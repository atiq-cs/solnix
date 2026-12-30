#!/usr/bin/bash
# cosmic-comp-vendor-fixup.sh <vendor-dir>: illumos arms in vendored crates, each GUARDED
# (a missing anchor FAILS, so an upstream bump cannot turn a fix into a silent no-op), then
# re-stamps .cargo-checksum.json for every edited file. Called from the cosmic-comp derivation.
set -eu
V=$1; cd "$V"
have() { [ -d "$V/$1" ]; }
edit() { # edit <crate> <file> <python-literal-old> <python-literal-new>; no-op if <crate> is absent
  have "$1" || { echo "skip $1 (not vendored)" >&2; return 0; }
  python3 - "$1/$2" "$3" "$4" <<'PY'
import sys, ast
p, o, n = sys.argv[1], ast.literal_eval(sys.argv[2]), ast.literal_eval(sys.argv[3])
s = open(p).read()
if o not in s: sys.exit("FATAL: anchor not found in %s: %r" % (p, o[:80]))
open(p, "w").write(s.replace(o, n))
PY
  echo "$1 $2" >> "$V/.illumos-edited"
}
: > "$V/.illumos-edited"

# 1. rustix ioctl: solarish uses the Linux _IOC opcode encoding, which the illumos i915 port
#    decodes (src/drm-port/i915/i915_drmioc.h). Without it drm-ffi fails E0432.
for r in rustix rustix-0.38.44; do
  have $r || continue
  f=src/ioctl/mod.rs
  if grep -qF '#[cfg(any(linux_kernel, target_os = "redox"))]' "$r/$f"; then lk='any(linux_kernel, target_os = "redox")'; lkb='any(linux_kernel, bsd, target_os = "redox")'
  else lk='linux_kernel'; lkb='any(linux_kernel, bsd)'; fi
  edit $r $f "'#[cfg($lk)]\nmod linux;'" "'#[cfg(any($lk, solarish))]\nmod linux;'"
  edit $r $f "'#[cfg($lk)]\nuse linux as platform;'" "'#[cfg(any($lk, solarish))]\nuse linux as platform;'"
  python3 - "$r/$f" "$lkb" <<'PY'
import sys
p, g = sys.argv[1], sys.argv[2]
s = open(p).read(); n = s.count("#[cfg(%s)]" % g)
if n < 2: sys.exit("FATAL: %s has %d %s gates" % (p, n, g))
open(p, "w").write(s.replace("#[cfg(%s)]" % g, "#[cfg(any(%s, solarish))]" % g[4:-1]))  # g = any(...)
PY
  echo "$r $f" >> "$V/.illumos-edited"
done

# rustix 0.38's typed opcodes (ReadOpcode, ...), used by drm-ffi 0.7.1 (softbuffer's drm 0.11).
edit rustix-0.38.44 src/ioctl/patterns.rs "'#[cfg(any(linux_kernel, bsd))]'" "'#[cfg(any(linux_kernel, bsd, solarish))]'"

# 2. wayland-backend: illumos has epoll (the server poll arm) and no MSG_CMSG_CLOEXEC; the
#    same three cuts as solnix-pkgs cosmic-term.nix.
wg='any(target_os = "linux", target_os = "android", target_os = "redox")'
wn='any(target_os = "linux", target_os = "android", target_os = "redox", target_os = "illumos", target_os = "solaris")'
if have wayland-backend && ! grep -qF 'target_os = "redox"' wayland-backend/src/rs/socket.rs; then
  # 0.3.11 (cosmic-randr, cosmic-idle): no redox arms yet, so the gates are linux/android and macos.
  wg='any(target_os = "linux", target_os = "android")'
  wn='any(target_os = "linux", target_os = "android", target_os = "illumos", target_os = "solaris")'
  ms='any(target_os = "macos", target_os = "illumos", target_os = "solaris")'
  edit wayland-backend src/rs/socket.rs "'#[cfg(not(target_os = \"macos\"))]'" "'#[cfg(not($ms))]'"
  edit wayland-backend src/rs/socket.rs "'#[cfg(target_os = \"macos\")]\n        let flags'" "'#[cfg($ms)]\n        let flags'"
  edit wayland-backend src/rs/socket.rs "'#[cfg(target_os = \"macos\")]\n        for fd'" "'#[cfg($ms)]\n        for fd'"
else
  edit wayland-backend src/rs/socket.rs "'target_os = \"macos\", target_os = \"redox\"'" \
    "'target_os = \"macos\", target_os = \"redox\", target_os = \"illumos\", target_os = \"solaris\"'"
fi
for f in src/rs/server_impl/common_poll.rs src/rs/server_impl/handle.rs; do
  edit wayland-backend $f "'$wg'" "'$wn'"
done

# 3. reis (libei): illumos recvmsg has no MSG_CMSG_CLOEXEC.
edit reis src/util.rs "'            net::RecvFlags::CMSG_CLOEXEC,'" \
  "'            #[cfg(not(any(target_os = \"illumos\", target_os = \"solaris\")))]\n            net::RecvFlags::CMSG_CLOEXEC,\n            #[cfg(any(target_os = \"illumos\", target_os = \"solaris\"))]\n            net::RecvFlags::empty(),'"

# 4. winit 0.31: is_main_thread has no illumos arm (same cut as cosmic-term.nix: the netbsd one).
edit winit src/platform_impl/linux/mod.rs "'#[cfg(target_os = \"netbsd\")]\nfn is_main_thread'" \
  "'#[cfg(any(target_os = \"netbsd\", target_os = \"illumos\", target_os = \"solaris\"))]\nfn is_main_thread'"

# 5. smithay: libc's solarish siginfo_t has si_addr() as an unsafe method, not a field, and
#    solarish makedev() is an unsafe fn (Linux's is a const safe fn).
edit smithay src/wayland/shm/pool.rs "'    unsafe { (*info).si_addr as _ }'" \
  "'    #[cfg(any(target_os = \"illumos\", target_os = \"solaris\"))]\n    return unsafe { (*info).si_addr() as _ };\n    #[cfg(not(any(target_os = \"illumos\", target_os = \"solaris\")))]\n    unsafe { (*info).si_addr as _ }'"
for w in primary render; do
  edit smithay src/backend/vulkan/mod.rs "'DrmNode::from_dev_id(libc::makedev(props.${w}_major as _, props.${w}_minor as _))'" \
    "'DrmNode::from_dev_id(#[allow(unused_unsafe)] unsafe { libc::makedev(props.${w}_major as _, props.${w}_minor as _) })'"
done

# 6. smithay udev: illumos has no udev. UdevBackend lists /dev/dri/card* itself and its fd is
#    a pipe that never fires (no DRM hotplug: a documented gap); primary_gpu() takes the
#    first card. The libudev STUB (cosmic-comp-stubs.sh) only satisfies the link.
if have smithay; then
  python3 "$(dirname "$0")/cosmic-comp-udev-illumos.py" "$V/smithay/src/backend/udev.rs"
  echo "smithay src/backend/udev.rs" >> "$V/.illumos-edited"
fi

# 7. softbuffer (the client side, cosmic-term): illumos shm_open needs a leading '/', and
#    0700 is refused for shm; drop the kms default feature (drm-ffi) for clients.
edit softbuffer src/wayland/buffer.rs "'String::from(\"softbuffer-\")'" "'String::from(\"/softbuffer-\")'"
edit softbuffer src/wayland/buffer.rs "'            Mode::RWXU,'" "'            Mode::RUSR | Mode::WUSR,'"

# softbuffer's default `kms` feature pulls drm-ffi into a client that never uses it
# (cosmic-term.nix does the same). Only when NO_SOFTBUFFER_KMS is set (clients).
if [ -n "${NO_SOFTBUFFER_KMS:-}" ]; then
  edit softbuffer Cargo.toml "'default = [\n    \"kms\",\n'" "'default = [\n'"
fi

# 8. drm-rs 0.14 node (smithay's DrmNode): on non-Linux is_device_drm is `major == 226` and the
#    node type comes from the minor, but the illumos i915 cdev has a name_to_major major and
#    clone minors (clone<<16 | instance<<8 | kind 0 card / 128 render, i915_drmioc.h). Normalise
#    the dev_t to the /dev/dri node it came from (clone 0), so DrmNode equality and dev_path work.
#    Same mapping as pkgs/illumos/graphics/patches/libdrm-2.4.120-illumos-device.patch.
#    Only where smithay is vendored (cosmic-term's drm 0.11 has no node module).
if have smithay; then
edit drm src/node/mod.rs "'    pub fn from_dev_id(dev: dev_t) -> Result<Self, CreateDrmNodeError> {\n'" \
  "'    pub fn from_dev_id(dev: dev_t) -> Result<Self, CreateDrmNodeError> {\n        #[cfg(target_os = \"illumos\")]\n        let dev = illumos_node_dev(dev).ok_or(CreateDrmNodeError::NotDrmNode)?;\n'"
edit drm src/node/mod.rs "'        let ty = match minor(dev) >> 6 {'" \
  "'        #[cfg(target_os = \"illumos\")]\n        let ty = if minor(dev) & 0xff == 128 { NodeType::Render } else { NodeType::Primary };\n        #[cfg(not(target_os = \"illumos\"))]\n        let ty = match minor(dev) >> 6 {'"
edit drm src/node/mod.rs "'#[cfg(not(any(target_os = \"linux\", target_os = \"freebsd\")))]\npub fn is_device_drm(dev: dev_t) -> bool {\n    major(dev) == DRM_MAJOR\n}'" \
  "'#[cfg(target_os = \"illumos\")]\nfn illumos_node_dev(dev: dev_t) -> Option<dev_t> {\n    let m = minor(dev) & 0xffff; // drop the clone index\n    if m & 0xff != 0 && m & 0xff != 128 {\n        return None; // the console text minor (64) is not a DRM node\n    }\n    let d = rustix::fs::makedev(major(dev), m);\n    let id = ((m >> 8) & 0xff) + (m & 0xff); // instance + 0 (card) / 128 (renderD)\n    let p = format!(\"/dev/dri/{}{}\", if m & 0xff == 128 { RENDER_NAME } else { PRIMARY_NAME }, id);\n    (stat(p.as_str()).ok()?.st_rdev == d).then_some(d) // the named node must be this device\n}\n\n/// Returns if the given device by major:minor pair is a DRM device.\n#[cfg(target_os = \"illumos\")]\npub fn is_device_drm(dev: dev_t) -> bool {\n    illumos_node_dev(dev).is_some()\n}\n\n#[cfg(not(any(target_os = \"linux\", target_os = \"freebsd\", target_os = \"illumos\")))]\npub fn is_device_drm(dev: dev_t) -> bool {\n    major(dev) == DRM_MAJOR\n}'"
edit drm src/node/mod.rs "'    let old_id = minor(dev);\n    let id_mask = 0b11_1111;\n    let id = old_id & id_mask + ty.minor_base();'" \
  "'    #[cfg(target_os = \"illumos\")]\n    let id = ((minor(dev) >> 8) & 0xff) + ty.minor_base(); // instance + 0 / 128\n    #[cfg(not(target_os = \"illumos\"))]\n    let id = {\n        let old_id = minor(dev);\n        let id_mask = 0b11_1111;\n        old_id & id_mask + ty.minor_base()\n    };'"

fi

# 9. smithay SealedFile (dmabuf feedback format table, keymaps): its non-Linux arm shm_open()s
#    "name-XXXXXXX"; illumos shm_open needs a leading '/' (EINVAL otherwise, measured
#    /scratch/solnix/gpu3/t/shm.c), the same fix as softbuffer's (item 7).
edit smithay src/utils/sealed_file.rs "'            let mut shm_name = name.to_bytes().to_owned();'" \
  "'            let mut shm_name = b\"/\".to_vec();\n            shm_name.extend_from_slice(name.to_bytes());'"
# smithay 8a27023 (cosmic-comp/panel epoch-1.11.0) moved to rand 0.10, where sample() is RngExt's, not Rng's; upstream builds
# this non-Linux arm on no CI target, so its `use rand::Rng` fails E0599 on illumos. Only where smithay takes rand 0.10
# (smithay 1ed69cb, the 1.5.0 compositor, takes 0.9, whose Rng has sample()).
if have smithay && grep -q '^rand = "0\.10' smithay/Cargo.toml; then
  edit smithay src/utils/sealed_file.rs "'        use rand::{Rng, distr::Alphanumeric};'" "'        use rand::{RngExt, distr::Alphanumeric};'"
fi

# 11. polling (calloop's and async-io's poller): take its epoll backend, the Linux one, on illumos;
#     rustix has illumos epoll, eventfd and timerfd. Every crate that vendors polling, for two reasons:
#     (a) compositor: wayland-backend's server poll fd is an epoll fd (item 2), and an illumos epoll
#     (/dev/poll DP_EPOLLCOMPAT) fd nested in an event port never wakes it: devpoll.c dppoll() gives
#     no pollhead and wakes only poll/devpoll parents (measured: /scratch/solnix/gpu6/t/nestpoll2.c,
#     epoll-in-port NO EVENT, epoll-in-epoll FIRED), so no client request was ever read (gpu6 g6e).
#     (b) every client: event ports have no level mode, so calloop emulates it by re-associating each
#     fd BEFORE dispatch (calloop sys.rs). A ping pipe whose byte is still unread then fires once
#     more; calloop's Channel::process_events reads nothing on that spurious event, takes the channel
#     for not drained and pings itself again: a loop that never sleeps (40-150k turns/s per thread).
#     In iced_winit's sctk loop each turn queues a message on an unbounded channel, so every applet,
#     the osd and workspaces grew to 3-4 GB in ~2 min and aborted, and the greeter sat at 100% CPU
#     (cosmic5 C5-11/C5-12: ping writes = reads = events/2, stack Ping::ping <- Channel::process_events).
#     With epoll calloop uses native level mode and never re-associates.
edit polling src/lib.rs "'        target_os = \"android\",\n        target_os = \"redox\"\n    ))] {\n        mod epoll;'" \
  "'        target_os = \"android\",\n        target_os = \"redox\",\n        target_os = \"illumos\"\n    ))] {\n        mod epoll;'"
edit polling src/lib.rs "'        target_os = \"illumos\",\n        target_os = \"solaris\",\n    ))] {\n        mod port;'" \
  "'        target_os = \"solaris\",\n    ))] {\n        mod port;'"

# 10. pam-sys 1.0.0-alpha5 + pam-client 0.5 (cosmic-greeter): illumos libpam is Solaris PAM.
#     bindgen: signed macro constants (the Linux arm; the API takes int). pam-client: its
#     target_os = "solaris" arms (pam_conv passes a pointer to an ARRAY of pam_message,
#     illumos pam_framework.c:2676-2708) cover illumos too; MODULE_UNKNOWN, BAD_ITEM,
#     CONV_AGAIN, INCOMPLETE are Linux-PAM codes illumos <security/pam_appl.h> lacks; the
#     bindgen'd pam_message.msg is *mut (no const in the illumos header).
if [ -f pam-sys/wrapper.h ]; then  # the bindgen pam-sys (1.0); greetd's 0.5 has prebuilt bindings
  edit pam-sys build.rs "'    } else if cfg!(target_os = \"freebsd\") || cfg!(target_os = \"netbsd\") {'" \
  "'    } else if cfg!(target_os = \"illumos\") {\n        builder = builder.default_macro_constant_type(bindgen::MacroTypeVariation::Signed);\n    } else if cfg!(target_os = \"freebsd\") || cfg!(target_os = \"netbsd\") {'"
fi
if have pam-client; then
  python3 - "$V/pam-client/src/ffi.rs" <<'PY2'
import sys
p = sys.argv[1]; s = open(p).read()
for g in ('#[cfg(not(target_os = "solaris"))]', '#[cfg(target_os = "solaris")]'):
    if s.count(g) != 2: sys.exit("FATAL: pam-client ffi.rs: %r x%d (want 2)" % (g, s.count(g)))
s = s.replace('#[cfg(not(target_os = "solaris"))]', '#[cfg(not(any(target_os = "solaris", target_os = "illumos")))]')
s = s.replace('#[cfg(target_os = "solaris")]', '#[cfg(any(target_os = "solaris", target_os = "illumos"))]')
# msg_content_as_cstr takes &*const c_char: a *mut -> *const cast is the same address, and
# the returned &CStr borrows the C string, not the pointer variable (so transmute the ref).
o = "msg_content_as_cstr(&message.msg)"
if s.count(o) != 4: sys.exit("FATAL: pam-client ffi.rs: msg_content_as_cstr x%d" % s.count(o))
s = s.replace(o, "msg_content_as_cstr(&*(&message.msg as *const *mut c_char as *const *const c_char))")
open(p, "w").write(s)
PY2
  echo "pam-client src/ffi.rs" >> "$V/.illumos-edited"
  # Linux-PAM-only codes: kept as variants (EnumRepr evaluates every variant, cfg or not), with
  # values above PAM_TOTAL_ERRNUM (28) that illumos libpam never returns. This vendor dir is
  # only ever built for illumos.
  i=100; for c in MODULE_UNKNOWN BAD_ITEM CONV_AGAIN INCOMPLETE; do
    edit pam-client src/lib.rs "'\t$c = PAM_$c as c_int,\n'" "'\t$c = $i, // not in illumos libpam\n'"; i=$((i+1))
  done
fi

# Required per app: fail if an expected crate was not vendored at all.
for c in ${REQUIRED:-}; do have $c || { echo "FATAL: required crate $c not vendored" >&2; exit 1; }; done

# 13. ddc-hi (cosmic-settings-daemon's external-monitor brightness): build.rs turns on its i2c backend
#     for every unix, but Cargo.toml pulls ddc-i2c only on Linux/Windows (it is i2c-linux). illumos has
#     no /dev/i2c-N DDC route: no backend, so Display::enumerate() lists nothing.
edit ddc-hi build.rs "'\t} else if var(\"CARGO_CFG_UNIX\").is_ok() {'" "'\t} else if var(\"CARGO_CFG_UNIX\").is_ok() && var(\"CARGO_CFG_TARGET_OS\") != Ok(\"illumos\".into()) {'"

# 14. cosmic-config watch(): settings changed on disk never reached a running app (BE 52: the dock's anchor and
#     autohide were written, the panel never moved). notify has no illumos backend, so RecommendedWatcher is its
#     PollWatcher (30 s by default), which reports a file whose mtime moved as Modify(Metadata(WriteTime)), and watch()
#     drops every Modify(Metadata(_)) as "data not mutated" (that is right for inotify's IN_ATTRIB, wrong here): every
#     change was thrown away. Keep WriteTime, poll each config dir every second, and compare contents, because
#     PollWatcher's mtime has 1 s resolution and two writes in one second would look like one.
#     shortcut: 1 s polling (41 poll threads in a session, each a stat + read of ~30 small files); upgrade to an
#     illumos file-event-port (PORT_SOURCE_FILE) backend in notify if its cost shows.
edit cosmic-config src/lib.rs "'            notify::recommended_watcher(move |event_res: Result<notify::Event, notify::Error>| {'" \
  "'            RecommendedWatcher::new(move |event_res: Result<notify::Event, notify::Error>| {'"
edit cosmic-config src/lib.rs "'                            | EventKind::Modify(ModifyKind::Metadata(_))\n'" \
  "'                            | EventKind::Modify(ModifyKind::Metadata(\n                                notify::event::MetadataKind::Any\n                                | notify::event::MetadataKind::AccessTime\n                                | notify::event::MetadataKind::Permissions\n                                | notify::event::MetadataKind::Ownership\n                                | notify::event::MetadataKind::Extended\n                                | notify::event::MetadataKind::Other,\n                            ))\n'"
edit cosmic-config src/lib.rs "'            })?;\n        watcher.watch(user_path, notify::RecursiveMode::Recursive)?;'" \
  "'            }, notify::Config::default().with_poll_interval(std::time::Duration::from_secs(1)).with_compare_contents(true))?;\n        watcher.watch(user_path, notify::RecursiveMode::Recursive)?;'"
#     PollWatcher also reports the config dir itself (its mtime moves when a key is renamed into it): key "", which
#     inotify never delivers (its dir event is IN_ATTRIB, a Metadata(Any) still dropped above). Skip it.
edit cosmic-config src/lib.rs "'                                        if key.starts_with(\".atomicwrite\") {'" \
  "'                                        if key.is_empty() || key.starts_with(\".atomicwrite\") {'"

# 15. calloop-wayland-source 0.4.1 (every COSMIC client's WaylandSource): after a fatal protocol error, flush and
#     read_events return WaylandError::Protocol, which 0.4.1 drops (it forwards only Io errors), and wayland-client's
#     dispatch_pending turns the dispatch error into Ok(0). So process_events returns Ok forever on a dead socket that
#     stays readable: the client spins instead of exiting (BE 55 on the test laptop: cosmic-panel looped on "Protocol error 1 on
#     object cosmic_corner_radius_toplevel_v1@77", 8 MB/s of log, and cosmic-session never restarted it). Linux too:
#     the upstream fix, Smithay/calloop-wayland-source c52f3fe2 "Stop ignoring non-IO errors" + cab67860 "Permit EINTR"
#     (merged 2026-10-18, not yet released; remove this item when a release > 0.4.1 is vendored).
edit calloop-wayland-source src/lib.rs "'    stored_error: Result<(), io::Error>,\\n'" \
  "'    stored_error: Result<(), calloop::Error>,\\n'"
edit calloop-wayland-source src/lib.rs "\"            if let Some(Err(WaylandError::Io(err))) = guard.map(ReadEventsGuard::read) {\\n                // If some other thread read events before us, concurrently, that's an expected\\n                // case, so this error isn't an issue. Other error kinds do need to be returned,\\n                // however\\n                if err.kind() != io::ErrorKind::WouldBlock {\\n                    // before_handle_events doesn't allow returning errors\\n                    // For now, cache it in self until process_events is called\\n                    self.stored_error = Err(err);\\n                }\\n            }\\n\"" \
  "'            if let Some(Err(e)) = guard.map(ReadEventsGuard::read) {\\n                match e {\\n                    WaylandError::Io(err) if err.kind() == io::ErrorKind::WouldBlock => {},\\n                    WaylandError::Io(err) if err.kind() == io::ErrorKind::Interrupted => {},\\n                    err => self.stored_error = Err(wayland_to_calloop_error(err)),\\n                }\\n            }\\n'"
edit calloop-wayland-source src/lib.rs "'fn flush_queue<D>(queue: &mut EventQueue<D>) -> Result<(), calloop::Error> {\\n    if let Err(WaylandError::Io(err)) = queue.flush() {\\n        // WouldBlock error means the compositor could not process all\\n        // our messages quickly. Either it is slowed\\n        // down or we are a spammer. Should not really\\n        // happen, if it does we do nothing and will flush again later\\n        if err.kind() != io::ErrorKind::WouldBlock {\\n            // in case of error, forward it and fast-exit\\n            log_error!(\"Error trying to flush the wayland display: {}\", err);\\n            return Err(err.into());\\n        }\\n    }\\n    Ok(())\\n}\\n'" \
  "'fn wayland_to_calloop_error(err: WaylandError) -> calloop::Error {\\n    match err {\\n        WaylandError::Io(e) => calloop::Error::IoError(e),\\n        WaylandError::Protocol(e) => calloop::Error::OtherError(e.into()),\\n    }\\n}\\n\\nfn flush_queue<D>(queue: &mut EventQueue<D>) -> Result<(), calloop::Error> {\\n    match queue.flush() {\\n        Ok(()) => (),\\n        Err(WaylandError::Io(err)) if err.kind() == io::ErrorKind::WouldBlock => {},\\n        Err(WaylandError::Io(err)) if err.kind() == io::ErrorKind::Interrupted => {},\\n        Err(err) => {\\n            log_error!(\"Error trying to flush the wayland display: {}\", err);\\n            return Err(wayland_to_calloop_error(err));\\n        },\\n    }\\n    Ok(())\\n}\\n'"

# re-stamp checksums of every edited file
sort -u "$V/.illumos-edited" | while read -r c f; do
  new=$(sha256sum "$c/$f" | cut -d' ' -f1); sum="$c/.cargo-checksum.json"
  grep -q "\"$f\":\"[0-9a-f]\{64\}\"" "$sum" || { echo "FATAL: no checksum entry $c/$f" >&2; exit 1; }
  sed -i "s|\"$f\":\"[0-9a-f]\{64\}\"|\"$f\":\"$new\"|" "$sum"
done
echo "illumos vendor fixups: $(sort -u "$V/.illumos-edited" | wc -l) files" >&2
