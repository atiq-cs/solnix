//! The files the engine writes into its staging directory, and the command
//! line and environment it gives solnix-install.  Everything here is pure
//! (paths in, files or values out), so the unit tests run anywhere.

use std::io::Write;
use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};

use crate::{probe, Encryption, InstallSpec};

/// The generated configuration lives in `<stage>/config`, the password file
/// next to it (never inside the flake, which solnix-install copies to the
/// target's /etc/nixos).
pub(crate) fn config_dir(stage: &Path) -> PathBuf {
    stage.join("config")
}

pub(crate) fn pw_file(stage: &Path) -> PathBuf {
    stage.join("passwords")
}

/// Recreate `stage` empty, mode 0700.  A previous run's directory (a retry
/// after a failure) is moved aside rather than deleted: it may hold clues.
pub(crate) fn fresh_stage(stage: &Path) -> Result<()> {
    if stage.exists() {
        let mut old = stage.as_os_str().to_owned();
        old.push(format!(".prev.{}", std::process::id()));
        std::fs::rename(stage, &old)
            .with_context(|| format!("moving {} aside", stage.display()))?;
        let _ = std::fs::remove_file(pw_file(Path::new(&old)));
    }
    std::fs::DirBuilder::new()
        .mode(0o700)
        .recursive(true)
        .create(stage)
        .with_context(|| format!("creating {}", stage.display()))
}

pub(crate) fn generate_args(stage: &Path, host: &str) -> Vec<String> {
    let dir = config_dir(stage).display().to_string();
    ["--dir", &dir, "--host", host, "--force"]
        .map(String::from)
        .to_vec()
}

/// Replace the generated configuration.nix with the wizard's answers, and pin
/// the flake to the media's own solnix revision.
pub(crate) fn write_answers(stage: &Path, spec: &InstallSpec) -> Result<()> {
    let dir = config_dir(stage);
    std::fs::write(dir.join("configuration.nix"), configuration_nix(spec))
        .context("writing configuration.nix")?;
    let flake = dir.join("flake.nix");
    let text = std::fs::read_to_string(&flake).context("reading the generated flake.nix")?;
    let release =
        std::env::var("SOLNIX_ENGINE_RELEASE").unwrap_or_else(|_| "/etc/solnix-release".into());
    let rev = std::fs::read_to_string(&release)
        .ok()
        .and_then(|r| media_revision(&r));
    let pinned = pin_flake(&text, rev.as_deref())?;
    std::fs::write(&flake, pinned).context("writing flake.nix")
}

/// The REVISION= line of /etc/solnix-release, when it is a full git hash.
fn media_revision(release: &str) -> Option<String> {
    let rev = release
        .lines()
        .find_map(|l| l.strip_prefix("REVISION="))?
        .trim();
    (rev.len() == 40 && rev.chars().all(|c| c.is_ascii_hexdigit())).then(|| rev.to_owned())
}

/// solnix-generate-config's flake follows the main branch.  Built from the
/// media's revision instead, the installed system is the one the media carries,
/// and its store paths substitute from the media store.  Without a revision
/// (a development build), the flake is left as generated.
fn pin_flake(text: &str, rev: Option<&str>) -> Result<String> {
    const ANCHOR: &str = "git+https://git.solnix.io/solnix.git?ref=main\"";
    let Some(rev) = rev else {
        return Ok(text.to_owned());
    };
    if text.matches(ANCHOR).count() != 1 {
        bail!("flake.nix: the solnix input is not the one solnix-generate-config writes");
    }
    Ok(text.replace(
        ANCHOR,
        &format!("git+https://git.solnix.io/solnix.git?ref=main&rev={rev}\""),
    ))
}

