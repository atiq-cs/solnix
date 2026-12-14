#!/usr/bin/env python3
"""wayland-backend-illumos.py -- patch the vendored wayland-backend crate's pure-Rust
server backend (src/rs/server_impl) so it compiles and runs on illumos/Solaris.

maki pulls wayland-backend's server_impl transitively through arboard's
wayland-data-control clipboard feature.  Upstream server_impl has exactly two readiness
backends: epoll (cfg linux/android/redox) and kqueue (cfg the BSDs + macOS).  illumos has
neither, so three bindings (poll_fd, ret, dispatch_all_clients) exist in no cfg arm, and
socket.rs uses RecvFlags::CMSG_CLOEXEC, which illumos recvmsg lacks.

This adds an illumos/solaris arm to each site, using poll(2) (rustix::event::poll, which
rustix documents for illumos) for readiness and, for the received-fd CLOEXEC, the same
fcntl_setfd-after-recvmsg path upstream already uses for macOS/redox.  Every edit is
cfg-gated to illumos/solaris, so Linux and BSD builds are byte-for-byte unchanged.

Usage: wayland-backend-illumos.py <vendored wayland-backend crate dir>
Each replacement asserts its anchor is present (exactly once) and fails loudly otherwise,
so a crate bump that moved an anchor breaks the build rather than silently skipping a fix.
"""
import sys

CRATE = sys.argv[1]


def edit(path, old, new):
    """Replace the single occurrence of `old` with `new` in `path`, or die."""
    p = f"{CRATE}/{path}"
    s = open(p).read()
    n = s.count(old)
    if n != 1:
        sys.exit(f"FATAL: wayland-backend fixup anchor in {path} found {n} times "
                 f"(want 1): {old[:70]!r}")
    open(p, "w").write(s.replace(old, new, 1))


ILLUMOS = 'target_os = "illumos", target_os = "solaris"'

# --- socket.rs: illumos recvmsg has no MSG_CMSG_CLOEXEC; drop the flag and set FD_CLOEXEC
# on each received fd after the fact, exactly as upstream already does for macOS/redox. ---
edit("src/rs/socket.rs",
     '#[cfg(not(any(target_os = "macos", target_os = "redox")))]\n'
     '        let flags = RecvFlags::DONTWAIT | RecvFlags::CMSG_CLOEXEC;\n'
     '        #[cfg(any(target_os = "macos", target_os = "redox"))]\n'
     '        let flags = RecvFlags::DONTWAIT;',
     '#[cfg(not(any(target_os = "macos", target_os = "redox", '
     f'{ILLUMOS})))]\n'
     '        let flags = RecvFlags::DONTWAIT | RecvFlags::CMSG_CLOEXEC;\n'
     f'        #[cfg(any(target_os = "macos", target_os = "redox", {ILLUMOS}))]\n'
     '        let flags = RecvFlags::DONTWAIT;')

edit("src/rs/socket.rs",
     '#[cfg(any(target_os = "macos", target_os = "redox"))]\n'
     '        for fd in fds.iter() {',
     f'#[cfg(any(target_os = "macos", target_os = "redox", {ILLUMOS}))]\n'
     '        for fd in fds.iter() {')

# --- common_poll.rs new(): illumos keeps no epoll/kqueue fd; the State.poll_fd field still
# needs a value, so hold an inert /dev/null fd.  poll(2) enumerates the live client fds at
# dispatch time instead of registering them into a single poll object. ---
edit("src/rs/server_impl/common_poll.rs",
     '        ))]\n'
     '        let poll_fd = kqueue().map_err(Into::into).map_err(InitError::Io)?;\n'
     '\n'
     '        Ok(Self { state: Arc::new(Mutex::new(State::new(poll_fd))) })',
     '        ))]\n'
     '        let poll_fd = kqueue().map_err(Into::into).map_err(InitError::Io)?;\n'
     '\n'
     f'        #[cfg(any({ILLUMOS}))]\n'
     '        // illumos has neither epoll nor kqueue; readiness is poll(2) over the live\n'
     '        // client fds (see dispatch_all_clients).  State.poll_fd is unused here, so\n'
     '        // hold an inert /dev/null fd to satisfy the field.\n'
     '        let poll_fd = rustix::fs::open(\n'
     '            "/dev/null",\n'
     '            rustix::fs::OFlags::RDONLY | rustix::fs::OFlags::CLOEXEC,\n'
     '            rustix::fs::Mode::empty(),\n'
     '        )\n'
     '        .map_err(Into::into)\n'
     '        .map_err(InitError::Io)?;\n'
     '\n'
     '        Ok(Self { state: Arc::new(Mutex::new(State::new(poll_fd))) })')

