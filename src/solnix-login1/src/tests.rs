//! Manager on a private session bus (run under dbus-run-session) with a recorder backend.  The order of events matters,
//! so the recorder and the signal watcher write into one log: a suspend must read PrepareForSleep(true), the delay
//! lock's release, the suspend itself, then PrepareForSleep(false).  The negative controls: another user is refused and
//! nothing runs; a block lock refuses the suspend and nothing runs; a lock that is never released holds the suspend for
//! InhibitDelayMaxSec and no longer.
use super::*;
use std::time::Instant;

type Log = Arc<Mutex<Vec<String>>>;

struct Rec { log: Log, uid: Arc<Mutex<u32>>, console: Option<u32>, s3: bool, lid: Arc<Mutex<Option<bool>>> }
impl Backend for Rec {
    fn creds<'a>(&'a self, _c: &'a Connection, _s: &'a str) -> Fut<'a, fdo::Result<(u32, u32)>> {
        let u = *self.uid.lock().unwrap();
        Box::pin(async move { Ok((u, 4321)) })
    }
    fn console_uid(&self) -> Option<u32> { self.console }
    fn can_suspend(&self) -> Fut<'_, bool> { let s = self.s3; Box::pin(async move { s }) }
    fn run(&self, a: Action) -> Fut<'_, Result<(), String>> {
        self.log.lock().unwrap().push(format!("run {a:?}"));
        Box::pin(async { Ok(()) })
    }
    fn lid_closed(&self) -> Fut<'_, Option<bool>> { let l = *self.lid.lock().unwrap(); Box::pin(async move { l }) }
}

struct T { log: Log, uid: Arc<Mutex<u32>>, lid: Arc<Mutex<Option<bool>>>, ctx: Arc<Ctx>, client: Connection, dest: String }

/// The service on its own connection, as uid `uid` (the console user is 1000), and a client connection.
async fn daemon(tag: &str, uid: u32, s3: bool, cfg: Config) -> T {
    let log: Log = Arc::new(Mutex::new(vec![]));
    let uidc = Arc::new(Mutex::new(uid));
    let lid = Arc::new(Mutex::new(None));
    let conn = zbus::connection::Builder::session().unwrap().build().await.expect("a session bus: run under dbus-run-session");
    let be = Rec { log: log.clone(), uid: uidc.clone(), console: Some(1000), s3, lid: lid.clone() };
    let ctx = Ctx::new(conn.clone(), Box::new(be), cfg);
    serve(&ctx).await.unwrap();
    let dest = format!("org.solnix.login1test.t{}{}", std::process::id(), tag);
    conn.request_name(dest.as_str()).await.unwrap();
    let client = zbus::connection::Builder::session().unwrap().build().await.unwrap();
    T { log, uid: uidc, lid, ctx, client, dest }
}

impl T {
    async fn proxy(&self) -> zbus::Proxy<'static> {
        zbus::proxy::Builder::new(&self.client).destination(self.dest.clone()).unwrap().path(PATH).unwrap()
            .interface("org.freedesktop.login1.Manager").unwrap().cache_properties(zbus::proxy::CacheProperties::No)
            .build().await.unwrap()
    }
    /// Log every PrepareForSleep / PrepareForShutdown into the shared log, in the order they arrive.
    async fn watch(&self) {
        let p = self.proxy().await;
        for name in ["PrepareForSleep", "PrepareForShutdown"] {
            let mut s = p.receive_signal(name).await.unwrap();
            let log = self.log.clone();
            tokio::spawn(async move {
                while let Some(m) = std::future::poll_fn(|cx| zbus::export::futures_core::Stream::poll_next(Pin::new(&mut s), cx)).await {
                    let start: bool = m.body().deserialize().unwrap();
                    log.lock().unwrap().push(format!("{name}({start})"));
                }
            });
        }
    }
    fn log(&self) -> Vec<String> { self.log.lock().unwrap().clone() }
    /// Wait (up to `secs`) until the log has `n` entries.
    async fn wait_log(&self, n: usize, secs: u64) -> Vec<String> {
        let end = Instant::now() + Duration::from_secs(secs);
        while self.log().len() < n && Instant::now() < end { tokio::time::sleep(Duration::from_millis(20)).await; }
        self.log()
    }
    async fn inhibit(&self, what: &str, mode: &str) -> Result<OwnedFd, zbus::Error> {
        let fd: zbus::zvariant::OwnedFd = self.proxy().await.call("Inhibit", &(what, "test", "testing", mode)).await?;
        Ok(fd.into())
    }
}

