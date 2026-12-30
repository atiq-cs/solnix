//! UPower and PowerProfiles on a private session bus (run under dbus-run-session) with a recorder backend: the kstats
//! are a real laptop's, power.conf is a string. Reads must match the kstats; a profile change by a seat member writes the cpupm
//! line and applies it once; a plain user's change is refused and nothing is written (the negative control). The
//! stored profile is a field of the recorder, as /var/lib is one copy for every boot environment.
use super::*;
use std::sync::Mutex as StdMutex;

const LIXI: &str = "acpi_drv:0:battery BIF0:bif_design_cap\t90090\nacpi_drv:0:battery BIF0:bif_last_cap\t83460\n\
acpi_drv:0:battery BIF0:bif_model\t5B11B79217\nacpi_drv:0:battery BIF0:bif_unit\t0\nacpi_drv:0:battery BIF0:bif_voltage\t15520\n\
acpi_drv:0:battery BST0:bst_rate\t12000\nacpi_drv:0:battery BST0:bst_rem_cap\t62040\nacpi_drv:0:battery BST0:bst_state\t1\n\
acpi_drv:0:battery BST0:bst_voltage\t16227\nacpi_drv:0:power:system power\tbattery\n";
const STOCK: &str = "autopm                  default\ncpupm                   enable\ncpu-threshold           1s\n";

struct Rec { conf: StdMutex<String>, applied: StdMutex<Vec<String>>, uid: StdMutex<u32>, stored: StdMutex<Option<String>> }
struct RecBe(Arc<Rec>);
impl Backend for RecBe {
    fn read_power(&self) -> Fut<'_, sys::Power> { Box::pin(async { sys::power_from_kstat(&sys::parse_kstat(LIXI)) }) }
    fn read_conf(&self) -> Option<String> { Some(self.0.conf.lock().unwrap().clone()) }
    fn apply_conf<'a>(&'a self, conf: &'a str) -> Fut<'a, bool> {
        *self.0.conf.lock().unwrap() = conf.to_string(); self.0.applied.lock().unwrap().push(conf.to_string()); Box::pin(async { true })
    }
    fn load_profile(&self) -> Option<String> { self.0.stored.lock().unwrap().clone() }
    fn store_profile(&self, profile: &str) { *self.0.stored.lock().unwrap() = Some(format!("{profile}\n")); }
    fn caller_uid<'a>(&'a self, _c: &'a Connection, _s: &'a str) -> Fut<'a, fdo::Result<u32>> { let u = *self.0.uid.lock().unwrap(); Box::pin(async move { Ok(u) }) }
    fn lid_present(&self) -> bool { true }
    fn user_in_group(&self, uid: u32, gid: u32) -> bool { uid == 4242 && gid == 30082 }   // 4242: in the seat group
}
struct SeatCtx;
impl SeatCtx { fn gid() -> Option<u32> { Some(30082) } }

fn recorder(conf: &str, stored: Option<&str>, uid: u32) -> Arc<Rec> {
    Arc::new(Rec { conf: StdMutex::new(conf.into()), applied: StdMutex::new(vec![]), uid: StdMutex::new(uid), stored: StdMutex::new(stored.map(String::from)) })
}

async fn daemon(tag: &str, uid: u32) -> (Arc<Rec>, Connection, String) { let (rec, _ctx, c, d) = daemon_ctx(tag, uid).await; (rec, c, d) }

async fn daemon_ctx(tag: &str, uid: u32) -> (Arc<Rec>, Arc<Ctx>, Connection, String) {
    let rec = recorder(STOCK, None, uid);
    let conn = zbus::connection::Builder::session().unwrap().build().await.expect("a session bus: run under dbus-run-session");
    let be = RecBe(rec.clone());
    let power = be.read_power().await;
    let ctx = Arc::new(Ctx { p: Mutex::new(power), profile: Mutex::new("balanced".into()), conn: conn.clone(), be: Box::new(be),
                             console_gid: SeatCtx::gid() });
    serve(&ctx, 1).await.unwrap();
    let name = format!("org.solnix.powertest.t{}{}", std::process::id(), tag);
    conn.request_name(name.as_str()).await.unwrap();
    (rec, ctx, zbus::connection::Builder::session().unwrap().build().await.unwrap(), name)
}

