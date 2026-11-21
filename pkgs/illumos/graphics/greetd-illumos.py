#!/usr/bin/env python3
# greetd-illumos.py <greetd-src>: the illumos edits for greetd 0.10.3, each GUARDED (a missing
# anchor FAILS). vt(4I): VTs are /dev/vt/N (N >= 2), VT 1 is /dev/console, the VT ioctls are
# ('V'<<8)|n and KDSETMODE is ('K'<<8)|10 (illumos <sys/vt.h>, <sys/kd.h>, <sys/termios.h>),
# VT_OPENQRY fills an int. No PR_SET_PDEATHSIG: under SMF the session dies with greetd's
# process contract when the service stops, which is what the death signal is for.
import sys, os
root = sys.argv[1]
def edit(path, old, new, count=1):
    p = os.path.join(root, path); s = open(p).read()
    if s.count(old) != count: sys.exit("FATAL: greetd %s: anchor x%d (want %d): %r" % (path, s.count(old), count, old[:80]))
    open(p, "w").write(s.replace(old, new))
I, N = '#[cfg(target_os = "illumos")]\n', '#[cfg(not(target_os = "illumos"))]\n'
io = "greetd/src/terminal/ioctl.rs"
lin = ("pub const KDSETMODE: u16 = 0x4B3A;", "pub const VT_OPENQRY: u16 = 0x5600;", "pub const VT_SETMODE: u16 = 0x5602;",
       "pub const VT_GETSTATE: u16 = 0x5603;", "pub const VT_ACTIVATE: u16 = 0x5606;", "pub const VT_WAITACTIVE: u16 = 0x5607;",
       "pub const TIOCSCTTY: u16 = 0x540E;")
ill = ("pub const KDSETMODE: u16 = (0x4B << 8) | 10;", "pub const VT_OPENQRY: u16 = (0x56 << 8) | 1;",
       "pub const VT_SETMODE: u16 = (0x56 << 8) | 2;", "pub const VT_GETSTATE: u16 = (0x56 << 8) | 100;",
       "pub const VT_ACTIVATE: u16 = (0x56 << 8) | 5;", "pub const VT_WAITACTIVE: u16 = (0x56 << 8) | 6;",
       "pub const TIOCSCTTY: u16 = (0x74 << 8) | 132;")   # tIOC = ('t'<<8), termios.h:403
for l, i in zip(lin, ill):
    edit(io, l + "\n", N + l + "\n" + I + i + "\n")
edit(io, "ioctl_read_bad!(vt_openqry, VT_OPENQRY, i64);",
     N + "ioctl_read_bad!(vt_openqry, VT_OPENQRY, i64);\n" + I + "ioctl_read_bad!(vt_openqry, VT_OPENQRY, i32);")
tm = "greetd/src/terminal/mod.rs"
edit(tm, "        let mut next_vt: i64 = 0;", "        #[cfg(target_os = \"illumos\")]\n        let mut next_vt: i32 = 0;\n"
     "        #[cfg(not(target_os = \"illumos\"))]\n        let mut next_vt: i64 = 0;")
edit(tm, "ioctl::vt_openqry(self.fd, &mut next_vt as *mut i64)", "ioctl::vt_openqry(self.fd, &mut next_vt as *mut _)")
sv = "greetd/src/server.rs"
edit(sv, '    const TTY_PREFIX: &str = "/dev/tty";',
     '    #[cfg(not(target_os = "illumos"))]\n    const TTY_PREFIX: &str = "/dev/tty";\n'
     '    #[cfg(target_os = "illumos")]\n    const TTY_PREFIX: &str = "/dev/vt/";')
edit(sv, 'Terminal::open("/dev/tty0")', 'Terminal::open(if cfg!(target_os = "illumos") { "/dev/console" } else { "/dev/tty0" })', 2)
edit(sv, 'path: format!("/dev/tty{}", vt),', 'path: format!("{}{}", TTY_PREFIX, vt),', 3)
pr = "greetd/src/session/prctl.rs"
edit(pr, "            libc::prctl(PRCTL_SET_PDEATHSIG, sig, 0, 0, 0)",
     "            { #[cfg(not(target_os = \"illumos\"))] { libc::prctl(PRCTL_SET_PDEATHSIG, sig, 0, 0, 0) }\n"
     "              #[cfg(target_os = \"illumos\")] { let _ = sig; 0 } }")
# PAM conversation ABI: illumos libpam passes a pointer to an ARRAY of pam_message
# (pam_framework.c:2676-2708, calloc(num_msg, sizeof (struct pam_message)) then &msg), Linux-PAM
# an array of pointers. greetd indexes the Linux way; for num_msg > 1 that reads garbage.
edit("greetd/src/pam/ffi.rs", "        let m: &mut PamMessage = unsafe { &mut **(msg.offset(i)) };",
     "        #[cfg(not(target_os = \"illumos\"))]\n        let m: &mut PamMessage = unsafe { &mut **(msg.offset(i)) };\n"
     "        #[cfg(target_os = \"illumos\")]\n        let m: &mut PamMessage = unsafe { &mut *((*msg).offset(i)) };")
