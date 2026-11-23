//! solnix install engine for cosmonaut-installer.
//!
//! This crate stands in for upstream's bootc engine (`cosmonaut-engine`) and
//! keeps its public shape (`InstallSpec`, `Event`, `Step`, `install()`), so the
//! GUI, the daemon and the CLI compile against it with small edits.  It does
//! what NixOS's Calamares module does with nixos-generate-config and
//! nixos-install, using solnix's own pair:
//!
//! 1. `solnix-generate-config --dir <stage> --host <h> --force` writes the
//!    hardware configuration and a flake into a staging directory.
//! 2. The engine replaces the generated configuration.nix with one built from
//!    the wizard's answers, and pins the flake's solnix input to the revision
//!    the live media was built from, so the closure substitutes from the
//!    media's own store.
//! 3. `pfexec solnix-install --flake <stage>#<h> --disk <d>` installs it, with
//!    the remaining answers in its environment and the passwords in a 0600
//!    file named by SOLNIX_PW_FILE.
//!
//! The engine runs unprivileged (in the installer daemon).  Only solnix-install
//! and reboot run as root, through an RBAC profile (pfexec).

use std::path::{Path, PathBuf};

use serde::{Deserialize, Serialize};
use tokio::sync::mpsc;
use tokio_util::sync::CancellationToken;

mod config;
pub mod probe;
mod run;

/// What the wizard collected.  The daemon receives it from the GUI or the CLI
/// as JSON over D-Bus and hands it to [`install`].
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct InstallSpec {
    /// Whole disk, as `/dev/dsk/<name>` (a name from `solnix-install --list-disks`).
    pub disk: PathBuf,
    /// A second whole disk for a two-way ZFS mirror; either disk boots alone.
    #[serde(default)]
    pub mirror: Option<PathBuf>,
    pub hostname: String,
    /// IANA zone name, e.g. `Europe/Berlin`.
    #[serde(default = "default_timezone")]
    pub timezone: String,
    #[serde(default)]
    pub encryption: Encryption,
    /// None locks the root account (*LK*); the admin user is then the way in.
    #[serde(default)]
    pub root_password: Option<String>,
    #[serde(default)]
    pub admin: Option<Admin>,
    /// Enable the COSMIC desktop on the installed system.  COSMIC on solnix
    /// needs the i915 driver at boot, so the GUI sets this only when the live
    /// session has a DRM device.
    #[serde(default)]
    pub desktop: bool,
}

fn default_timezone() -> String {
    "UTC".into()
}

/// An administrator: group staff, secondary group sysadmin, and the
/// "Primary Administrator" RBAC profile (pfexec, the illumos sudo).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Admin {
    pub name: String,
    pub password: String,
}

/// solnix-install's SOLNIX_ENCRYPT: none, or the home datasets under a ZFS
/// passphrase (the boot environment stays readable so the loader can boot it).
#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(tag = "type", rename_all = "kebab-case")]
pub enum Encryption {
    #[default]
    None,
    ZfsPassphrase {
        passphrase: String,
    },
}

impl Encryption {
    pub fn is_encrypted(&self) -> bool {
        !matches!(self, Encryption::None)
    }
}

/// One pipeline phase, sent as [`Event::StepChanged`] when it begins.
/// solnix-install's own numbered steps arrive as the detail of `Install`.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum Step {
    Prepare,
    Config,
    Install,
}

impl Step {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Prepare => "prepare",
            Self::Config => "config",
            Self::Install => "install",
        }
    }

    /// Percent when this step starts.  Install spans 10 to 100 and advances
    /// with solnix-install's `[N/9]` counter (see run.rs).
    pub fn start_percent(self) -> u8 {
        match self {
            Self::Prepare => 2,
            Self::Config => 5,
            Self::Install => 10,
        }
    }
}

/// Events streamed out of [`install`]; the daemon re-sends them as signals.
#[derive(Debug, Clone)]
pub enum Event {
    StepChanged {
        step: Step,
        detail: String,
    },
    Log {
        stream: LogStream,
        line: String,
    },
    /// Overall progress, 0 to 100, monotonic per install.
    Progress {
        percent: u8,
        step: Step,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LogStream {
    Stdout,
    Stderr,
    Engine,
}

impl LogStream {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Stdout => "stdout",
            Self::Stderr => "stderr",
            Self::Engine => "engine",
        }
    }
}

