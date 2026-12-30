//! solnix-login1: the org.freedesktop.login1 subset COSMIC 1.11 calls, for illumos (docs/solnix-login1.md).  MIT.
//! NixOS answers these with systemd-logind; illumos has no systemd (seatd has the seat), so this is the stand-in.
//!   Manager.Suspend / PowerOff / Reboot (the panel's power applet, cosmic-osd, cosmic-idle's idle suspend through
//!     system_actions), CanSuspend / CanPowerOff / CanReboot, Inhibit (block and delay locks; the lock is the returned
//!     fd and lasts until every copy of it is closed), ListInhibitors, and the PrepareForSleep / PrepareForShutdown
//!     signals that cosmic-applet-time and cosmic-settings-daemon listen for.
//!   A suspend, as logind does it: PrepareForSleep(true), wait for the delay locks (InhibitDelayMaxSec at most), run
//!     `uadmin 3 20` (A_FREEZE, AD_SUSPEND_TO_RAM), then PrepareForSleep(false) once it returns on resume.
//!   The lid: acpi_drv's lid minor, read once a second; a close suspends unless HandleLidSwitch=ignore or a
//!     handle-lid-switch block lock is held (logind's LidSwitchIgnoreInhibited=yes: a sleep block lock doesn't stop it).
//!   Who may: no polkit.  The caller's uid comes from the bus (dbus-daemon has it from getpeerucred) and must be root or
//!     the console user, the owner of /dev/vt/console_user (polkit's allow_active for these actions).  Delay locks are
//!     open to every user, as logind's polkit policy has them (allow_any).
//!   Not served: sessions, seats and users (seatd owns the seat; nothing on solnix reads them), hibernate, scheduled
//!     shutdown, reboot-to-firmware.
//! Runs as root under SMF (services.logind).
mod sys;
#[cfg(test)]
mod tests;

use std::future::Future;
use std::os::fd::OwnedFd;
use std::pin::Pin;
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::sync::Notify;
use zbus::object_server::SignalEmitter;
use zbus::{fdo, interface, message::Header, Connection};

pub const PATH: &str = "/org/freedesktop/login1";
pub type Fut<'a, T> = Pin<Box<dyn Future<Output = T> + Send + 'a>>;

/// logind's inhibitor kinds (InhibitWhat), by name and bit, in its order.
const WHATS: [(&str, u32); 8] = [("shutdown", 1), ("sleep", 2), ("idle", 4), ("handle-power-key", 8),
    ("handle-suspend-key", 16), ("handle-hibernate-key", 32), ("handle-lid-switch", 64), ("handle-reboot-key", 128)];
const SHUTDOWN: u32 = 1;
const SLEEP: u32 = 2;
const IDLE: u32 = 4;
const HANDLE_LID_SWITCH: u32 = 64;

/// A colon-separated list of kinds ("sleep:shutdown") as bits; None for an empty list or an unknown name.
pub fn parse_what(s: &str) -> Option<u32> {
    s.split(':').try_fold(0, |acc, w| WHATS.iter().find(|(n, _)| *n == w).map(|(_, b)| acc | b)).filter(|b| *b != 0)
}

