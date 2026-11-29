//! org.freedesktop.UPower.KbdBacklight over tphkey's keyboard light: /dev/leds/tpacpi::kbd_backlight/{brightness,
//! max_brightness}, the Linux sysfs names and format (a decimal value and a newline; a write is one decimal value).
//! COSMIC reads the keyboard light only through this interface (cosmic-settings-upower-subscription: the battery
//! applet's slider and cosmic-osd's OSD), at the path UPower's composite device uses.
//!
//! The behaviour follows UPower's up-device-kbd-backlight.c: SetBrightness refuses a negative value, clamps the rest to
//! [0, max], writes it, then emits BrightnessChanged and BrightnessChangedWithSource(value, "external").  A change made
//! elsewhere (Fn+Space in the EC, thinkpad-kbd-light) is found by the poll and announced with source "internal", as
//! UPower does for the LED's brightness_hw_changed.  As in UPower, anyone on the bus may set it.
use crate::Fut;
use std::path::PathBuf;
use std::sync::Arc;
use tokio::sync::Mutex;
use zbus::object_server::SignalEmitter;
use zbus::{fdo, interface, Connection};

pub const KBD: &str = "/org/freedesktop/UPower/KbdBacklight";
pub const LED_DIR: &str = "/dev/leds/tpacpi::kbd_backlight";

/// The seam to the light; tests swap in a recorder.
pub trait Light: Send + Sync {
    /// The current level, or None when the node can't be read.
    fn get(&self) -> Fut<'_, Option<i32>>;
    /// The highest level, or None when the node can't be read.
    fn max(&self) -> Fut<'_, Option<i32>>;
    /// Write a level in [0, max]; false when the write fails.
    fn set(&self, level: i32) -> Fut<'_, bool>;
}

/// The LED's two text nodes under one directory (LED_DIR on a ThinkPad with tphkey).
pub struct Led { pub dir: PathBuf }

/// Parse a sysfs-style value: decimal digits and an optional trailing newline.
pub fn parse_level(text: &str) -> Option<i32> {
    let t = text.strip_suffix('\n').unwrap_or(text);
    if t.is_empty() || !t.bytes().all(|b| b.is_ascii_digit()) { return None; }
    t.parse().ok()
}

impl Led {
    async fn read(&self, attr: &str) -> Option<i32> {
        parse_level(&tokio::fs::read_to_string(self.dir.join(attr)).await.ok()?)
    }
}

impl Light for Led {
    fn get(&self) -> Fut<'_, Option<i32>> { Box::pin(self.read("brightness")) }
    fn max(&self) -> Fut<'_, Option<i32>> { Box::pin(self.read("max_brightness")) }
    fn set(&self, level: i32) -> Fut<'_, bool> {
        let path = self.dir.join("brightness");
        Box::pin(async move {
            // One write(2) of the whole value: tphkey's write(9E) takes the value in a single write, as sysfs does.
            // Opened write-only with no O_CREAT: this runs as root, and a missing node must not become a file in /dev.
            let wrote = tokio::task::spawn_blocking(move || -> std::io::Result<bool> {
                use std::io::Write;
                let text = format!("{level}\n");
                let n = std::fs::OpenOptions::new().write(true).open(&path)?.write(text.as_bytes())?;
                Ok(n == text.len())
            });
            matches!(wrote.await, Ok(Ok(true)))
        })
    }
}

/// Does this host have the light?  Both nodes must be present; tphkey makes them only when the firmware has one.
pub fn present(dir: &std::path::Path) -> bool { dir.join("brightness").exists() && dir.join("max_brightness").exists() }

/// The object at KBD.  `last` is the level last announced, so the poll reports only changes made elsewhere.
pub struct Kbd { pub light: Box<dyn Light>, pub last: Mutex<Option<i32>> }

impl Kbd {
    pub fn new(light: Box<dyn Light>) -> Arc<Self> { Arc::new(Kbd { light, last: Mutex::new(None) }) }
}

/// The server object; an Arc so the poll can reach the same state.
pub struct KbdIface(pub Arc<Kbd>);

fn failed(what: &str) -> fdo::Error { fdo::Error::Failed(format!("solnix-power: {what} {LED_DIR}")) }

#[interface(name = "org.freedesktop.UPower.KbdBacklight")]
impl KbdIface {
    async fn get_brightness(&self) -> fdo::Result<i32> { self.0.light.get().await.ok_or_else(|| failed("cannot read")) }
    async fn get_max_brightness(&self) -> fdo::Result<i32> { self.0.light.max().await.ok_or_else(|| failed("cannot read")) }
    async fn set_brightness(&self, #[zbus(signal_emitter)] e: SignalEmitter<'_>, value: i32) -> fdo::Result<()> {
        if value < 0 { return Err(fdo::Error::InvalidArgs("brightness value must be non-negative".into())); }
        let max = self.0.light.max().await.ok_or_else(|| failed("cannot read"))?;
        let level = value.min(max);
        if !self.0.light.set(level).await { return Err(failed(&format!("error writing brightness {level} to"))); }
        *self.0.last.lock().await = Some(level);
        let _ = Self::brightness_changed(&e, level).await;
        let _ = Self::brightness_changed_with_source(&e, level, "external").await;
        Ok(())
    }
    #[zbus(signal)] async fn brightness_changed(e: &SignalEmitter<'_>, value: i32) -> zbus::Result<()>;
    #[zbus(signal)] async fn brightness_changed_with_source(e: &SignalEmitter<'_>, value: i32, source: &str) -> zbus::Result<()>;
}

/// Read the light; announce a level that differs from the last one announced (a change made outside this daemon).
/// The first read only records the level.
pub async fn poll(kbd: &Arc<Kbd>, conn: &Connection) {
    let Some(now) = kbd.light.get().await else { return };
    let mut last = kbd.last.lock().await;
    let changed = last.is_some_and(|l| l != now);
    *last = Some(now);
    drop(last);
    if !changed { return; }
    if let Ok(e) = SignalEmitter::new(conn, KBD) {
        let _ = KbdIface::brightness_changed(&e, now).await;
        let _ = KbdIface::brightness_changed_with_source(&e, now, "internal").await;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn levels() {
        assert_eq!(parse_level("2\n"), Some(2));
        assert_eq!(parse_level("0"), Some(0));
        assert_eq!(parse_level(""), None);
        assert_eq!(parse_level("\n"), None);
        assert_eq!(parse_level("-1\n"), None);
        assert_eq!(parse_level("1\n\n"), None);
        assert_eq!(parse_level("x"), None);
    }
}
