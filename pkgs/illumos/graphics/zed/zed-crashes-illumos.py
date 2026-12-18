#!/usr/bin/env python3
"""zed-crashes-illumos.py <srctree> -- make Zed's `crashes` crate a no-op facade on illumos.

The crash reporter (crates/crashes) pulls minidumper, which pulls crash-context and minidumper's
unix/windows IPC socket layer; all three are cfg_if'd to linux/android/windows/macos with no other
arm, so none compile on illumos (crash-context's CrashContext is a platform-ABI signal-context type,
minidumper's ipc has no illumos socket backend, and minidump-writer has no backend either).  Porting
all three is out of scope and crash reporting is not essential to run the editor.

So on illumos replace crates/crashes/src/crashes.rs with a facade that keeps the exact public API
zed's main/zed crates call (init, force_backtrace, crash_server, panic_hook, the set_* helpers,
Client, and the plain data structs) but does nothing: no subprocess, no minidump, no IPC.  The
facade pulls none of minidumper/crash-handler, and the Cargo.toml edit drops those two dependencies
on illumos so the unsupported crates are never built.  force_backtrace keeps its real std-only
behaviour (set a panic hook that enables RUST_BACKTRACE).

Guarded to illumos+solaris via a not-any-known-os catch-all in Cargo.toml so other unhandled
targets also build the facade rather than failing on the unsupported crates.
"""
import sys

SRC = sys.argv[1]
CRATE = f"{SRC}/crates/crashes"

# Drop crash-handler + minidumper on illumos/solaris: move them out of the always-on
# [dependencies] into a cfg(any(known-OS)) target so they are pulled only where they compile.  The
# facade below uses neither.  Two edits: strip the two dep lines from [dependencies] (leaving the
# rest, which the facade still uses, unconditional), then add the target block before [lints] so
# it does not capture the following deps.
CARGO = f"{CRATE}/Cargo.toml"
cargo = open(CARGO, encoding="utf-8").read()
strip = ("[dependencies]\n"
         "crash-handler.workspace = true\n"
         "log.workspace = true\n"
         "minidumper.workspace = true\n")
keep = ("[dependencies]\n"
        "log.workspace = true\n")
if cargo.count(strip) != 1:
    sys.exit("FATAL: zed-crashes-illumos: crashes/Cargo.toml [dependencies] anchor not found")
cargo = cargo.replace(strip, keep)
# Insert the gated target block before [lints] (a stable section that follows all [dependencies]).
lints = "[lints]\n"
if cargo.count(lints) != 1:
    sys.exit("FATAL: zed-crashes-illumos: crashes/Cargo.toml [lints] anchor not found")
gated = ('# crash-handler/minidumper (and their crash-context + minidump-writer deps) have no illumos\n'
         '# backend; pull them only on the platforms that support them.  illumos builds the no-op\n'
         '# facade in src/crashes.rs instead.\n'
         '[target.\'cfg(any(target_os = "linux", target_os = "android", target_os = "windows", '
         'target_os = "macos"))\'.dependencies]\n'
         'crash-handler.workspace = true\n'
         'minidumper.workspace = true\n'
         '\n')
cargo = cargo.replace(lints, gated + lints)
open(CARGO, "w", encoding="utf-8").write(cargo)
print("zed-crashes-illumos: crashes/Cargo.toml deps gated", file=sys.stderr)

