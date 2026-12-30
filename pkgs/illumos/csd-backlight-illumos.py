#!/usr/bin/env python3
# csd-backlight-illumos.py <src>: cosmic-settings-daemon's display backlight on illumos, each edit
# GUARDED (a missing anchor FAILS, so an upstream bump cannot silently skip it).
#
# On Linux csd finds the panel backlight through udev ("backlight" subsystem), reads
# /sys/class/backlight/<name>/{max_brightness,brightness,actual_brightness}, and sets the level
# through logind's Session.SetBrightness, which checks that the caller owns the active session.
# solnix has neither udev's backlight class nor logind. The i915 driver exposes the same
# attributes as text nodes, /dev/backlight/<name>/<attr> (src/drm-port/i915/i915_backlight.h),
# and logindevperm(5) makes brightness writable by the console user for the session, which is
# the rule logind enforces. So on illumos csd:
#   - enumerates /dev/backlight/* instead of udev (choose_best_backlight keeps Linux's pick, the
#     largest max_brightness);
#   - reads the attributes from /dev/backlight/<name>/ instead of /sys/class/backlight/<name>/;
#   - sets the level by writing the brightness node, where Linux calls logind;
#   - does not need a logind proxy for that (set_display_brightness skipped everything without one).
# Not done: hotplug of a backlight (udev's monitor). The panel backlight appears with the drm
# attach, before the session starts, and csd's udev monitor already fails with an Err on solnix.
import os
import sys

root = sys.argv[1]
done = []


def edit(path, old, new, count=1):
    p = os.path.join(root, path)
    s = open(p).read()
    if s.count(old) != count:
        sys.exit("FATAL: csd backlight: anchor x%d (want %d) in %s: %r" % (s.count(old), count, path, old[:90]))
    open(p, "w").write(s.replace(old, new))
    done.append(path)


BD = "src/brightness_device.rs"
MAIN = "src/main.rs"

# The attribute path: the sysfs class directory on Linux, the device directory on illumos.
edit(BD, "const BRIGHTNESS: u8 = 0x10;\n",
     "const BRIGHTNESS: u8 = 0x10;\n\n"
     "/// The directory holding a backlight's attribute files: sysfs's class directory on Linux; on\n"
     "/// illumos the driver's text nodes (/dev/backlight/<name>/<attr>, i915_backlight.h).\n"
     "#[cfg(not(target_os = \"illumos\"))]\n"
     "const CLASS_DIR: &str = \"/sys/class\";\n"
     "#[cfg(target_os = \"illumos\")]\n"
     "pub const CLASS_DIR: &str = \"/dev\";\n")
for attr in ("max_brightness", "brightness", "actual_brightness"):
    edit(BD, 'format!("/sys/class/{}/{}/%s", subsystem, sysname)' % attr,
         'format!("{}/{}/{}/%s", CLASS_DIR, subsystem, sysname)' % attr)

# The write: logind on Linux; on illumos, the brightness node, whose mode is the permission check.
# Both call sites (set_brightness and the visibility guard) go through set_level.
edit(BD, "    pub fn max_brightness(&self) -> i32 {\n",
     "    /// Set the backlight level: logind's Session.SetBrightness on Linux. On illumos, a write\n"
     "    /// of the decimal level to the brightness node, which the console user may write\n"
     "    /// (logindevperm), as logind lets the active session.\n"
     "    async fn set_level(\n"
     "        logind_session: Option<&LogindSessionProxy<'_>>,\n"
     "        subsystem: &str,\n"
     "        sysname: &str,\n"
     "        value: u32,\n"
     "    ) -> zbus::Result<()> {\n"
     "        #[cfg(target_os = \"illumos\")]\n"
     "        {\n"
     "            let _ = logind_session;\n"
     "            let path = format!(\"{}/{}/{}/brightness\", CLASS_DIR, subsystem, sysname);\n"
     "            fs::write(&path, format!(\"{}\\n\", value)).await?;\n"
     "            Ok(())\n"
     "        }\n"
     "        #[cfg(not(target_os = \"illumos\"))]\n"
     "        match logind_session {\n"
     "            Some(l) => l.set_brightness(subsystem, sysname, value).await,\n"
     "            None => Ok(()),\n"
     "        }\n"
     "    }\n\n"
     "    pub fn max_brightness(&self) -> i32 {\n")