/// configuration.nix from the answers, in the shape NixOS's Calamares module
/// writes: the hardware import, host name, time zone, the administrator, and
/// the desktop.  Every interpolated value was checked by validate_spec to hold
/// only characters that need no escaping in a Nix string.
pub(crate) fn configuration_nix(spec: &InstallSpec) -> String {
    let mut c = String::new();
    c.push_str("# Written by the solnix graphical installer from your answers.  Edit it,\n");
    c.push_str("# then apply it with:  pfexec solnix-rebuild switch\n");
    c.push_str("{ config, lib, pkgs, ... }:\n{\n  imports = [ ./hardware-configuration.nix ];\n\n");
    c.push_str(&format!("  networking.hostName = \"{}\";\n", spec.hostname));
    c.push_str(&format!("  time.timeZone = \"{}\";\n", spec.timezone));
    if let Some(a) = &spec.admin {
        // The password is set by solnix-install into /etc/shadow, never here:
        // this file is world-readable on the installed system.
        c.push_str(&format!(
            "\n  users.users.{n} = {{\n    uid = 1000;\n    group = \"staff\";\n    home = \"/home/{n}\";\n    \
             createHome = true;\n    extraGroups = [ \"sysadmin\" ];\n    \
             profiles = [ \"Primary Administrator\" ];   # pfexec, the illumos sudo\n  }};\n",
            n = a.name
        ));
    }
    if spec.desktop {
        c.push_str("\n  # COSMIC needs the i915 driver at boot; cosmic-initial-setup runs at the first login.\n");
        c.push_str("  hardware.graphics.i915.attachAtBoot = true;\n");
        c.push_str("  services.desktopManager.cosmic.enable = true;\n");
        c.push_str("  environment.systemPackages = [ pkgs.solnix.cosmic-initial-setup ];\n");
    }
    c.push_str("}\n");
    c
}

/// The passwords, one `key=value` line each, in a new file of mode 0600 that
/// solnix-install reads (SOLNIX_PW_FILE) and the engine removes when it is done.
pub(crate) fn write_pw_file(stage: &Path, spec: &InstallSpec) -> Result<PathBuf> {
    let path = pw_file(stage);
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .with_context(|| format!("creating {}", path.display()))?;
    f.write_all(pw_lines(spec).as_bytes())
        .context("writing the password file")?;
    Ok(path)
}

fn pw_lines(spec: &InstallSpec) -> String {
    let mut s = String::new();
    if let Some(p) = &spec.root_password {
        s.push_str(&format!("root={p}\n"));
    }
    if let Some(a) = &spec.admin {
        s.push_str(&format!("admin={}\n", a.password));
    }
    if let Encryption::ZfsPassphrase { passphrase } = &spec.encryption {
        s.push_str(&format!("encrypt={passphrase}\n"));
    }
    s
}

/// solnix-install's arguments (after its own path).
pub(crate) fn install_args(stage: &Path, spec: &InstallSpec) -> Vec<String> {
    let disk = probe::disk_name(&spec.disk).unwrap_or_default().to_owned();
    let flake = crate::flake_ref(&config_dir(stage), &spec.hostname);
    vec!["--flake".into(), flake, "--disk".into(), disk]
}

