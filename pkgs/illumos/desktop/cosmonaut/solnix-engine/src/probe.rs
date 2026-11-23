//! The disks an install may target, from `solnix-install --list-disks`.

use std::path::{Path, PathBuf};

use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};

use crate::Paths;

/// One eligible whole disk.
#[derive(Debug, Clone, Serialize, Deserialize, PartialEq, Eq)]
pub struct DiskInfo {
    /// `/dev/dsk/<name>`.
    pub path: PathBuf,
    pub model: String,
    /// 0 when solnix-install could not read it (the install labels it anyway).
    pub size_bytes: u64,
    pub removable: bool,
}

/// The `<name>` of `/dev/dsk/<name>`, when it is a plain illumos disk name
/// (letters and digits only, so it is safe in a path, a shell word and a Nix
/// string).
pub fn disk_name(path: &Path) -> Option<&str> {
    let name = path.to_str()?.strip_prefix("/dev/dsk/")?;
    let ok = !name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric());
    ok.then_some(name)
}

/// Ask solnix-install (as root: it reads each disk's label) which disks an
/// install may use.  It applies the same rules as its own auto-detection: not
/// the running root disk, not the install medium.
pub async fn probe_disks() -> Result<Vec<DiskInfo>> {
    let paths = Paths::from_env();
    let out = tokio::process::Command::new(&paths.pfexec)
        .args([paths.install.as_str(), "--list-disks"])
        .stdin(std::process::Stdio::null())
        .output()
        .await
        .context("running solnix-install --list-disks")?;
    if !out.status.success() {
        bail!(
            "solnix-install --list-disks exited with {}: {}",
            out.status,
            String::from_utf8_lossy(&out.stderr).trim()
        );
    }
    parse_list(&String::from_utf8_lossy(&out.stdout))
}

/// Parse `--list-disks`: name, size in bytes, model, removable, tab-separated.
fn parse_list(text: &str) -> Result<Vec<DiskInfo>> {
    let mut disks = Vec::new();
    for line in text.lines().filter(|l| !l.is_empty()) {
        let f: Vec<&str> = line.split('\t').collect();
        let [name, size, model, removable] = f[..] else {
            bail!("--list-disks: want 4 fields, got {}: {line:?}", f.len());
        };
        let path = PathBuf::from(format!("/dev/dsk/{name}"));
        if disk_name(&path).is_none() {
            bail!("--list-disks: not a disk name: {name:?}");
        }
        disks.push(DiskInfo {
            path,
            model: model.to_owned(),
            size_bytes: size
                .parse()
                .with_context(|| format!("--list-disks: size {size:?}"))?,
            removable: removable == "yes",
        });
    }
    Ok(disks)
}

/// Human-readable size, binary units ("931.5 GiB").
pub fn human_size(bytes: u64) -> String {
    const UNITS: [&str; 5] = ["B", "KiB", "MiB", "GiB", "TiB"];
    let mut value = bytes as f64;
    let mut unit = 0;
    while value >= 1024.0 && unit < UNITS.len() - 1 {
        value /= 1024.0;
        unit += 1;
    }
    if unit == 0 {
        format!("{bytes} B")
    } else {
        format!("{value:.1} {}", UNITS[unit])
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_list_disks() {
        let d =
            parse_list("c1t0d0\t1000204886016\tSamsung SSD 980\tno\nc2t0d0\t0\t\tyes\n").unwrap();
        assert_eq!(d.len(), 2);
        assert_eq!(d[0].path, PathBuf::from("/dev/dsk/c1t0d0"));
        assert_eq!(
            (d[0].size_bytes, d[0].model.as_str(), d[0].removable),
            (1000204886016, "Samsung SSD 980", false)
        );
        assert!(d[1].removable && d[1].model.is_empty());
        assert!(parse_list("").unwrap().is_empty());
    }

    #[test]
    fn refuses_malformed_lines() {
        assert!(parse_list("c1t0d0\t12\tm\n").is_err());
        assert!(parse_list("../x\t12\tm\tno\n").is_err());
        assert!(parse_list("c1t0d0\tbig\tm\tno\n").is_err());
    }

    #[test]
    fn disk_names() {
        assert_eq!(disk_name(Path::new("/dev/dsk/c1t0d0")), Some("c1t0d0"));
        assert_eq!(disk_name(Path::new("/dev/dsk/c1t0d0s0;x")), None);
        assert_eq!(disk_name(Path::new("/dev/rdsk/c1t0d0")), None);
        assert_eq!(human_size(1000204886016), "931.5 GiB");
    }
}