async fn get<T: TryFrom<OwnedValue>>(c: &Connection, dest: &str, path: &str, iface: &str, prop: &str) -> T where T::Error: Into<zbus::Error> {
    let p: zbus::Proxy = zbus::proxy::Builder::new(c).destination(dest.to_string()).unwrap().path(path.to_string()).unwrap()
        .interface(iface.to_string()).unwrap().cache_properties(zbus::proxy::CacheProperties::No).build().await.unwrap();
    p.get_property::<T>(prop).await.unwrap()
}

#[tokio::test(flavor = "current_thread")]
async fn reads_match_the_kstats() {
    let (_rec, c, d) = daemon("read", 1000).await;
    let up = zbus::Proxy::new(&c, d.clone(), UP, "org.freedesktop.UPower").await.unwrap();
    let disp: OwnedObjectPath = up.call("GetDisplayDevice", &()).await.unwrap();
    assert_eq!(disp.as_str(), DISPLAY);
    let devs: Vec<OwnedObjectPath> = up.call("EnumerateDevices", &()).await.unwrap();
    assert_eq!(devs.iter().map(|p| p.as_str().to_string()).collect::<Vec<_>>(), vec![AC.to_string(), bat_path(0)]);
    assert!(get::<bool>(&c, &d, UP, "org.freedesktop.UPower", "OnBattery").await);
    let pct: f64 = get(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "Percentage").await;
    assert!((pct - 74.33).abs() < 0.01, "{pct}");
    assert_eq!(get::<u32>(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "Type").await, 2);
    assert_eq!(get::<u32>(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "State").await, 2);
    assert_eq!(get::<i64>(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "TimeToEmpty").await, (62.04 / 12.0 * 3600.0) as i64);
    assert!(get::<bool>(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "IsPresent").await);
    assert!(!get::<bool>(&c, &d, AC, "org.freedesktop.UPower.Device", "Online").await);
    assert_eq!(get::<String>(&c, &d, DISPLAY, "org.freedesktop.UPower.Device", "IconName").await, "battery-level-70-symbolic");
    // every object answers GetAll (zbus's cache asks for it on the first read)
    for (p, i) in [(UP, "org.freedesktop.UPower"), (DISPLAY, "org.freedesktop.UPower.Device"), (AC, "org.freedesktop.UPower.Device"),
                   (bat_path(0).as_str(), "org.freedesktop.UPower.Device"), (PP, "org.freedesktop.UPower.PowerProfiles")] {
        let pr = fdo::PropertiesProxy::builder(&c).destination(d.clone()).unwrap().path(p.to_string()).unwrap().build().await.unwrap();
        let all = pr.get_all(zbus::names::InterfaceName::try_from(i).unwrap()).await.expect(p);
        assert!(all.len() >= 3, "{p} {i}: {} props", all.len());
    }
    assert_eq!(get::<String>(&c, &d, PP, "org.freedesktop.UPower.PowerProfiles", "ActiveProfile").await, "balanced");
}

