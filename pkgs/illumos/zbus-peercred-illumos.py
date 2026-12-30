#!/usr/bin/env python3
# zbus-peercred-illumos.py <vendor dir>: give the vendored zbus 5.x a peer-credentials arm for illumos. The edit is
# GUARDED (a missing anchor FAILS, so a zbus bump cannot silently skip it), and .cargo-checksum.json is re-stamped.
#
# Why: a zbus peer-to-peer server (Builder::p2p().server(guid)) authenticates its client with SASL EXTERNAL, comparing
# the uid the client sends with the uid of the socket's peer. zbus reads that uid with SO_PEERCRED on Linux and
# getpeereid(3) on the BSDs and macOS, and has no arm for illumos, so the peer uid stays unset and every EXTERNAL
# handshake is rejected. In a COSMIC session that is cosmic-notifications' server for the panel
# (PANEL_NOTIFICATIONS_FD, a socketpair from cosmic-session): the panel logs "Failed to connect to the notifications
# daemon" at every login, the notifications applet never starts, and the panel's retry reopens the fd number it has
# already closed. When an applet's Wayland socket has reused that number, the retry writes "\0AUTH EXTERNAL ..." into
# it, the applet reads a Wayland header with a length of 22597 (the bytes "EX") and aborts with E2BIG
# ("Message length 22597 exceeds limit 4096", "Create event loop: ... ArgumentListTooLong").
#
# The fix: on illumos, getpeerucred(3C) gives the peer's effective uid and pid, as libwayland's own illumos patch
# (graphics/patches/wayland-1.23.1-illumos-peercred.patch) does for its clients.
import hashlib
import json
import os
import sys

V = sys.argv[1]
C = os.path.join(V, "zbus")
F = "src/connection/socket/unix.rs"
p = os.path.join(C, F)
s = open(p).read()

OLD = "        // FIXME: Handle pid fetching too\n    }\n\n    Ok(creds)\n}\n"
NEW = """        // FIXME: Handle pid fetching too
    }

    #[cfg(any(target_os = "illumos", target_os = "solaris"))]
    {
        let mut ucred: *mut libc::ucred_t = std::ptr::null_mut();
        if unsafe { libc::getpeerucred(fd.as_raw_fd(), &mut ucred) } != 0 {
            return Err(std::io::Error::last_os_error());
        }
        let uid = unsafe { libc::ucred_geteuid(ucred) };
        let pid = unsafe { libc::ucred_getpid(ucred) };
        unsafe { libc::ucred_free(ucred) };
        // ucred_geteuid() returns -1 and ucred_getpid() -1 when the credential lacks them.
        if uid != libc::uid_t::MAX {
            creds = creds.set_unix_user_id(uid);
        }
        if pid > 0 {
            creds = creds.set_process_id(pid as u32);
        }
    }

    Ok(creds)
}
"""
n = s.count(OLD)
if n != 1:
    sys.exit("FATAL: zbus-peercred-illumos: anchor x%d (want 1) in zbus/%s" % (n, F))
s = s.replace(OLD, NEW)
open(p, "w").write(s)

ck = os.path.join(C, ".cargo-checksum.json")
sums = json.load(open(ck))
if F not in sums["files"]:
    sys.exit("FATAL: zbus-peercred-illumos: no checksum entry zbus/%s" % F)
sums["files"][F] = hashlib.sha256(open(p, "rb").read()).hexdigest()
json.dump(sums, open(ck, "w"))
print("zbus-peercred-illumos: zbus/%s" % F, file=sys.stderr)