/// solnix-install's environment: every question it would ask on a terminal,
/// answered, so it never waits for input.
pub(crate) fn install_env(spec: &InstallSpec, pw: &Path) -> Vec<(String, String)> {
    let mut env = vec![
        ("SOLNIX_PW_FILE", pw.display().to_string()),
        ("SOLNIX_TIMEZONE", spec.timezone.clone()),
        ("SOLNIX_NET", "wired".into()),
        ("SOLNIX_HOME_STYLE", "home".into()),
        ("SOLNIX_DESTROY_RPOOL", "n".into()),
        ("SOLNIX_DIAG_AUTO", "0".into()),
        (
            "SOLNIX_ENCRYPT",
            if spec.encryption.is_encrypted() {
                "home"
            } else {
                "none"
            }
            .into(),
        ),
    ];
    match spec.mirror.as_deref().and_then(probe::disk_name) {
        Some(m) => {
            env.push(("SOLNIX_POOL_LAYOUT", "mirror".into()));
            env.push(("SOLNIX_MIRROR_DISK", m.to_owned()));
        }
        None => env.push(("SOLNIX_POOL_LAYOUT", "single".into())),
    }
    if let Some(a) = &spec.admin {
        env.push(("SOLNIX_ADMIN_USER", a.name.clone()));
    }
    if spec.root_password.is_none() {
        env.push(("SOLNIX_ROOT_NO_PASSWORD", "1".into()));
    }
    env.into_iter().map(|(k, v)| (k.to_owned(), v)).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tests::spec;
    use crate::Admin;

    const GENERATED: &str =
        "{\n  inputs.solnix.url = \"git+https://git.solnix.io/solnix.git?ref=main\";\n}\n";
    const REV: &str = "a337c7596ebb4708ffa3b1118f73f0375df971fa";

    #[test]
    fn configuration_carries_the_answers() {
        let c = configuration_nix(&spec());
        assert!(c.contains("networking.hostName = \"lap\";"));
        assert!(c.contains("time.timeZone = \"Europe/Berlin\";"));
        assert!(c.contains("users.users.alice = {"));
        assert!(c.contains("profiles = [ \"Primary Administrator\" ];"));
        assert!(c.contains("services.desktopManager.cosmic.enable = true;"));
        assert!(
            !c.contains("s3cret"),
            "a password reached configuration.nix"
        );
        let mut s = spec();
        s.desktop = false;
        assert!(!configuration_nix(&s).contains("desktopManager"));
    }

    #[test]
    fn flake_pinned_to_the_media_revision() {
        let release = format!("NAME=solnix\nREVISION={REV}\nROLES=\n");
        let rev = media_revision(&release);
        assert_eq!(rev.as_deref(), Some(REV));
        let pinned = pin_flake(GENERATED, rev.as_deref()).unwrap();
        assert!(pinned.contains(&format!("?ref=main&rev={REV}\"")));
        assert_eq!(media_revision("REVISION=\n"), None);
        assert_eq!(pin_flake(GENERATED, None).unwrap(), GENERATED);
        assert!(pin_flake("{ }", Some(REV)).is_err());
    }

    #[test]
    fn passwords_only_in_the_file() {
        let mut s = spec();
        s.root_password = Some("r00tpass".into());
        s.encryption = Encryption::ZfsPassphrase {
            passphrase: "longpassphrase".into(),
        };
        assert_eq!(
            pw_lines(&s),
            "root=r00tpass\nadmin=s3cret pw\nencrypt=longpassphrase\n"
        );
        let env = install_env(&s, Path::new("/x/passwords"));
        assert!(env
            .iter()
            .all(|(_, v)| !v.contains("s3cret") && !v.contains("r00t")));
        assert!(env.contains(&("SOLNIX_ENCRYPT".into(), "home".into())));
        assert!(!env.iter().any(|(k, _)| k == "SOLNIX_ROOT_NO_PASSWORD"));
    }

    #[test]
    fn env_and_args_for_a_mirror_without_root_password() {
        let mut s = spec();
        s.mirror = Some("/dev/dsk/c2t0d0".into());
        s.admin = Some(Admin {
            name: "bob".into(),
            password: "pw123456".into(),
        });
        let env = install_env(&s, Path::new("/x/passwords"));
        let get = |k: &str| env.iter().find(|(kk, _)| kk == k).map(|(_, v)| v.as_str());
        assert_eq!(get("SOLNIX_POOL_LAYOUT"), Some("mirror"));
        assert_eq!(get("SOLNIX_MIRROR_DISK"), Some("c2t0d0"));
        assert_eq!(get("SOLNIX_ADMIN_USER"), Some("bob"));
        assert_eq!(get("SOLNIX_ROOT_NO_PASSWORD"), Some("1"));
        let args = install_args(Path::new("/st"), &s);
        assert_eq!(args, ["--flake", "/st/config#lap", "--disk", "c1t0d0"]);
    }

    #[test]
    fn pw_file_is_0600_and_never_reused() {
        use std::os::unix::fs::PermissionsExt;
        let d = std::env::temp_dir().join(format!("solnix-engine-test-{}", std::process::id()));
        fresh_stage(&d).unwrap();
        let p = write_pw_file(&d, &spec()).unwrap();
        assert_eq!(
            std::fs::metadata(&p).unwrap().permissions().mode() & 0o777,
            0o600
        );
        assert!(
            write_pw_file(&d, &spec()).is_err(),
            "an existing file was reused"
        );
        assert_eq!(
            std::fs::metadata(&d).unwrap().permissions().mode() & 0o777,
            0o700
        );
        std::fs::remove_file(&p).unwrap();
        std::fs::remove_dir(&d).unwrap();
    }
}
