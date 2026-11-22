# xdg-desktop-portal on illumos: the Linux-only parts

xdg-desktop-portal protects sandboxed apps with four Linux mechanisms: bubblewrap around its own image and sound
validators, a FUSE file system for the document portal, namespaces plus seccomp around the apps (Flatpak), and app
identity from cgroups, `/.flatpak-info` and pidfds.  illumos has none of these.  This file records what solnix uses
in each one's place, what has been measured, and what is still missing compared with Linux.  The design follows the
illumos Chromium sandbox (docs/chromium-illumos.md, "The sandbox"): privileges(7), a session per child, the fd
broker, security flags and resource limits.

| Linux | solnix | state |
|---|---|---|
| bubblewrap around the validators | `solnix-sandbox-exec`: an empty privilege set, only the input fd | done (phase 1) |
| app identity (cgroups, `/.flatpak-info`, pidfd) | D-Bus peer credentials plus a per-app project or process contract | planned (phase 2) |
| document portal (FUSE) | FUSE-compatible library on a localhost NFS server, or an out-of-tree FUSE module | planned (phase 3) |
| app sandbox (namespaces, seccomp) | private root of the app's closure, lofs read-only, reduced privileges; later a zone | planned (phase 4) |

## The validators: solnix-sandbox-exec

The portal checks every icon and sound an app hands it (notifications, dynamic launchers) by running
`xdg-desktop-portal-validate-icon --sandbox --ruleset R --fd 3` with the data on fd 3.  With `--sandbox` the
validator runs itself again under bubblewrap, with no network, no IPC and a read-only `/usr`, so a decoder bug
can't reach the user's files.  On solnix the patch
`pkgs/illumos/desktop/portal/xdg-desktop-portal-1.20.4-solnix-sandbox-exec.patch` adds a meson option,
`-Dsolnix-sandbox-exec=<path>`, and with it the validators run themselves again under `solnix-sandbox-exec`
(the attr `solnix-sandbox`, source `src/solnix-sandbox/`) instead.

The launcher runs in two halves, because illumos's runtime linker needs `file_read` to map a program's libraries:
with an empty inheritable set the child dies in ld.so.1 before `main()` (measured).

1. The launcher forks the child into a new process contract with `CT_PR_NOORPHAN`, so the kernel kills the child
   when the launcher dies (bubblewrap's `--die-with-parent`); measured by killing the launcher.  The child starts a
   new session, keeps only descriptors 0 to 2 and a sync socket, gets a clean environment (only `--setenv` names),
   a core-size limit of zero, aslr and noexecstack inheritable, and an inheritable privilege set of `file_read` and
   `proc_secflags` alone.  It execs the program with `solnix-sandbox-drop.so` preloaded and lazy loading off.
2. The drop object's initializer runs after ld.so.1 has mapped everything and before the program's own code.  It
   locks aslr and noexecstack into the lower security-flag set, sets the permitted, inheritable and limit sets to
   the `--priv` list (empty by default), and reports on the sync socket.  The launcher then reads the child's four
   sets from `/proc/<pid>/priv`, and only if all of them are within the list does it send the `--fd` descriptors.
   A child that skipped the drop never gets its input: a 32-bit program (which ignores `LD_PRELOAD_64`) and a test
   drop object that reports without dropping are both refused (measured).

So the input reaches the validator only after the drop.  Initializers of libraries that run before the drop
object's do run with `file_read`, but at that point the process has no input to be subverted by.

Two details came out of the measurements.  A file-size limit of zero, the obvious way to stop writes, kills the
child with SIGXFSZ when its stdout is a file (the portal reads the validator's output through a pipe, but a test
harness redirects to a file), so there is none: with no `file_write` the child can't open a file to write anyway.
And without `file_read` glib can't open libc's iconv alias table to convert the C locale's codeset ("646") to
UTF-8, so GOption fails before the validator starts; the patch passes `CHARSET=UTF-8`, which glib reads instead.

### Measured

On an EC2 host booted into a main BE (e9c532dd world, kernel 0022), as nobody, three runs each:

- the attr's own self-test, run in its build: the sandboxed probe reads the brokered fd (14 bytes) and its open()
  of another file fails with EACCES, with E and L empty; the same probe run directly opens the file; the
  no-op drop object is refused; the child's environment holds only `--setenv` names;
- xdg-desktop-portal 1.20.4's `validate-icon.c`, patched and built against the store's gdk-pixbuf 2.44.8, called
  the way the portal calls it: a valid 64x64 PNG passes (`format=png width=64`), a PNG with a corrupt header is
  rejected, and a 1024x1024 PNG is rejected for its size;
- the negative control: the same validator with a line added after decoding that opens another readable file gets
  EACCES under the sandbox, and opens it when built without the helper;
- a live child: ppriv shows E, I, P and L empty; psecflags shows aslr and noexecstack in the lower set; it leads its
  own session and sits in its own contract.

The sound validator takes the same patch but needs GStreamer, which solnix doesn't ship yet; it is untested.  The
portal package itself is not built here: the patch and the meson flag go on its attr when that lands.

### Compared with bubblewrap

The validator under bubblewrap has its own mount, PID, IPC and network namespaces and sees only `/usr`.  Under
solnix-sandbox-exec it sees the whole file system but can't open anything in it (no `file_read`, `file_write`),
can't create sockets to the network (no `net_access`), can't fork or exec, and can't see or signal other
processes (no `proc_info`, `proc_session`, its own session).  What it still has: any descriptor it was handed, the
system calls that need no privilege (illumos has no syscall filter; Linux's validator gets none either, as
bubblewrap applies no seccomp filter of its own here), and memory up to the default limits.