pub fn what_str(bits: u32) -> String {
    WHATS.iter().filter(|(_, b)| bits & b != 0).map(|(n, _)| *n).collect::<Vec<_>>().join(":")
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Action { Suspend, PowerOff, Reboot }
impl Action {
    /// The inhibitor kind that holds this action up.
    fn what(self) -> u32 { if self == Action::Suspend { SLEEP } else { SHUTDOWN } }
}

/// The two logind.conf [Login] keys this reads.  Defaults are logind's.
#[derive(Clone, Debug, PartialEq)]
pub struct Config { pub lid_suspends: bool, pub delay_max: Duration }
impl Default for Config {
    fn default() -> Self { Config { lid_suspends: true, delay_max: Duration::from_secs(5) } }
}

/// Parse logind.conf text (what services.logind writes).  Any other key is an error: the module only writes these two,
/// so another one is a typo or a setting this service would silently not honour.
pub fn parse_config(text: &str) -> Result<Config, String> {
    let mut c = Config::default();
    for line in text.lines().map(str::trim) {
        if line.is_empty() || line.starts_with('#') || line.starts_with(';') || line == "[Login]" { continue; }
        let (k, v) = line.split_once('=').ok_or_else(|| format!("not key=value: {line}"))?;
        match (k.trim(), v.trim()) {
            ("HandleLidSwitch", "suspend") => c.lid_suspends = true,
            ("HandleLidSwitch", "ignore") => c.lid_suspends = false,
            ("InhibitDelayMaxSec", n) => c.delay_max = Duration::from_secs(n.parse().map_err(|_| format!("InhibitDelayMaxSec={n}"))?),
            _ => return Err(format!("unsupported setting: {line}")),
        }
    }
    Ok(c)
}

/// The seam to the system; the tests swap in a recorder.
pub trait Backend: Send + Sync {
    /// The bus peer's uid and pid.
    fn creds<'a>(&'a self, conn: &'a Connection, sender: &'a str) -> Fut<'a, fdo::Result<(u32, u32)>>;
    /// The console user: the owner of the active VT, if there is one.
    fn console_uid(&self) -> Option<u32>;
    fn can_suspend(&self) -> Fut<'_, bool>;
    /// Carry out the action.  A suspend returns after the resume.
    fn run(&self, a: Action) -> Fut<'_, Result<(), String>>;
    /// Some(true) while the lid is closed; None without a lid.
    fn lid_closed(&self) -> Fut<'_, Option<bool>>;
}

pub struct Inhibitor { id: u64, what: u32, who: String, why: String, delay: bool, uid: u32, pid: u32 }

pub struct Ctx {
    pub conn: Connection,
    pub be: Box<dyn Backend>,
    pub cfg: Config,
    inhibitors: Mutex<(u64, Vec<Inhibitor>)>, // (the last id given out, the locks held)
    busy: Mutex<u32>,                         // the kind of the action under way, 0 for none
    changed: Notify,                          // a lock was released or an action finished
    lid: Mutex<Option<bool>>,                 // the lid as last read
}

impl Ctx {
    pub fn new(conn: Connection, be: Box<dyn Backend>, cfg: Config) -> Arc<Ctx> {
        Arc::new(Ctx { conn, be, cfg, inhibitors: Mutex::new((0, vec![])), busy: Mutex::new(0), changed: Notify::new(),
                       lid: Mutex::new(None) })
    }
    fn held(&self, what: u32, delay: bool) -> u32 {
        self.inhibitors.lock().unwrap().1.iter().filter(|i| i.delay == delay).fold(0, |acc, i| acc | i.what) & what
    }
    fn is_active(&self, uid: u32) -> bool { uid == 0 || self.be.console_uid() == Some(uid) }
    async fn caller(&self, hdr: &Header<'_>) -> Result<(u32, u32), Error> {
        let sender = hdr.sender().ok_or_else(|| Error::InvalidArgs("no sender".into()))?.to_string();
        self.be.creds(&self.conn, &sender).await.map_err(|e| Error::ZBus(e.into()))
    }
}

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.freedesktop")]
pub enum Error {
    #[zbus(error)]
    ZBus(zbus::Error),
    #[zbus(name = "DBus.Error.AccessDenied")]
    AccessDenied(String),
    #[zbus(name = "DBus.Error.InvalidArgs")]
    InvalidArgs(String),
    #[zbus(name = "login1.OperationInProgress")]
    OperationInProgress(String),
    #[zbus(name = "login1.SleepVerbNotSupported")]
    SleepVerbNotSupported(String),
    #[zbus(name = "login1.BlockedByInhibitorLock")]
    BlockedByInhibitorLock(String),
}

/// Start `a` in the background unless an action is already under way.  The caller has checked who asked and the block
/// locks.  The D-Bus call returns at once, as logind's does: the client isn't left waiting through the delay.
pub fn start(ctx: &Arc<Ctx>, a: Action) -> Result<(), Error> {
    {
        let mut busy = ctx.busy.lock().unwrap();
        if *busy != 0 { return Err(Error::OperationInProgress(format!("{} already in progress", what_str(*busy)))); }
        *busy = a.what();
    }
    let ctx = ctx.clone();
    tokio::spawn(async move { run_action(&ctx, a).await });
    Ok(())
}

