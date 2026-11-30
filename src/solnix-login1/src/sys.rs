//! The illumos side of solnix-login1: the caller's credentials from the bus, the console user, uadmin and init, and
//! acpi_drv's lid.  SOLNIX_LOGIN1_HOOK swaps the actions and the lid for a program (the end-to-end tests): it is run
//! as `<hook> suspend|poweroff|reboot|can-suspend|lid`, exit 0 for success, and for `lid` prints open, closed or none.
use crate::{Action, Backend, Fut};
use std::os::unix::fs::MetadataExt;
use std::path::PathBuf;
use zbus::{fdo, Connection};

/// The console user's VT: greetd's session worker points it at the session's VT and gives that VT to the user
/// (VT_SET_CONSUSER, then di_devperm_login), as login(1) does.  With no one logged in it is /dev/console, root's.
const CONSOLE_USER: &str = "/dev/vt/console_user";
/// acpi_drv's lid minor and its status ioctl (<sys/acpi_drv.h>: ACPI_DRV_IOC_LID_STATUS, an int, 0 = closed).  The
/// driver keeps the state current from the lid's ACPI notify.
const LID: &str = "/devices/pseudo/acpi_drv@0:lid";
const ACPI_DRV_IOC_LID_STATUS: libc::c_int = 7;

pub struct Real { pub hook: Option<PathBuf> }

/// Run a program, bounded; its exit status and stdout, or None if it couldn't be run or timed out.
async fn run(prog: &std::path::Path, args: &[&str], secs: u64) -> Option<(bool, String)> {
    let child = tokio::process::Command::new(prog).args(args).kill_on_drop(true).output();
    match tokio::time::timeout(std::time::Duration::from_secs(secs), child).await {
        Ok(Ok(o)) => Some((o.status.success(), String::from_utf8_lossy(&o.stdout).trim().to_string())),
        _ => None,
    }
}

fn lid_ioctl() -> Option<bool> {
    use std::os::fd::AsRawFd;
    let f = std::fs::File::open(LID).ok()?;
    let mut state: libc::c_int = 1;
    // SAFETY: the ioctl writes one int through the pointer, which outlives the call
    let rc = unsafe { libc::ioctl(f.as_raw_fd(), ACPI_DRV_IOC_LID_STATUS as _, &mut state as *mut libc::c_int) };
    (rc == 0).then_some(state == 0)
}

impl Backend for Real {
    fn creds<'a>(&'a self, conn: &'a Connection, sender: &'a str) -> Fut<'a, fdo::Result<(u32, u32)>> {
        Box::pin(async move {
            let dbus = fdo::DBusProxy::new(conn).await?;
            let name = zbus::names::BusName::try_from(sender).map_err(|e| fdo::Error::Failed(e.to_string()))?;
            let c = dbus.get_connection_credentials(name).await?;
            let uid = c.unix_user_id().ok_or_else(|| fdo::Error::Failed(format!("no uid for {sender}")))?;
            Ok((uid, c.process_id().unwrap_or(0)))
        })
    }
    fn console_uid(&self) -> Option<u32> {
        let p = std::env::var("SOLNIX_LOGIN1_CONSOLE").unwrap_or(CONSOLE_USER.into());
        std::fs::metadata(p).ok().map(|m| m.uid())
    }
    fn can_suspend(&self) -> Fut<'_, bool> {
        Box::pin(async move {
            match &self.hook {
                Some(h) => run(h, &["can-suspend"], 10).await.is_some_and(|r| r.0),
                // AD_CHECK_SUSPEND_TO_RAM: 0 once power.conf has S3-support enable and the platform can do S3
                None => run("/usr/sbin/uadmin".as_ref(), &["3", "21"], 10).await.is_some_and(|r| r.0),
            }
        })
    }
    fn run(&self, a: Action) -> Fut<'_, Result<(), String>> {
        Box::pin(async move {
            let (verb, prog, args): (&str, &str, &[&str]) = match a {
                // A_FREEZE AD_SUSPEND_TO_RAM: returns after the resume.  uadmin(8) audits the freeze and the thaw.
                Action::Suspend => ("suspend", "/usr/sbin/uadmin", &["3", "20"]),
                // init's orderly shutdown through SMF, as logind's PowerOff and Reboot start poweroff.target / reboot.target
                Action::PowerOff => ("poweroff", "/usr/sbin/init", &["5"]),
                Action::Reboot => ("reboot", "/usr/sbin/init", &["6"]),
            };
            let r = match &self.hook { Some(h) => run(h, &[verb], 600).await, None => run(prog.as_ref(), args, 600).await };
            match r {
                Some((true, _)) => Ok(()),
                Some((false, out)) => Err(format!("{verb}: exit status non-zero {out}")),
                None => Err(format!("{verb}: could not run it, or it timed out")),
            }
        })
    }
    fn lid_closed(&self) -> Fut<'_, Option<bool>> {
        Box::pin(async move {
            match &self.hook {
                Some(h) => match run(h, &["lid"], 10).await {
                    Some((true, s)) if s == "closed" => Some(true),
                    Some((true, s)) if s == "open" => Some(false),
                    _ => None,
                },
                None => tokio::task::spawn_blocking(lid_ioctl).await.ok().flatten(),
            }
        })
    }
}