/// The log without a delay lock: the client may read PrepareFor*(true) after the action began (closing that gap is
/// what delay locks are for), so compare the entries as a set; PrepareForSleep(false) still comes last.
fn same_set(mut got: Vec<String>, want: &[&str]) {
    if want.last() == Some(&"PrepareForSleep(false)") { assert_eq!(got.last().map(String::as_str), Some("PrepareForSleep(false)"), "{got:?}"); }
    let mut w: Vec<String> = want.iter().map(|s| s.to_string()).collect();
    got.sort();
    w.sort();
    assert_eq!(got, w);
}

fn err_name(e: zbus::Error) -> String {
    match e { zbus::Error::MethodError(n, _, _) => n.to_string(), e => format!("other: {e}") }
}

#[test]
fn what_and_config_parse() {
    assert_eq!(parse_what("sleep"), Some(SLEEP));
    assert_eq!(parse_what("shutdown:sleep:handle-lid-switch"), Some(1 | 2 | 64));
    assert_eq!(parse_what("sleep:bogus"), None);
    assert_eq!(parse_what(""), None);
    assert_eq!(what_str(2 | 1), "shutdown:sleep");
    let c = parse_config("[Login]\nHandleLidSwitch=ignore\nInhibitDelayMaxSec=2\n").unwrap();
    assert_eq!(c, Config { lid_suspends: false, delay_max: Duration::from_secs(2) });
    assert_eq!(parse_config("").unwrap(), Config::default());
    assert!(parse_config("[Login]\nHandleLidSwitch=hibernate\n").is_err());
    assert!(parse_config("[Login]\nKillUserProcesses=yes\n").is_err());
}

#[tokio::test(flavor = "current_thread")]
async fn suspend_waits_for_the_delay_lock() {
    let t = daemon("delay", 1000, true, Config::default()).await;
    t.watch().await;
    let p = t.proxy().await;
    let lock = t.inhibit("sleep", "delay").await.unwrap();
    let list: Vec<(String, String, String, String, u32, u32)> = p.call("ListInhibitors", &()).await.unwrap();
    assert_eq!(list, vec![("sleep".into(), "test".into(), "testing".into(), "delay".into(), 1000, 4321)]);
    assert_eq!(p.get_property::<String>("DelayInhibited").await.unwrap(), "sleep");
    let () = p.call("Suspend", &(false,)).await.unwrap();
    // the client gets PrepareForSleep(true) and the suspend waits while it holds the lock
    assert_eq!(t.wait_log(1, 2).await, ["PrepareForSleep(true)"]);
    tokio::time::sleep(Duration::from_millis(500)).await;
    assert_eq!(t.log(), ["PrepareForSleep(true)"], "the suspend ran while a delay lock was held");
    // a second request while one is under way is refused, and so is a new delay lock on sleep
    assert_eq!(err_name(p.call::<_, _, ()>("Suspend", &(false,)).await.unwrap_err()), "org.freedesktop.login1.OperationInProgress");
    assert_eq!(err_name(t.inhibit("sleep", "delay").await.unwrap_err()), "org.freedesktop.login1.OperationInProgress");
    t.log.lock().unwrap().push("released".into());
    drop(lock);
    assert_eq!(t.wait_log(4, 2).await, ["PrepareForSleep(true)", "released", "run Suspend", "PrepareForSleep(false)"]);
    let list: Vec<(String, String, String, String, u32, u32)> = p.call("ListInhibitors", &()).await.unwrap();
    assert!(list.is_empty());
}

#[tokio::test(flavor = "current_thread")]
async fn a_lock_never_released_holds_the_suspend_for_the_max_only() {
    let t = daemon("max", 1000, true, Config { delay_max: Duration::from_secs(1), ..Config::default() }).await;
    t.watch().await;
    let _lock = t.inhibit("sleep", "delay").await.unwrap();
    let t0 = Instant::now();
    let () = t.proxy().await.call("Suspend", &(false,)).await.unwrap();
    assert_eq!(t.wait_log(3, 4).await, ["PrepareForSleep(true)", "run Suspend", "PrepareForSleep(false)"]);
    let waited = t0.elapsed();
    assert!(waited >= Duration::from_millis(900) && waited < Duration::from_secs(3), "{waited:?}");
}