#[tokio::test(flavor = "current_thread")]
async fn seat_member_sets_power_saver() {
    let (rec, c, d) = daemon("set", 4242).await;   // a seat member, not root
    let p = zbus::Proxy::new(&c, d.clone(), PP, "org.freedesktop.UPower.PowerProfiles").await.unwrap();
    p.set_property("ActiveProfile", "power-saver").await.expect("a seat member may set");
    let applied = rec.applied.lock().unwrap().clone();
    assert_eq!(applied.len(), 1, "applied once");
    assert_eq!(sys::profile_of(&applied[0]), "power-saver");
    assert!(applied[0].contains("cpu-threshold           1s") && applied[0].contains("autopm"), "other lines kept");
    assert_eq!(get::<String>(&c, &d, PP, "org.freedesktop.UPower.PowerProfiles", "ActiveProfile").await, "power-saver");
    assert_eq!(rec.stored.lock().unwrap().as_deref(), Some("power-saver\n"), "the choice is stored");
    // the same profile again applies nothing
    p.set_property("ActiveProfile", "power-saver").await.unwrap();
    assert_eq!(rec.applied.lock().unwrap().len(), 1);
    // an unknown profile is refused
    assert!(p.set_property("ActiveProfile", "turbo").await.is_err());
    assert_eq!(rec.applied.lock().unwrap().len(), 1);
    assert_eq!(rec.stored.lock().unwrap().as_deref(), Some("power-saver\n"));
    // the next start, in a boot environment whose own power.conf still has the stock line, comes up in power-saver
    let other_be = recorder(STOCK, rec.stored.lock().unwrap().as_deref(), 0);
    assert_eq!(restore(&RecBe(other_be.clone())).await, "power-saver");
    assert_eq!(sys::profile_of(&other_be.conf.lock().unwrap()), "power-saver");
}

#[tokio::test(flavor = "current_thread")]
async fn start_applies_the_stored_profile_or_balanced() {
    // stored performance, a power.conf that says balanced (an older boot environment's copy): rewritten once, other lines kept
    let r = recorder(STOCK, Some("performance\n"), 0);
    assert_eq!(restore(&RecBe(r.clone())).await, "performance");
    let applied = r.applied.lock().unwrap().clone();
    assert_eq!(applied.len(), 1);
    assert!(applied[0].contains("cpupm                   disable") && applied[0].contains("cpu-threshold           1s") && applied[0].contains("autopm"));
    // already in the stored profile: nothing is written
    assert_eq!(restore(&RecBe(r.clone())).await, "performance");
    assert_eq!(r.applied.lock().unwrap().len(), 1);
    // nothing stored, and a power.conf left on `cpupm disable`: balanced, and no choice is invented
    let hot = STOCK.replace("cpupm                   enable", "cpupm                   disable");
    let r = recorder(&hot, None, 0);
    assert_eq!(restore(&RecBe(r.clone())).await, "balanced");
    assert_eq!(*r.conf.lock().unwrap(), STOCK);
    assert_eq!(*r.stored.lock().unwrap(), None);
    // a torn state file is no choice
    let r = recorder(&hot, Some("perform"), 0);
    assert_eq!(restore(&RecBe(r.clone())).await, "balanced");
    // nothing stored and the stock file: nothing is written at all
    let r = recorder(STOCK, None, 0);
    assert_eq!(restore(&RecBe(r.clone())).await, "balanced");
    assert!(r.applied.lock().unwrap().is_empty());
}

#[tokio::test(flavor = "current_thread")]
async fn a_cpupm_line_changed_by_hand_is_reported_not_stored() {
    let (rec, ctx, c, d) = daemon_ctx("hand", 4242).await;
    *rec.conf.lock().unwrap() = sys::set_profile(STOCK, "performance").unwrap();
    poll(&ctx).await;
    assert_eq!(get::<String>(&c, &d, PP, "org.freedesktop.UPower.PowerProfiles", "ActiveProfile").await, "performance");
    assert_eq!(*rec.stored.lock().unwrap(), None, "a hand edit is not a choice");
    // choosing what power.conf already says rewrites nothing, and is stored
    let p = zbus::Proxy::new(&c, d.clone(), PP, "org.freedesktop.UPower.PowerProfiles").await.unwrap();
    p.set_property("ActiveProfile", "performance").await.unwrap();
    assert!(rec.applied.lock().unwrap().is_empty());
    assert_eq!(rec.stored.lock().unwrap().as_deref(), Some("performance\n"));
}