# PAM service lookup: illumos libpam reads pam.conf(5) (no pam.d) and an unlisted service
# uses the "other" stack, so greetd's /etc/pam.d/<service> existence check is skipped.
edit("greetd/src/server.rs", "    let service = if Path::new(&format!(\"/etc/pam.d/{}\", config.file.general.service)).exists() {",
     "    let service = if cfg!(target_os = \"illumos\") || Path::new(&format!(\"/etc/pam.d/{}\", config.file.general.service)).exists() {")
# illumos has /var/run (tmpfs), no /run: the greeter socket and the run file live there.
edit("greetd/src/server.rs", 'let path = format!("/run/greetd-{}.sock", getpid().as_raw());',
     'let path = format!("{}/greetd-{}.sock", if cfg!(target_os = "illumos") { "/var/run" } else { "/run" }, getpid().as_raw());')
edit("greetd/src/config/mod.rs", 'const RUNFILE: &str = "/run/greetd.run";',
     '#[cfg(not(target_os = "illumos"))]\nconst RUNFILE: &str = "/run/greetd.run";\n#[cfg(target_os = "illumos")]\nconst RUNFILE: &str = "/var/run/greetd.run";')
# PAM_TTY: illumos login(1)/ttymon pass the device path (/dev/vt/N); pam_unix_session
# (unix_session.c:124) fails PAM_SESSION_ERR on a NULL tty. Linux greetd passes "ttyN" for logind.
edit("greetd/src/session/worker.rs", '            pam.set_item(PamItemType::TTY, &format!("tty{}", vt))?;',
     '            #[cfg(not(target_os = "illumos"))]\n            pam.set_item(PamItemType::TTY, &format!("tty{}", vt))?;\n'
     '            #[cfg(target_os = "illumos")]\n            pam.set_item(PamItemType::TTY, &path)?;')
# The worker's shutdown(SHUT_RDWR) of its datagram socket races the parent's: on illumos the
# loser gets ENOTCONN (134, measured with dtrace), the ? returns before waitpid, the worker
# exits and its session child dies of SIGHUP. Ignore ENOTCONN there; the socket is done either way.
edit("greetd/src/session/worker.rs", "    SessionChildToParent::FinalChildPid(child.as_raw() as u64).send(sock)?;\n    sock.shutdown(std::net::Shutdown::Both)?;",
     "    SessionChildToParent::FinalChildPid(child.as_raw() as u64).send(sock)?;\n"
     "    if let Err(e) = sock.shutdown(std::net::Shutdown::Both) {\n"
     "        if e.kind() != std::io::ErrorKind::NotConnected { return Err(e.into()); }\n    }")
# XDG_RUNTIME_DIR: on NixOS pam_systemd/logind makes /run/user/<uid> (0700, the user's) for every
# session, the greeter's included; cosmic-comp, the greeter and the session's wayland and dbus
# sockets live there. illumos has no logind, so the worker makes /var/run/user/<uid> (tmpfs) the
# same way, before open_session, and exports it through the PAM environment.
edit("greetd/src/session/worker.rs", "    for e in env.iter().chain(prepared_env.iter()) {\n        pam.putenv(e)?;\n    }",
     "    for e in env.iter().chain(prepared_env.iter()) {\n        pam.putenv(e)?;\n    }\n"
     "    #[cfg(target_os = \"illumos\")]\n    {\n"
     "        use std::os::unix::fs::{DirBuilderExt, PermissionsExt};\n"
     "        let rd = format!(\"/var/run/user/{}\", user.uid);\n"
     "        let _ = std::fs::DirBuilder::new().recursive(true).mode(0o755).create(\"/var/run/user\");\n"
     "        let _ = std::fs::DirBuilder::new().mode(0o700).create(&rd);\n"
     "        nix::unistd::chown(rd.as_str(), Some(user.uid), Some(user.gid))?;\n"
     "        std::fs::set_permissions(&rd, std::fs::Permissions::from_mode(0o700))?;\n"
     "        pam.putenv(&format!(\"XDG_RUNTIME_DIR={}\", rd))?;\n    }")