#[derive(Debug, thiserror::Error)]
pub enum EngineError {
    #[error("invalid spec: {0}")]
    InvalidSpec(String),
    #[error("prepare: {0}")]
    Prepare(#[source] anyhow::Error),
    #[error("config: {0}")]
    Config(#[source] anyhow::Error),
    #[error("install: {0}")]
    Install(#[source] anyhow::Error),
    #[error("cancelled by user")]
    Cancelled,
}

/// Where the programs live and where the engine stages its files.  The daemon's
/// SMF service sets these to the store paths its RBAC profile names, because
/// pfexec grants privilege by exact path.
pub(crate) struct Paths {
    pub install: String,
    pub generate_config: String,
    pub pfexec: String,
    pub stage: PathBuf,
}

impl Paths {
    pub(crate) fn from_env() -> Self {
        let var = |k: &str, d: &str| std::env::var(k).unwrap_or_else(|_| d.to_owned());
        Self {
            install: var(
                "SOLNIX_ENGINE_INSTALL",
                "/run/current-system/sw/bin/solnix-install",
            ),
            generate_config: var(
                "SOLNIX_ENGINE_GENERATE_CONFIG",
                "/run/current-system/sw/bin/solnix-generate-config",
            ),
            pfexec: var("SOLNIX_ENGINE_PFEXEC", "/usr/bin/pfexec"),
            stage: PathBuf::from(var("SOLNIX_ENGINE_STAGE", "/var/tmp/solnix-gui-install")),
        }
    }
}

/// Run the install.  Honors `cancel` until solnix-install starts; from then on
/// the target disk is being written, and the root-owned child cannot be stopped
/// from here, so a cancel is only logged.
pub async fn install(
    spec: InstallSpec,
    events: mpsc::Sender<Event>,
    cancel: CancellationToken,
) -> Result<(), EngineError> {
    validate_spec(&spec)?;
    let paths = Paths::from_env();
    let result = run_pipeline(&spec, &paths, &events, &cancel).await;
    if let Err(e) = &result {
        emit_log(&events, LogStream::Engine, format!("install failed: {e}")).await;
    }
    // The password file must not outlive the run, whatever happened.
    let _ = std::fs::remove_file(config::pw_file(&paths.stage));
    result
}

async fn run_pipeline(
    spec: &InstallSpec,
    paths: &Paths,
    events: &mpsc::Sender<Event>,
    cancel: &CancellationToken,
) -> Result<(), EngineError> {
    let cancelled = || cancel.is_cancelled().then_some(EngineError::Cancelled);

    // 1. A fresh staging directory, private to the daemon user.
    emit_step(
        events,
        Step::Prepare,
        format!("staging in {}", paths.stage.display()),
    )
    .await;
    config::fresh_stage(&paths.stage).map_err(EngineError::Prepare)?;
    if let Some(e) = cancelled() {
        return Err(e);
    }

    // 2. solnix-generate-config, then the answers on top of it.
    emit_step(
        events,
        Step::Config,
        format!("writing the configuration for {}", spec.hostname),
    )
    .await;
    let gen_args = config::generate_args(&paths.stage, &spec.hostname);
    let status = run::stream(&paths.generate_config, &gen_args, &[], events, None)
        .await
        .map_err(EngineError::Config)?;
    if !status.success {
        return Err(EngineError::Config(anyhow::anyhow!(
            "solnix-generate-config exited with {}",
            status.describe()
        )));
    }
    config::write_answers(&paths.stage, spec).map_err(EngineError::Config)?;
    if let Some(e) = cancelled() {
        return Err(e);
    }

    // 3. solnix-install, as root.  Past this point there is no cancel.
    emit_step(
        events,
        Step::Install,
        format!("installing onto {}", spec.disk.display()),
    )
    .await;
    let pw = config::write_pw_file(&paths.stage, spec).map_err(EngineError::Install)?;
    let mut args = vec![paths.install.clone()];
    args.extend(config::install_args(&paths.stage, spec));
    let env = config::install_env(spec, &pw);
    let status = run::stream(&paths.pfexec, &args, &env, events, Some(Step::Install))
        .await
        .map_err(EngineError::Install)?;
    if !status.success {
        let why = status.fatal.as_deref().unwrap_or("see the log");
        return Err(EngineError::Install(anyhow::anyhow!(
            "solnix-install exited with {}: {why}",
            status.describe()
        )));
    }
    let _ = events
        .send(Event::Progress {
            percent: 100,
            step: Step::Install,
        })
        .await;
    Ok(())
}

/// Reboot into the installed system (pfexec reboot: no logind here).
pub async fn reboot() -> anyhow::Result<()> {
    let paths = Paths::from_env();
    let st = tokio::process::Command::new(&paths.pfexec)
        .arg("/usr/sbin/reboot")
        .status()
        .await?;
    anyhow::ensure!(st.success(), "reboot exited with {st}");
    Ok(())
}

/// The checks that keep every answer safe to put in a Nix string, a shell
/// environment, or the password file.  solnix-install re-checks the disk and the
/// time zone against the machine.
fn validate_spec(spec: &InstallSpec) -> Result<(), EngineError> {
    let err = |m: String| Err(EngineError::InvalidSpec(m));
    for d in std::iter::once(&spec.disk).chain(spec.mirror.iter()) {
        if probe::disk_name(d).is_none() {
            return err(format!("disk must be /dev/dsk/<name>, got {}", d.display()));
        }
    }
    if spec.mirror.as_ref() == Some(&spec.disk) {
        return err("the mirror disk is the target disk".into());
    }
    let host = &spec.hostname;
    if host.is_empty()
        || host.len() > 63
        || !host.chars().all(|c| c.is_ascii_alphanumeric() || c == '-')
    {
        return err(format!(
            "host name {host:?}: 1 to 63 letters, digits and '-'"
        ));
    }
    if !valid_timezone(&spec.timezone) {
        return err(format!("time zone {:?} is not an IANA name", spec.timezone));
    }
    if let Some(a) = &spec.admin {
        if !valid_user(&a.name) {
            return err(format!(
                "user name {:?}: lowercase letters, digits, '-' and '_'",
                a.name
            ));
        }
        check_secret("admin password", &a.password, 6)?;
    }
    if let Some(p) = &spec.root_password {
        check_secret("root password", p, 6)?;
    }
    if spec.admin.is_none() && spec.root_password.is_none() {
        return err("set a root password or create an administrator, or nobody can log in".into());
    }
    if let Encryption::ZfsPassphrase { passphrase } = &spec.encryption {
        check_secret("encryption passphrase", passphrase, 8)?;
    }
    Ok(())
}

fn valid_timezone(tz: &str) -> bool {
    !tz.is_empty()
        && !tz.starts_with('/')
        && !tz.split('/').any(|p| p.is_empty() || p == "." || p == "..")
        && tz
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || "/_+-".contains(c))
}

fn valid_user(name: &str) -> bool {
    let mut cs = name.chars();
    matches!(cs.next(), Some('a'..='z' | '_'))
        && name.len() <= 32
        && cs.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-' || c == '_')
}

/// A secret goes into one line of the password file: no newline, and at least
/// the length the consumer (passwd, ZFS) requires.
fn check_secret(what: &str, s: &str, min: usize) -> Result<(), EngineError> {
    if s.chars().count() < min {
        return Err(EngineError::InvalidSpec(format!(
            "{what}: at least {min} characters"
        )));
    }
    if s.contains(['\n', '\r', '\0']) {
        return Err(EngineError::InvalidSpec(format!("{what}: no line breaks")));
    }
    Ok(())
}

async fn emit_step(events: &mpsc::Sender<Event>, step: Step, detail: String) {
    tracing::info!(step = step.as_str(), %detail, "step start");
    let _ = events.send(Event::StepChanged { step, detail }).await;
    let _ = events
        .send(Event::Progress {
            percent: step.start_percent(),
            step,
        })
        .await;
}

async fn emit_log(events: &mpsc::Sender<Event>, stream: LogStream, line: String) {
    let _ = events.send(Event::Log { stream, line }).await;
}

/// The staging directory's flake reference for `host`.
fn flake_ref(stage: &Path, host: &str) -> String {
    format!("{}#{host}", stage.display())
}

#[cfg(test)]
mod tests {
    use super::*;

    pub(crate) fn spec() -> InstallSpec {
        InstallSpec {
            disk: "/dev/dsk/c1t0d0".into(),
            mirror: None,
            hostname: "lap".into(),
            timezone: "Europe/Berlin".into(),
            encryption: Encryption::None,
            root_password: None,
            admin: Some(Admin {
                name: "alice".into(),
                password: "s3cret pw".into(),
            }),
            desktop: true,
        }
    }

    #[test]
    fn accepts_a_plain_spec() {
        assert!(validate_spec(&spec()).is_ok());
    }

    #[test]
    fn refuses_unsafe_answers() {
        let bad = |f: fn(&mut InstallSpec)| {
            let mut s = spec();
            f(&mut s);
            validate_spec(&s).is_err()
        };
        assert!(bad(|s| s.disk = "/dev/rdsk/c1t0d0p0".into()));
        assert!(bad(|s| s.disk = "/dev/dsk/../c1".into()));
        assert!(bad(|s| s.mirror = Some(s.disk.clone())));
        assert!(bad(|s| s.hostname = "a\"b".into()));
        assert!(bad(|s| s.timezone = "../../etc/passwd".into()));
        assert!(bad(|s| s.timezone = "Europe/\"x".into()));
        assert!(bad(|s| s.admin.as_mut().unwrap().name = "Alice".into()));
        assert!(bad(
            |s| s.admin.as_mut().unwrap().password = "a\nroot=x".into()
        ));
        assert!(bad(|s| s.admin = None));
        assert!(bad(|s| s.encryption = Encryption::ZfsPassphrase {
            passphrase: "short".into()
        }));
    }

    #[test]
    fn spec_json_defaults() {
        let s: InstallSpec =
            serde_json::from_str(r#"{"disk":"/dev/dsk/c1t0d0","hostname":"h"}"#).unwrap();
        assert_eq!(s.timezone, "UTC");
        assert_eq!(s.encryption, Encryption::None);
        assert!(!s.desktop && s.admin.is_none() && s.mirror.is_none());
    }
}
