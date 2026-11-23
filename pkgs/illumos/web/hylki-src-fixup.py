#!/usr/bin/env python3
"""hylki-src-fixup.py <source dir> <pins json> <vendor dir> -- the illumos and Nix edits to Hylki 1.49.1's source (web/hylki.nix).

Every edit is anchored: the anchor must occur exactly the given number of times, or the build fails, so an upstream
change cannot turn a fix into a silent no-op.

1. Bare names to store paths (NixOS packages pin them the same way, with substituteInPlace): the dlopen()ed
   libgstreamer-1.0.so.0, libenchant-2.so.2, libxcb.so.1 and libxcb-shm.so.0, and the exec()ed gpg, gpgconf,
   xdg-open and sh. A store process has no default library path for the first and no PATH guarantee for the rest.
2. glibc's allocator hooks: memory_report.rs declares mallinfo2(), mallopt() and malloc_trim() as externs, which
   illumos libc does not have (the link fails). On illumos the tuning is skipped and the heap report reads zero,
   the behaviour Hylki's own code already has for an unreadable /proc; malloc_trim's caller then never trims.
3. prctl(PR_SET_PDEATHSIG) for the LanguageTool child (grammar/local.rs) is Linux-only: skipped on illumos, so a
   crashed Hylki can leave that optional server running.
5. keyring 3.6 (vendored): its Secret Service store is cfg'd to linux, freebsd and openbsd, and any other unix gets
   the in-memory `mock` store, so every password Hylki saved would vanish at exit. illumos joins those arms (the
   target dependencies in Cargo.toml and the module cfgs in lib.rs; Cargo.lock already resolves secret-service and
   zbus), and the crate's .cargo-checksum.json is re-stamped.
6. zbus 4.4 (vendored): its peer-credentials function has no illumos arm (an empty body, E0308): getpeerucred(3C).
Not edited: hostname() (the Maildir unique-name part) reads /proc/sys/kernel/hostname and falls back to "localhost"
   when the file is absent, as on illumos: Maildir names stay unique by time and pid.
"""
import hashlib
import json
import os
import sys

root, pins, vendor = sys.argv[1], json.loads(sys.argv[2]), sys.argv[3]


def edit(rel, old, new, count=1):
    p = os.path.join(root, rel)
    s = open(p).read()
    n = s.count(old)
    if n != count:
        sys.exit("FATAL: %s: anchor x%d (want %d): %r" % (rel, n, count, old[:80]))
    open(p, "w").write(s.replace(old, new))


# 1. store paths
edit("src/desktop/sound.rs", 'Library::new("libgstreamer-1.0.so.0")', 'Library::new("%s")' % pins["gst"])
edit("src/desktop/spell.rs", 'dlopen(c"libenchant-2.so.2".as_ptr()', 'dlopen(c"%s".as_ptr()' % pins["enchant"])
edit("src/desktop/x11_shm.rs", 'Library::new("libxcb.so.1")', 'Library::new("%s")' % pins["xcb"])
edit("src/desktop/x11_shm.rs", 'Library::new("libxcb-shm.so.0")', 'Library::new("%s")' % pins["xcbShm"])
edit("src/mail/pgp.rs", 'Command::new("gpg")', 'Command::new("%s")' % pins["gpg"], 2)
edit("src/mail/pgp.rs", 'Command::new("gpgconf")', 'Command::new("%s")' % pins["gpgconf"])
edit("src/ui/pgp_keys.rs", 'Command::new("gpg")', 'Command::new("%s")' % pins["gpg"])
edit("src/services/oauth/flow.rs", 'Command::new("xdg-open")', 'Command::new("%s")' % pins["xdgOpen"])
edit("src/app/prefs_data.rs", 'Command::new("sh")', 'Command::new("%s")' % pins["sh"])

# 2. glibc allocator hooks: illumos stand-ins with the same names and signatures
edit("src/desktop/memory_report.rs", 'extern "C" {\n    fn mallinfo2() -> MallInfo2;\n}',
     '#[cfg(not(target_os = "illumos"))]\nextern "C" {\n    fn mallinfo2() -> MallInfo2;\n}\n'
     '/// illumos libc has no mallinfo2: the report reads an empty heap.\n'
     '#[cfg(target_os = "illumos")]\nunsafe fn mallinfo2() -> MallInfo2 {\n'
     '    std::mem::zeroed()\n}')