# The facade.  It replaces crashes.rs wholesale for this (illumos) build; the real implementation
# is unchanged for every other target because the fixup only runs here.  The signatures mirror the
# upstream crate exactly (so the zed/main callers compile), the bodies are no-ops.
FACADE = r'''//! No-op crash-reporter facade for illumos/Solaris.
//!
//! The real crates/crashes implementation drives minidumper + crash-context + minidump-writer,
//! none of which have an illumos backend.  Crash reporting is not essential to run the editor, so
//! on illumos this facade keeps the crate's public API (so the zed and main crates compile and
//! link) while doing nothing: no crash-handler subprocess, no minidump, no IPC.  force_backtrace
//! keeps its real std-only behaviour.
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::future::Future;
use std::panic::{self, Location};
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::time::Duration;

use system_specs::GpuSpecs;

/// Stand-in for minidumper::Client: the editor holds an Arc<Client> but never dumps on illumos.
pub struct Client;

pub const SENTRY_USER_ID: &str = "sentry[user][id]";

/// Force a backtrace to be printed on panic.  Pure std, so it works on illumos too.
pub fn force_backtrace() {
    let old_hook = panic::take_hook();
    panic::set_hook(Box::new(move |info| {
        unsafe { std::env::set_var("RUST_BACKTRACE", "1") };
        old_hook(info);
    }));
}

/// Install crash handling: a no-op on illumos.  Returns a ready future yielding an inert Client so
/// the caller's `spawn(init(...))` shape is unchanged.
pub fn init<F, S, C, P>(
    _crash_init: InitCrashHandler,
    _spawn: S,
    _socket_path: P,
    _wait_timer: C,
) -> impl Future<Output = Arc<Client>> + use<F, C, S, P>
where
    F: Future<Output = ()> + Send + Sync + 'static,
    C: (Fn(Duration) -> F) + Send + Sync + 'static,
    S: FnOnce(Pin<Box<dyn Future<Output = ()> + Send + 'static>>),
    P: FnOnce(u32) -> PathBuf,
{
    async { Arc::new(Client) }
}

/// The crash-handler subprocess entry point: never invoked on illumos (main only calls it in the
/// child process that init would have spawned, and init spawns none here).
pub fn crash_server(_socket: &Path, _logs_dir: PathBuf) {}

pub fn panic_hook(_crash_client: Arc<Client>, _message: &str, _location: Option<&Location>) {}

pub fn set_gpu_info(_crash_client: &Arc<Client>, _specs: GpuSpecs) {}

pub fn set_user_info(_crash_client: &Arc<Client>, _info: UserInfo) {}

pub fn set_tag(_crash_client: &Arc<Client>, _key: impl Into<String>, _value: Option<String>) {}

pub fn set_tags<K>(
    _crash_client: &Arc<Client>,
    _tags: impl IntoIterator<Item = (K, Option<String>)>,
) where
    K: Into<String>,
{
}

pub fn shutdown_crash_handler(_crash_client: &Arc<Client>) {}

#[derive(Debug, Clone)]
pub struct UserInfo {
    pub metrics_id: Option<String>,
    pub is_staff: Option<bool>,
}

#[derive(Debug, Deserialize, Serialize, Clone)]
pub struct InitCrashHandler {
    pub session_id: String,
    pub zed_version: String,
    pub binary: String,
    pub release_channel: String,
    pub commit_sha: String,
}

#[derive(Debug, Deserialize, Serialize, Clone)]
pub struct CrashInfo {
    pub init: InitCrashHandler,
    pub panic: Option<CrashPanic>,
    pub minidump_error: Option<String>,
    pub abort_message: Option<String>,
    pub gpus: Vec<system_specs::GpuInfo>,
    pub active_gpu: Option<system_specs::GpuSpecs>,
    pub tags: BTreeMap<String, String>,
}

#[derive(Deserialize, Serialize, Debug, Clone)]
pub struct CrashPanic {
    pub message: String,
    pub span: String,
}

#[derive(Debug, Deserialize, Serialize, Clone, Copy)]
pub struct AbortMessageLocation {
    pub pid: u32,
    pub address: u64,
}
'''

open(f"{CRATE}/src/crashes.rs", "w", encoding="utf-8").write(FACADE)
print("zed-crashes-illumos: wrote no-op crashes.rs facade", file=sys.stderr)
print("zed-crashes-illumos applied", file=sys.stderr)