/// PrepareFor*(true), the delay locks, the action, and PrepareFor*(false) when it comes back: always after a suspend,
/// and after a power-off or reboot only if it failed (one that worked leaves the system going down, still busy).
async fn run_action(ctx: &Arc<Ctx>, a: Action) {
    let sleep = a == Action::Suspend;
    prepare(ctx, sleep, true).await;
    if !wait_for_delays(ctx, a.what()).await {
        eprintln!("solnix-login1: delay locks on {} still held after {:?}; going ahead", what_str(a.what()), ctx.cfg.delay_max);
    }
    let r = ctx.be.run(a).await;
    if let Err(e) = &r { eprintln!("solnix-login1: {a:?} failed: {e}"); }
    if sleep || r.is_err() {
        prepare(ctx, sleep, false).await;
        *ctx.busy.lock().unwrap() = 0;
        ctx.changed.notify_waiters();
    }
}

async fn prepare(ctx: &Ctx, sleep: bool, start: bool) {
    let Ok(e) = SignalEmitter::new(&ctx.conn, PATH) else { return };
    let r = if sleep { Manager::prepare_for_sleep(&e, start).await } else { Manager::prepare_for_shutdown(&e, start).await };
    if let Err(err) = r { eprintln!("solnix-login1: PrepareFor{}({start}): {err}", if sleep { "Sleep" } else { "Shutdown" }); }
}

/// Wait until no delay lock of kind `what` is left, or InhibitDelayMaxSec has passed (false).
async fn wait_for_delays(ctx: &Ctx, what: u32) -> bool {
    let deadline = tokio::time::Instant::now() + ctx.cfg.delay_max;
    loop {
        // Note that notified() is created before the check: notify_waiters() wakes it even if it hasn't been polled yet.
        let changed = ctx.changed.notified();
        if ctx.held(what, true) == 0 { return true; }
        if tokio::time::timeout_at(deadline, changed).await.is_err() { return false; }
    }
}

/// A Suspend, PowerOff or Reboot call: root or the console user, the verb supported, and no block lock on it.
async fn request(ctx: &Arc<Ctx>, hdr: &Header<'_>, a: Action) -> Result<(), Error> {
    let (uid, _) = ctx.caller(hdr).await?;
    if !ctx.is_active(uid) { return Err(Error::AccessDenied(format!("solnix-login1: {a:?} is for root or the console user"))); }
    if a == Action::Suspend && !ctx.be.can_suspend().await {
        return Err(Error::SleepVerbNotSupported("Sleep verb 'suspend' not supported (uadmin 3 21: no S3)".into()));
    }
    if ctx.held(a.what(), false) != 0 { return Err(Error::BlockedByInhibitorLock("Operation denied due to active block inhibitor".into())); }
    start(ctx, a)
}

async fn can(ctx: &Ctx, hdr: &Header<'_>, a: Action) -> Result<String, Error> {
    if a == Action::Suspend && !ctx.be.can_suspend().await { return Ok("na".into()); }
    let (uid, _) = ctx.caller(hdr).await?;
    Ok(if ctx.is_active(uid) { "yes" } else { "no" }.into())
}

/// Keep the lock until the client's end of the pipe is closed (EOF on ours), then drop it.
async fn hold(ctx: Arc<Ctx>, rx: tokio::net::unix::pipe::Receiver, id: u64) {
    let mut buf = [0u8; 64];
    loop {
        if rx.readable().await.is_err() { break; }
        match rx.try_read(&mut buf) {
            Ok(0) => break,
            Ok(_) => continue,
            Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => continue,
            Err(_) => break,
        }
    }
    ctx.inhibitors.lock().unwrap().1.retain(|i| i.id != id);
    ctx.changed.notify_waiters();
}