edit("src/desktop/memory_report.rs",
     'extern "C" {\n    fn mallopt(param: std::ffi::c_int, value: std::ffi::c_int) -> std::ffi::c_int;\n'
     '    fn malloc_trim(pad: usize) -> std::ffi::c_int;\n}',
     '#[cfg(not(target_os = "illumos"))]\nextern "C" {\n'
     '    fn mallopt(param: std::ffi::c_int, value: std::ffi::c_int) -> std::ffi::c_int;\n'
     '    fn malloc_trim(pad: usize) -> std::ffi::c_int;\n}\n'
     '/// illumos libc has neither tunable: both are no-ops there.\n'
     '#[cfg(target_os = "illumos")]\nunsafe fn mallopt(_param: std::ffi::c_int, _value: std::ffi::c_int) -> std::ffi::c_int {\n    0\n}\n'
     '#[cfg(target_os = "illumos")]\nunsafe fn malloc_trim(_pad: usize) -> std::ffi::c_int {\n    0\n}')

# 3. the parent-death signal is Linux-only
edit("src/services/grammar/local.rs", "            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);\n",
     '            #[cfg(target_os = "linux")]\n            libc::prctl(libc::PR_SET_PDEATHSIG, libc::SIGTERM);\n')

# 5. keyring on illumos: the freebsd arms, duplicated for illumos
kr = os.path.join(vendor, "keyring")
toml = open(os.path.join(kr, "Cargo.toml")).read()
for dep in ("dbus-secret-service", "secret-service", "zbus"):
    head = "[target.'cfg(target_os = \"freebsd\")'.dependencies.%s]\n" % dep
    i = toml.find(head)
    if i < 0 or toml.count(head) != 1:
        sys.exit("FATAL: keyring Cargo.toml: %s" % head.strip())
    j = toml.find("\n\n", i)
    block = toml[i:j + 2]
    toml = toml.replace(block, block + block.replace('"freebsd"', '"illumos"'))
open(os.path.join(kr, "Cargo.toml"), "w").write(toml)
lib = "vendor/keyring/src/lib.rs"
edit_v = lambda old, new, n: edit(os.path.relpath(os.path.join(kr, "src/lib.rs"), root), old, new, n)
edit_v('    any(target_os = "linux", target_os = "freebsd", target_os = "openbsd"),\n',
       '    any(target_os = "linux", target_os = "freebsd", target_os = "openbsd", target_os = "illumos"),\n', 2)
edit_v('    target_os = "openbsd",\n    target_os = "macos",', '    target_os = "openbsd",\n    target_os = "illumos",\n    target_os = "macos",', 1)

# 6. zbus 4.4 (vendored, Hylki's own D-Bus client): get_unix_peer_creds_blocking() has arms for linux/android and the BSDs
# only, so on illumos its body is empty and the crate does not compile (E0308). illumos gets getpeerucred(3C), the call
# gnome-keyring and solnix's libwayland peercred patch use, through nix's re-exported libc.
zb = os.path.join(vendor, "zbus-4.4.0")
zrel = os.path.relpath(os.path.join(zb, "src/connection/socket/unix.rs"), root)
edit(zrel, """        // FIXME: Handle pid fetching too.
        Ok(crate::fdo::ConnectionCredentials::default().set_unix_user_id(uid))
    }
}
""", """        // FIXME: Handle pid fetching too.
        Ok(crate::fdo::ConnectionCredentials::default().set_unix_user_id(uid))
    }

    #[cfg(target_os = "illumos")]
    {
        use nix::libc;
        let mut uc: *mut libc::ucred_t = std::ptr::null_mut();
        if unsafe { libc::getpeerucred(fd.as_raw_fd(), &mut uc) } != 0 {
            return Err(io::Error::last_os_error());
        }
        let (uid, pid) = unsafe { (libc::ucred_geteuid(uc), libc::ucred_getpid(uc)) };
        unsafe { libc::ucred_free(uc) };
        Ok(crate::fdo::ConnectionCredentials::default()
            .set_process_id(pid as _)
            .set_unix_user_id(uid))
    }
}
""")
zck = os.path.join(zb, ".cargo-checksum.json")
d = json.load(open(zck))
d["files"]["src/connection/socket/unix.rs"] = hashlib.sha256(open(os.path.join(root, zrel), "rb").read()).hexdigest()
json.dump(d, open(zck, "w"))

ck = os.path.join(kr, ".cargo-checksum.json")
d = json.load(open(ck))
for f in ("Cargo.toml", "src/lib.rs"):
    d["files"][f] = hashlib.sha256(open(os.path.join(kr, f), "rb").read()).hexdigest()
json.dump(d, open(ck, "w"))