# --- common_poll.rs dispatch_all_clients(): the illumos poll(2) arm.  Snapshot the live
# clients' (raw fd, id) while locked, release the lock, poll(2) with a zero timeout (the
# same non-blocking drain the epoll/kqueue arms do), then dispatch each readable client. ---
edit("src/rs/server_impl/common_poll.rs",
     '            let cleanup = self.state.lock().unwrap().cleanup();\n'
     '            cleanup(&self.handle(), data);\n'
     '        }\n'
     '\n'
     '        Ok(dispatched)\n'
     '    }\n'
     '\n'
     '    pub(crate) fn dispatch_events_for(',
     '            let cleanup = self.state.lock().unwrap().cleanup();\n'
     '            cleanup(&self.handle(), data);\n'
     '        }\n'
     '\n'
     '        Ok(dispatched)\n'
     '    }\n'
     '\n'
     f'    #[cfg(any({ILLUMOS}))]\n'
     '    pub fn dispatch_all_clients(&self, data: &mut D) -> std::io::Result<usize> {\n'
     '        use rustix::event::{poll, PollFd, PollFlags, Timespec};\n'
     '        use std::os::unix::io::{AsFd, AsRawFd, BorrowedFd, RawFd};\n'
     '\n'
     '        let mut dispatched = 0;\n'
     '        loop {\n'
     '            // snapshot the live clients while locked, then poll(2) without the lock\n'
     '            let fds: Vec<(RawFd, u64)> = {\n'
     '                let mut state = self.state.lock().unwrap();\n'
     '                state\n'
     '                    .clients\n'
     '                    .clients_mut()\n'
     '                    .map(|c| (c.as_fd().as_raw_fd(), c.id.as_u64()))\n'
     '                    .collect()\n'
     '            };\n'
     '            if fds.is_empty() {\n'
     '                break;\n'
     '            }\n'
     '            // SAFETY: each raw fd belongs to a live client held by self.state for the\n'
     '            // duration of this poll (no client is removed without &mut self).\n'
     '            let mut poll_fds: Vec<PollFd<\'_>> = fds\n'
     '                .iter()\n'
     '                .map(|(raw, _)| {\n'
     '                    let borrowed = unsafe { BorrowedFd::borrow_raw(*raw) };\n'
     '                    PollFd::from_borrowed_fd(borrowed, PollFlags::IN)\n'
     '                })\n'
     '                .collect();\n'
     '            let n = poll(&mut poll_fds, Some(&Timespec::default()))?;\n'
     '            if n == 0 {\n'
     '                break;\n'
     '            }\n'
     '            let mut any = false;\n'
     '            for (i, (_, id)) in fds.iter().enumerate() {\n'
     '                if poll_fds[i].revents().intersects(\n'
     '                    PollFlags::IN | PollFlags::HUP | PollFlags::ERR,\n'
     '                ) {\n'
     '                    any = true;\n'
     '                    let cid = InnerClientId::from_u64(*id);\n'
     '                    if let Ok(count) = self.dispatch_events_for(data, cid) {\n'
     '                        dispatched += count;\n'
     '                    }\n'
     '                }\n'
     '            }\n'
     '            let cleanup = self.state.lock().unwrap().cleanup();\n'
     '            cleanup(&self.handle(), data);\n'
     '            if !any {\n'
     '                break;\n'
     '            }\n'
     '        }\n'
     '        Ok(dispatched)\n'
     '    }\n'
     '\n'
     '    pub(crate) fn dispatch_events_for(')

# --- common_poll.rs dispatch_events_for() client-error cleanup: illumos registers nothing,
# so there is nothing to unregister.  Add an empty illumos arm so the match-arm cfg is total. ---
edit("src/rs/server_impl/common_poll.rs",
     '                                let events: &mut [Event] = &mut [];\n'
     '                                unsafe {\n'
     '                                    kevent(&state.poll_fd, &[evt], events, None).map(|_| ())?;\n'
     '                                }\n'
     '                            }\n'
     '                            return Err(e);',
     '                                let events: &mut [Event] = &mut [];\n'
     '                                unsafe {\n'
     '                                    kevent(&state.poll_fd, &[evt], events, None).map(|_| ())?;\n'
     '                                }\n'
     '                            }\n'
     '\n'
     f'                            #[cfg(any({ILLUMOS}))]\n'
     '                            {\n'
     '                                // nothing registered into a poll object on illumos\n'
     '                                let _ = &state.poll_fd;\n'
     '                            }\n'
     '                            return Err(e);')

# --- handle.rs insert_client(): illumos registers no client into a poll object, so `ret`
# is simply Ok(()).  Reference self.poll_fd and client so neither is an unused binding. ---
edit("src/rs/server_impl/handle.rs",
     '            let events: &mut [Event] = &mut [];\n'
     '            unsafe { kevent(&self.poll_fd, &[evt], events, None).map(|_| ()) }\n'
     '        };\n'
     '\n'
     '        match ret {',
     '            let events: &mut [Event] = &mut [];\n'
     '            unsafe { kevent(&self.poll_fd, &[evt], events, None).map(|_| ()) }\n'
     '        };\n'
     '\n'
     f'        #[cfg(any({ILLUMOS}))]\n'
     '        // illumos drives readiness with poll(2) over the client fds at dispatch\n'
     '        // time (see common_poll::dispatch_all_clients); nothing to register here.\n'
     '        let ret: std::io::Result<()> = {\n'
     '            use std::os::unix::io::AsFd;\n'
     '            let _ = (self.poll_fd.as_fd(), client.as_fd());\n'
     '            Ok(())\n'
     '        };\n'
     '\n'
     '        match ret {')

print("wayland-backend illumos fixup applied")