#[tokio::test(flavor = "current_thread")]
async fn another_user_is_refused() {
    let t = daemon("neg", 1001, true, Config::default()).await;
    t.watch().await;
    let p = t.proxy().await;
    for m in ["Suspend", "PowerOff", "Reboot"] {
        assert_eq!(err_name(p.call::<_, _, ()>(m, &(false,)).await.unwrap_err()), "org.freedesktop.DBus.Error.AccessDenied", "{m}");
    }
    assert_eq!(p.call::<_, _, String>("CanSuspend", &()).await.unwrap(), "no");
    // a block lock on sleep is the console user's too; a delay lock is anyone's (logind's polkit defaults)
    assert_eq!(err_name(t.inhibit("sleep", "block").await.unwrap_err()), "org.freedesktop.DBus.Error.AccessDenied");
    drop(t.inhibit("sleep", "delay").await.unwrap());
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(t.log().is_empty(), "something ran for another user: {:?}", t.log());
    // the same calls as root go through
    *t.uid.lock().unwrap() = 0;
    assert_eq!(p.call::<_, _, String>("CanSuspend", &()).await.unwrap(), "yes");
    let () = p.call("PowerOff", &(false,)).await.unwrap();
    same_set(t.wait_log(2, 2).await, &["PrepareForShutdown(true)", "run PowerOff"]);
}

#[tokio::test(flavor = "current_thread")]
async fn a_block_lock_stops_the_suspend() {
    let t = daemon("block", 1000, true, Config::default()).await;
    t.watch().await;
    let p = t.proxy().await;
    let lock = t.inhibit("shutdown:sleep", "block").await.unwrap();
    assert_eq!(p.get_property::<String>("BlockInhibited").await.unwrap(), "shutdown:sleep");
    assert_eq!(err_name(p.call::<_, _, ()>("Suspend", &(false,)).await.unwrap_err()), "org.freedesktop.login1.BlockedByInhibitorLock");
    assert_eq!(err_name(p.call::<_, _, ()>("Reboot", &(false,)).await.unwrap_err()), "org.freedesktop.login1.BlockedByInhibitorLock");
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(t.log().is_empty(), "{:?}", t.log());
    drop(lock);
    tokio::time::sleep(Duration::from_millis(200)).await;
    let () = p.call("Suspend", &(false,)).await.unwrap();
    same_set(t.wait_log(3, 2).await, &["PrepareForSleep(true)", "run Suspend", "PrepareForSleep(false)"]);
}

#[tokio::test(flavor = "current_thread")]
async fn no_s3_no_suspend() {
    let t = daemon("nos3", 1000, false, Config::default()).await;
    let p = t.proxy().await;
    assert_eq!(p.call::<_, _, String>("CanSuspend", &()).await.unwrap(), "na");
    assert_eq!(p.call::<_, _, String>("CanReboot", &()).await.unwrap(), "yes");
    assert_eq!(err_name(p.call::<_, _, ()>("Suspend", &(false,)).await.unwrap_err()), "org.freedesktop.login1.SleepVerbNotSupported");
    assert_eq!(err_name(t.inhibit("idle", "delay").await.unwrap_err()), "org.freedesktop.DBus.Error.InvalidArgs");
    assert_eq!(err_name(t.inhibit("sleep", "weak").await.unwrap_err()), "org.freedesktop.DBus.Error.InvalidArgs");
    assert!(t.log().is_empty());
}

#[tokio::test(flavor = "current_thread")]
async fn the_lid_suspends_on_a_close_only() {
    let t = daemon("lid", 1000, true, Config::default()).await;
    t.watch().await;
    // closed at start: nothing (a laptop booted shut, on a dock)
    *t.lid.lock().unwrap() = Some(true);
    lid_tick(&t.ctx).await;
    *t.lid.lock().unwrap() = Some(false);
    lid_tick(&t.ctx).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(t.log().is_empty(), "{:?}", t.log());
    // a handle-lid-switch block lock (cosmic-comp's, with an external monitor) keeps it up
    let lock = t.inhibit("handle-lid-switch", "block").await.unwrap();
    *t.lid.lock().unwrap() = Some(true);
    lid_tick(&t.ctx).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(t.log().is_empty(), "{:?}", t.log());
    drop(lock);
    tokio::time::sleep(Duration::from_millis(100)).await;
    // open, then closed: suspend
    *t.lid.lock().unwrap() = Some(false);
    lid_tick(&t.ctx).await;
    *t.lid.lock().unwrap() = Some(true);
    lid_tick(&t.ctx).await;
    same_set(t.wait_log(3, 2).await, &["PrepareForSleep(true)", "run Suspend", "PrepareForSleep(false)"]);
    assert!(t.proxy().await.get_property::<bool>("LidClosed").await.unwrap());
}

#[tokio::test(flavor = "current_thread")]
async fn handle_lid_switch_ignore() {
    let t = daemon("lidign", 1000, true, Config { lid_suspends: false, ..Config::default() }).await;
    *t.lid.lock().unwrap() = Some(false);
    lid_tick(&t.ctx).await;
    *t.lid.lock().unwrap() = Some(true);
    lid_tick(&t.ctx).await;
    tokio::time::sleep(Duration::from_millis(200)).await;
    assert!(t.log().is_empty(), "{:?}", t.log());
}