/// One lid reading: a close (open before, closed now) suspends, per HandleLidSwitch.  A lid already closed when the
/// service starts does nothing, so a docked laptop that boots with its lid shut stays up.
pub async fn lid_tick(ctx: &Arc<Ctx>) {
    let Some(closed) = ctx.be.lid_closed().await else { return };
    let was = ctx.lid.lock().unwrap().replace(closed);
    if !closed || was != Some(false) || !ctx.cfg.lid_suspends { return; }
    // shortcut: a lid that stays closed after a resume is not acted on again (logind re-checks after HoldoffTimeoutSec
    // unless docked); add that once solnix can tell docked from undocked.
    if ctx.held(HANDLE_LID_SWITCH, false) != 0 { eprintln!("solnix-login1: lid closed; a handle-lid-switch lock is held"); return; }
    if !ctx.be.can_suspend().await { eprintln!("solnix-login1: lid closed; no suspend to RAM here (uadmin 3 21)"); return; }
    if let Err(e) = start(ctx, Action::Suspend) { eprintln!("solnix-login1: lid closed: {e}"); }
}

pub struct Manager(pub Arc<Ctx>);

#[interface(name = "org.freedesktop.login1.Manager")]
impl Manager {
    async fn suspend(&self, #[zbus(header)] hdr: Header<'_>, _interactive: bool) -> Result<(), Error> { request(&self.0, &hdr, Action::Suspend).await }
    async fn power_off(&self, #[zbus(header)] hdr: Header<'_>, _interactive: bool) -> Result<(), Error> { request(&self.0, &hdr, Action::PowerOff).await }
    async fn reboot(&self, #[zbus(header)] hdr: Header<'_>, _interactive: bool) -> Result<(), Error> { request(&self.0, &hdr, Action::Reboot).await }
    async fn can_suspend(&self, #[zbus(header)] hdr: Header<'_>) -> Result<String, Error> { can(&self.0, &hdr, Action::Suspend).await }
    async fn can_power_off(&self, #[zbus(header)] hdr: Header<'_>) -> Result<String, Error> { can(&self.0, &hdr, Action::PowerOff).await }
    async fn can_reboot(&self, #[zbus(header)] hdr: Header<'_>) -> Result<String, Error> { can(&self.0, &hdr, Action::Reboot).await }

    /// A lock of kind `what` ("sleep", "shutdown:sleep", ...), mode "block" or "delay", held until the fd is closed.
    async fn inhibit(&self, #[zbus(header)] hdr: Header<'_>, what: &str, who: &str, why: &str, mode: &str) -> Result<zbus::zvariant::OwnedFd, Error> {
        let ctx = &self.0;
        let bits = parse_what(what).ok_or_else(|| Error::InvalidArgs(format!("Invalid what specification {what}")))?;
        let delay = match mode { "delay" => true, "block" => false, _ => return Err(Error::InvalidArgs(format!("Invalid mode specification {mode}"))) };
        if delay && bits & !(SHUTDOWN | SLEEP) != 0 { return Err(Error::InvalidArgs("Delay inhibitors only supported for shutdown and sleep".into())); }
        let (uid, pid) = ctx.caller(&hdr).await?;
        // logind's polkit policy: delay locks and idle block locks for anyone, other block locks for the active session
        if !(delay || bits == IDLE) && !ctx.is_active(uid) { return Err(Error::AccessDenied(format!("solnix-login1: a {what} block lock is for root or the console user"))); }
        if delay && *ctx.busy.lock().unwrap() & bits != 0 { return Err(Error::OperationInProgress("The operation inhibition has been requested for is already running".into())); }
        let (r, w) = std::io::pipe().map_err(|e| Error::ZBus(zbus::Error::InputOutput(e.into())))?;
        let rx = tokio::net::unix::pipe::Receiver::from_owned_fd(OwnedFd::from(r)).map_err(|e| Error::ZBus(zbus::Error::InputOutput(e.into())))?;
        let id = {
            let mut g = ctx.inhibitors.lock().unwrap();
            g.0 += 1;
            let id = g.0;
            g.1.push(Inhibitor { id, what: bits, who: who.into(), why: why.into(), delay, uid, pid });
            id
        };
        tokio::spawn(hold(ctx.clone(), rx, id));
        Ok(OwnedFd::from(w).into())
    }

    async fn list_inhibitors(&self) -> Vec<(String, String, String, String, u32, u32)> {
        self.0.inhibitors.lock().unwrap().1.iter()
            .map(|i| (what_str(i.what), i.who.clone(), i.why.clone(), if i.delay { "delay" } else { "block" }.to_string(), i.uid, i.pid))
            .collect()
    }

    #[zbus(property(emits_changed_signal = "false"))]
    async fn block_inhibited(&self) -> String { what_str(self.0.held(u32::MAX, false)) }
    #[zbus(property(emits_changed_signal = "false"))]
    async fn delay_inhibited(&self) -> String { what_str(self.0.held(u32::MAX, true)) }
    #[zbus(property(emits_changed_signal = "const"), name = "InhibitDelayMaxUSec")]
    async fn inhibit_delay_max_usec(&self) -> u64 { self.0.cfg.delay_max.as_micros() as u64 }
    #[zbus(property(emits_changed_signal = "const"))]
    async fn handle_lid_switch(&self) -> String { if self.0.cfg.lid_suspends { "suspend" } else { "ignore" }.into() }
    #[zbus(property(emits_changed_signal = "false"))]
    async fn lid_closed(&self) -> bool { *self.0.lid.lock().unwrap() == Some(true) }
    #[zbus(property(emits_changed_signal = "false"))]
    async fn preparing_for_sleep(&self) -> bool { *self.0.busy.lock().unwrap() == SLEEP }
    #[zbus(property(emits_changed_signal = "false"))]
    async fn preparing_for_shutdown(&self) -> bool { *self.0.busy.lock().unwrap() == SHUTDOWN }

    #[zbus(signal)]
    async fn prepare_for_sleep(e: &SignalEmitter<'_>, start: bool) -> zbus::Result<()>;
    #[zbus(signal)]
    async fn prepare_for_shutdown(e: &SignalEmitter<'_>, start: bool) -> zbus::Result<()>;
}

pub async fn serve(ctx: &Arc<Ctx>) -> zbus::Result<()> {
    ctx.conn.object_server().at(PATH, Manager(ctx.clone())).await?;
    Ok(())
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Box<dyn std::error::Error>> {
    // --config <logind.conf> (services.logind writes one); --session: the session bus, for trying it out
    let (mut session, mut conf) = (false, None);
    let mut args = std::env::args().skip(1);
    while let Some(a) = args.next() {
        match a.as_str() {
            "--session" => session = true,
            "--config" => conf = Some(args.next().ok_or("--config needs a file")?),
            _ => return Err(format!("solnix-login1: unknown argument {a}").into()),
        }
    }
    let cfg = match &conf {
        Some(p) => parse_config(&std::fs::read_to_string(p).map_err(|e| format!("{p}: {e}"))?).map_err(|e| format!("{p}: {e}"))?,
        None => Config::default(),
    };
    let conn = if session { zbus::connection::Builder::session()? } else { zbus::connection::Builder::system()? }.build().await?;
    // SOLNIX_LOGIN1_HOOK: a program run in place of uadmin/init and the lid read (the tests; see sys.rs)
    let be = sys::Real { hook: std::env::var_os("SOLNIX_LOGIN1_HOOK").map(Into::into) };
    let ctx = Ctx::new(conn.clone(), Box::new(be), cfg);
    serve(&ctx).await?;
    conn.request_name("org.freedesktop.login1").await?;
    eprintln!("solnix-login1: on the bus as org.freedesktop.login1 (HandleLidSwitch={}, InhibitDelayMaxSec={}, suspend {})",
              if ctx.cfg.lid_suspends { "suspend" } else { "ignore" }, ctx.cfg.delay_max.as_secs(),
              if ctx.be.can_suspend().await { "available" } else { "not available" });
    // shortcut: the lid is polled once a second (acpi_drv posts a sysevent on a lid change but doesn't wake poll(2));
    // upgrade to a sysevent subscription (EC_pwrctl, ESC_pwrctl_add/remove for PNP0C0D) if a second of lag matters.
    loop {
        tokio::time::sleep(Duration::from_secs(1)).await;
        lid_tick(&ctx).await;
    }
}