edit(BD, "                logind_session\n                    .set_brightness(subsystem, sysname, current_target)\n                    .await?;\n",
     "                Self::set_level(logind_session, subsystem, sysname, current_target).await?;\n")
edit(BD, "            logind_session\n                .set_brightness(subsystem, sysname, clamped)\n                .await?;\n",
     "            Self::set_level(logind_session, subsystem, sysname, clamped).await?;\n")
edit(BD, "logind_session: &LogindSessionProxy<'_>,\n", "logind_session: Option<&LogindSessionProxy<'_>>,\n", count=2)

# set_display_brightness ran only with a logind proxy; the proxy is now optional below it.
edit(MAIN, "        if let Some(logind_session) = self.logind_session.as_ref() {\n"
           "            // Align with slider behavior",
     "        let logind_session = self.logind_session.as_ref();\n"
     "        if cfg!(target_os = \"illumos\") || logind_session.is_some() {\n"
     "            // Align with slider behavior")

# Enumeration: udev's backlight class on Linux; on illumos the /dev/backlight directory. The map
# keeps its udev::Device values (the monitor task holds them), so illumos goes around it.
edit(MAIN, "            let display_brightness_device = choose_best_backlight(&backlights).await;\n",
     "            #[cfg(not(target_os = \"illumos\"))]\n"
     "            let display_brightness_device = choose_best_backlight(&backlights).await;\n"
     "            #[cfg(target_os = \"illumos\")]\n"
     "            let display_brightness_device = choose_best_dev_backlight().await;\n")
edit(MAIN, "// Choose backlight with most \"precision\". This is what `light` does.\n",
     "/// The backlights under /dev/backlight (the i915 driver's, i915_backlight.h), chosen as\n"
     "/// choose_best_backlight chooses among udev's: the one with the largest max_brightness. No\n"
     "/// directory (no driver, or no panel) leaves the external (DDC) device, as no udev device does.\n"
     "#[cfg(target_os = \"illumos\")]\n"
     "async fn choose_best_dev_backlight() -> BrightnessDevice {\n"
     "    let mut best_backlight = None;\n"
     "    let mut best_max_brightness = 0;\n"
     "    let dir = format!(\"{}/backlight\", brightness_device::CLASS_DIR);\n"
     "    let mut names: Vec<String> = match std::fs::read_dir(&dir) {\n"
     "        Ok(entries) => entries\n"
     "            .filter_map(|e| e.ok()?.file_name().into_string().ok())\n"
     "            .collect(),\n"
     "        Err(err) => {\n"
     "            log::info!(\"No backlights in {}: {}\", dir, err);\n"
     "            Vec::new()\n"
     "        }\n"
     "    };\n"
     "    names.sort();\n"
     "    for sysname in names {\n"
     "        match BrightnessDevice::new(\"backlight\", sysname.clone()).await {\n"
     "            Ok(brightness_device) => {\n"
     "                if brightness_device.max_brightness() > best_max_brightness {\n"
     "                    best_max_brightness = brightness_device.max_brightness();\n"
     "                    best_backlight = Some(brightness_device);\n"
     "                }\n"
     "            }\n"
     "            Err(err) => log::error!(\"Failed to read max brightness of {}: {}\", sysname, err),\n"
     "        }\n"
     "    }\n"
     "    best_backlight.unwrap_or_else(BrightnessDevice::external)\n"
     "}\n\n"
     "// Choose backlight with most \"precision\". This is what `light` does.\n")

print("csd backlight illumos fixup: %s" % " ".join(sorted(set(done))), file=sys.stderr)