# VT_SETMODE: illumos vcons.c vt_setmode() returns EINVAL unless relsig AND acqsig are valid signals (SIG_VALID:
# 1..MAXSIG, not KILL/STOP), even for VT_AUTO; Linux accepts 0. greetd's vt_mode_clean() sends 0/0, so greetd died
# "unable to set vt mode: EINVAL" (measured on the X1 Extreme Gen 5, 2026-10-29). In VT_AUTO the kernel never sends them (vt_switch
# signals only VT_PROCESS owners), so SIGUSR1/SIGUSR2 are inert placeholders.
edit(tm, """            mode: ioctl::VT_AUTO,
            waitv: 0,
            relsig: 0,
            acqsig: 0,
            frsig: 0,
        };
        let res = unsafe { ioctl::vt_setmode(self.fd, &mode) };""",
     """            mode: ioctl::VT_AUTO,
            waitv: 0,
            relsig: if cfg!(target_os = "illumos") { libc::SIGUSR1 as u16 } else { 0 },
            acqsig: if cfg!(target_os = "illumos") { libc::SIGUSR2 as u16 } else { 0 },
            frsig: 0,
        };
        let res = unsafe { ioctl::vt_setmode(self.fd, &mode) };""")
# logindevperm(5) at session start, as login(1) (login.c:578) and OI lightdm (11-login-device-permissions.patch) do: NixOS gives
# the seat user its audio/video/input nodes through logind ACLs; illumos does it with di_devperm_login(3DEVINFO), which only a
# login program calls, so under greetd /dev/sound/* stayed root 0600 (the test laptop, measured). The worker is root here. Two steps:
# VT_SET_CONSUSER on the session VT (vcons.c, sys_devices) points /dev/vt/console_user at it (it was /dev/console), so the
# logindevperm lines for /dev/vt/console_user match this VT (devinfo_devperm.c logindevperm() compares resolvepath()s), then
# di_devperm_login(<vt>, uid, gid). User sessions only (lightdm skips the greeter). At session end, di_devperm_logout, which
# returns the devices to root (ttymon does the same on a VT logout).
edit("greetd/src/session/worker.rs", "    match tty {\n        TerminalMode::Stdin => (),\n",
     "    #[cfg(target_os = \"illumos\")]\n"
     "    let devperm_path: Option<String> = match &tty { TerminalMode::Terminal { path, .. } => Some(path.clone()), _ => None };\n"
     "    match tty {\n        TerminalMode::Stdin => (),\n")
edit("greetd/src/session/worker.rs", "    // Session time!\n    pam.open_session(PamFlag::NONE)?;\n",
     "    // Session time!\n    pam.open_session(PamFlag::NONE)?;\n"
     "    #[cfg(target_os = \"illumos\")]\n"
     "    let devperm_tty: Option<std::ffi::CString> = match (&class, &devperm_path) {\n"
     "        (SessionClass::User, Some(path)) => {\n"
     "            let c = std::ffi::CString::new(path.as_str()).ok();\n"
     "            if let Some(c) = &c {\n"
     "                #[link(name = \"devinfo\")]\n                extern \"C\" { fn di_devperm_login(ttyn: *const libc::c_char, uid: libc::uid_t, gid: libc::gid_t,\n"
     "                    errmsg: Option<extern \"C\" fn(*mut libc::c_char)>) -> libc::c_int; }\n"
     "                const VT_SET_CONSUSER: libc::c_int = ((b'V' as libc::c_int) << 8) | 109;   // <sys/vt.h>\n"
     "                let fd = unsafe { libc::open(c.as_ptr(), libc::O_RDWR | libc::O_NOCTTY) };\n"
     "                if fd >= 0 {\n"
     "                    if unsafe { libc::ioctl(fd, VT_SET_CONSUSER as _, 0) } != 0 {\n"
     "                        eprintln!(\"session: VT_SET_CONSUSER on {}: {}\", path, std::io::Error::last_os_error());\n"
     "                    }\n"
     "                    unsafe { libc::close(fd) };\n"
     "                }\n"
     "                if unsafe { di_devperm_login(c.as_ptr(), user.uid.as_raw(), user.gid.as_raw(), None) } != 0 {\n"
     "                    eprintln!(\"session: di_devperm_login({}) failed, see syslog\", path);\n"
     "                }\n"
     "            }\n"
     "            c\n"
     "        }\n"
     "        _ => None,\n"
     "    };\n")
edit("greetd/src/session/worker.rs", "    pam.close_session(PamFlag::NONE)?;\n    pam.setcred(PamFlag::DELETE_CRED)?;\n",
     "    #[cfg(target_os = \"illumos\")]\n"
     "    if let Some(c) = &devperm_tty {\n"
     "        #[link(name = \"devinfo\")]\n        extern \"C\" { fn di_devperm_logout(ttyn: *const libc::c_char) -> libc::c_int; }\n"
     "        unsafe { di_devperm_logout(c.as_ptr()) };\n"
     "    }\n"
     "    pam.close_session(PamFlag::NONE)?;\n    pam.setcred(PamFlag::DELETE_CRED)?;\n")
print("greetd illumos source fixup: ioctl.rs terminal/mod.rs server.rs prctl.rs", file=sys.stderr)