#[test]
fn the_state_file_round_trips() {
    let d = std::env::temp_dir().join(format!("solnix-power-state-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    let be = Real { conf: d.join("power.conf"), state: d.join("lib/solnix-power/profile") };
    assert_eq!(be.load_profile(), None);
    be.store_profile("power-saver");   // creates the directory
    assert_eq!(std::fs::read_to_string(d.join("lib/solnix-power/profile")).unwrap(), "power-saver\n");
    assert_eq!(sys::start_profile(be.load_profile().as_deref()), "power-saver");
    let _ = std::fs::remove_dir_all(&d);
}

#[tokio::test(flavor = "current_thread")]
async fn plain_user_is_refused_and_nothing_is_written() {
    let (rec, c, d) = daemon("deny", 1000).await;
    let p = zbus::Proxy::new(&c, d.clone(), PP, "org.freedesktop.UPower.PowerProfiles").await.unwrap();
    let e = p.set_property("ActiveProfile", "performance").await.expect_err("must be refused");
    assert!(e.to_string().contains("AccessDenied"), "{e}");
    assert!(rec.applied.lock().unwrap().is_empty(), "nothing applied");
    assert_eq!(*rec.conf.lock().unwrap(), STOCK, "power.conf unchanged");
    assert_eq!(*rec.stored.lock().unwrap(), None, "nothing stored");
}

// ---- org.freedesktop.UPower.KbdBacklight over a fake LED node (two text files, as tphkey serves them) ---------------

/// A fake /dev/leds/tpacpi::kbd_backlight: brightness and max_brightness files in a fresh directory.
fn fake_led(tag: &str, level: &str, max: &str) -> std::path::PathBuf {
    let d = std::env::temp_dir().join(format!("solnix-power-kbd-{}-{tag}", std::process::id()));
    let _ = std::fs::remove_dir_all(&d);
    std::fs::create_dir_all(&d).unwrap();
    std::fs::write(d.join("brightness"), level).unwrap();
    std::fs::write(d.join("max_brightness"), max).unwrap();
    d
}

/// The KbdBacklight object over `dir` on a private session bus; returns it, the server connection, a client connection
/// and the server's bus name.
async fn kbd_daemon(tag: &str, dir: &std::path::Path) -> (Arc<kbd::Kbd>, Connection, Connection, String) {
    let conn = zbus::connection::Builder::session().unwrap().build().await.expect("a session bus: run under dbus-run-session");
    let k = kbd::Kbd::new(Box::new(kbd::Led { dir: dir.to_path_buf() }));
    conn.object_server().at(kbd::KBD, kbd::KbdIface(k.clone())).await.unwrap();
    let name = format!("org.solnix.powertest.k{}{}", std::process::id(), tag);
    conn.request_name(name.as_str()).await.unwrap();
    (k, conn, zbus::connection::Builder::session().unwrap().build().await.unwrap(), name)
}

/// The next signal on `s` as (value, source), source "" for BrightnessChanged; None after 2 s.
async fn next_sig(s: &mut zbus::proxy::SignalStream<'_>) -> Option<(String, i32, String)> {
    use zbus::export::futures_core::Stream;
    let m = tokio::time::timeout(Duration::from_secs(2), std::future::poll_fn(|cx| std::pin::Pin::new(&mut *s).poll_next(cx)))
        .await.ok()??;
    let member = m.header().member().unwrap().to_string();
    let (v, src) = if member == "BrightnessChanged" { (m.body().deserialize::<i32>().unwrap(), String::new()) }
                   else { m.body().deserialize::<(i32, String)>().unwrap() };
    Some((member, v, src))
}

#[tokio::test(flavor = "current_thread")]
async fn kbd_reads_sets_and_announces() {
    let dir = fake_led("set", "2\n", "2\n");
    let (_k, _srv, c, d) = kbd_daemon("set", &dir).await;
    let p = zbus::Proxy::new(&c, d.clone(), kbd::KBD, "org.freedesktop.UPower.KbdBacklight").await.unwrap();
    assert_eq!(p.call::<_, _, i32>("GetMaxBrightness", &()).await.unwrap(), 2);
    assert_eq!(p.call::<_, _, i32>("GetBrightness", &()).await.unwrap(), 2);
    let mut s1 = p.receive_signal("BrightnessChanged").await.unwrap();
    let mut s2 = p.receive_signal("BrightnessChangedWithSource").await.unwrap();
    p.call::<_, _, ()>("SetBrightness", &(1i32)).await.expect("anyone may set it, as with UPower");
    assert_eq!(std::fs::read_to_string(dir.join("brightness")).unwrap(), "1\n", "one decimal value and a newline");
    assert_eq!(next_sig(&mut s1).await, Some(("BrightnessChanged".into(), 1, String::new())));
    assert_eq!(next_sig(&mut s2).await, Some(("BrightnessChangedWithSource".into(), 1, "external".into())));
    // above the maximum: clamped, as UPower does
    p.call::<_, _, ()>("SetBrightness", &(7i32)).await.unwrap();
    assert_eq!(std::fs::read_to_string(dir.join("brightness")).unwrap(), "2\n");
    assert_eq!(next_sig(&mut s1).await.map(|x| x.1), Some(2));
    // negative: refused, nothing written, nothing announced
    let e = p.call::<_, _, ()>("SetBrightness", &(-1i32)).await.expect_err("negative must be refused");
    assert!(e.to_string().contains("InvalidArgs"), "{e}");
    assert_eq!(std::fs::read_to_string(dir.join("brightness")).unwrap(), "2\n");
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test(flavor = "current_thread")]
async fn kbd_poll_announces_a_change_made_elsewhere_once() {
    let dir = fake_led("poll", "0\n", "2\n");
    let (k, srv, c, d) = kbd_daemon("poll", &dir).await;
    let p = zbus::Proxy::new(&c, d.clone(), kbd::KBD, "org.freedesktop.UPower.KbdBacklight").await.unwrap();
    let mut s = p.receive_signal("BrightnessChangedWithSource").await.unwrap();
    kbd::poll(&k, &srv).await;   // the first read only records the level
    std::fs::write(dir.join("brightness"), "2\n").unwrap();   // Fn+Space: the EC changes the light
    kbd::poll(&k, &srv).await;
    assert_eq!(next_sig(&mut s).await, Some(("BrightnessChangedWithSource".into(), 2, "internal".into())));
    kbd::poll(&k, &srv).await;   // unchanged: no signal (the negative control)
    assert_eq!(next_sig(&mut s).await, None);
    let _ = std::fs::remove_dir_all(&dir);
}

#[tokio::test(flavor = "current_thread")]
async fn kbd_write_failure_is_an_error() {
    let dir = fake_led("fail", "1\n", "2\n");
    std::fs::remove_file(dir.join("brightness")).unwrap();
    std::fs::create_dir(dir.join("brightness")).unwrap();   // a write to a directory fails, even as root
    let (_k, _srv, c, d) = kbd_daemon("fail", &dir).await;
    let p = zbus::Proxy::new(&c, d.clone(), kbd::KBD, "org.freedesktop.UPower.KbdBacklight").await.unwrap();
    let e = p.call::<_, _, ()>("SetBrightness", &(1i32)).await.expect_err("a failed write must fail the call");
    assert!(e.to_string().contains("error writing brightness 1"), "{e}");
    assert!(p.call::<_, _, i32>("GetBrightness", &()).await.is_err(), "an unreadable node is an error, not a level");
    // a node that went away: an error, and no regular file appears in its place (the daemon runs as root in /dev)
    std::fs::remove_dir(dir.join("brightness")).unwrap();
    assert!(p.call::<_, _, ()>("SetBrightness", &(1i32)).await.is_err());
    assert!(!dir.join("brightness").exists(), "a set must not create the node");
    let _ = std::fs::remove_dir_all(&dir);
}
