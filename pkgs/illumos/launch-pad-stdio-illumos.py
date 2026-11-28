#!/usr/bin/env python3
# launch-pad-stdio-illumos.py <vendor dir>: on illumos, launch-pad's children inherit their parent's stdout and stderr
# instead of writing into pipes the parent reads. Each edit is GUARDED (a missing anchor FAILS, so a launch-pad bump
# cannot silently skip it), and .cargo-checksum.json is re-stamped.
#
# Why: launch-pad (cosmic-session's and cosmic-panel's process manager) pipes every child's stdout and stderr and relays
# the lines into its own log. The read end lives in the parent, so when the parent dies first, the child's next log
# line is a write to a broken pipe. At a COSMIC logout that is exactly what happens: cosmic-session drops its
# ProcessManager and kill_on_drop SIGKILLs cosmic-panel and cosmic-launcher, so the applets, the panel buttons and
# pop-launcher (their children) lose their Wayland server and their stderr reader in the same instant. Each logs the
# lost connection (wayland-backend's log_error! is eprintln!), the write fails with EPIPE, Rust's print macros panic on
# a failed write ("failed printing to stderr: Broken pipe (os error 32)"), and panic = "abort" turns that into SIGABRT
# and a core: 16 cores per logout in a nested solnix session (measured with dtrace), about 18 on the test laptop.
# Upstream reports the same chain whenever the panel dies (pop-os/cosmic-panel#655).
#
# The fix: Stdio::inherit() for stdout and stderr on illumos. Then every COSMIC process writes to the session log that
# start-cosmic opens (an O_APPEND file that outlives every process), a child's log line can never fail because its
# parent is gone, and a lost compositor ends each client through its existing error return (exit 1), not an abort.
# What changes: the on_stdout/on_stderr callbacks no longer see the child's lines (cosmic-session's re-log of
# them as info!/warn! and cosmic-panel's error!("<applet id>: ...")), so a line is written as the child wrote it, with
# no "applet id:" prefix. The lines still land in the same session log.
# pop-launcher needs no edit of its own: cosmic-launcher spawns it with the stderr it was given, now the session log.
import hashlib
import json
import os
import sys

V = sys.argv[1]
C = os.path.join(V, "launch-pad")
F = "src/lib.rs"
p = os.path.join(C, F)
s = open(p).read()


def edit(old, new, want):
    global s
    n = s.count(old)
    if n != want:
        sys.exit("FATAL: launch-pad-stdio-illumos: anchor x%d (want %d) in launch-pad/%s: %r" % (n, want, F, old[:90]))
    s = s.replace(old, new)


# The two spawns (start and restart): the parent's stdout and stderr on illumos, the pipes elsewhere.
PIPED = "\n            .stdout(Stdio::piped())\n            .stderr(Stdio::piped())\n"
edit("            .args(&process.args)\n            .envs(process.env.iter().map(|(k, v)| (k.as_str(), v.as_str())))" + PIPED,
     "            .args(&process.args)\n            .envs(process.env.iter().map(|(k, v)| (k.as_str(), v.as_str())))"
     "\n            .stdout(child_stdio())\n            .stderr(child_stdio())\n", 1)
edit("                .envs(process_data.process.env.clone())\n                .stdout(Stdio::piped())\n"
     "                .stderr(Stdio::piped())\n",
     "                .envs(process_data.process.env.clone())\n                .stdout(child_stdio())\n"
     "                .stderr(child_stdio())\n", 1)
# The loop's line readers: a child without pipes gets readers that are at EOF at once. The select! arms match only
# Ok(Some(line)), so an EOF reader disables its arm, exactly as an inherited stream should. Both arms (and the restart's
# reassignment) must have one type, so every reader is boxed: Lines<BufReader<Box<dyn AsyncRead + Unpin + Send>>>.
for indent in ("            ", "                                    "):
    edit("\n" + indent + "(Some(stdout), Some(stderr)) => (\n"
         + indent + "    BufReader::new(stdout).lines(),\n"
         + indent + "    BufReader::new(stderr).lines(),\n"
         + indent + "),\n",
         "\n" + indent + "(Some(stdout), Some(stderr)) => (\n"
         + indent + "    BufReader::new(Box::new(stdout) as ChildLines).lines(),\n"
         + indent + "    BufReader::new(Box::new(stderr) as ChildLines).lines(),\n"
         + indent + "),\n"
         + indent + "(None, None) if cfg!(target_os = \"illumos\") => (\n"
         + indent + "    BufReader::new(Box::new(tokio::io::empty()) as ChildLines).lines(),\n"
         + indent + "    BufReader::new(Box::new(tokio::io::empty()) as ChildLines).lines(),\n"
         + indent + "),\n", 1)
# The helpers, after the imports.
edit("new_key_type! { pub struct ProcessKey; }\n",
     "new_key_type! { pub struct ProcessKey; }\n\n"
     "/// The child's stdout and stderr. illumos: the parent's own, so a child never writes into a pipe that dies with\n"
     "/// its parent (a print to a broken pipe panics, and COSMIC's panic = \"abort\" makes that a core at every logout).\n"
     "fn child_stdio() -> Stdio {\n"
     "    if cfg!(target_os = \"illumos\") { Stdio::inherit() } else { Stdio::piped() }\n"
     "}\n\n"
     "/// The relay loop's line source: a child's pipe, or (illumos) an EOF reader for an inherited stream.\n"
     "type ChildLines = Box<dyn tokio::io::AsyncRead + Unpin + Send>;\n", 1)
open(p, "w").write(s)

ck = os.path.join(C, ".cargo-checksum.json")
sums = json.load(open(ck))
if F not in sums["files"]:
    sys.exit("FATAL: launch-pad-stdio-illumos: no checksum entry launch-pad/%s" % F)
sums["files"][F] = hashlib.sha256(open(p, "rb").read()).hexdigest()
json.dump(sums, open(ck, "w"))
print("launch-pad-stdio-illumos: launch-pad/%s" % F, file=sys.stderr)
