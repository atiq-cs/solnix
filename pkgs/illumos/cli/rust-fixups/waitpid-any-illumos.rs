// waitpid-any's illumos arm (lane port1): illumos has no pidfd and no kqueue EVFILT_PROC, so the handle keeps the process's
// /proc/<pid>/psinfo open and polls it. A pread of psinfo fails (ENOENT) once the process is gone and reaped, and a zombie's
// pr_nlwp is 0; either ends the wait. Polled every 100 ms, which is plenty for async-lsp's client monitor (it exits the
// server when the editor dies).
use std::fs::File;
use std::io::{Error, ErrorKind, Result};
use std::os::unix::fs::FileExt;
use std::time::{Duration, Instant};

pub type WaitHandle = File;

pub fn open(pid: i32) -> Result<WaitHandle> {
    if pid <= 0 {
        return Err(Error::new(ErrorKind::InvalidInput, format!("invalid PID {pid}")));
    }
    File::open(format!("/proc/{pid}/psinfo"))
}

// psinfo_t starts with pr_flag (int) then pr_nlwp (int): the live LWP count, 0 for a zombie (sys/procfs.h).
fn gone(f: &File) -> bool {
    let mut b = [0u8; 8];
    match f.read_at(&mut b, 0) {
        Ok(8) => i32::from_ne_bytes([b[4], b[5], b[6], b[7]]) == 0,
        _ => true,
    }
}

pub fn wait(f: &mut WaitHandle, timeout: Option<Duration>) -> Result<Option<()>> {
    let end = timeout.map(|t| Instant::now() + t);
    loop {
        if gone(f) {
            return Ok(Some(()));
        }
        if let Some(e) = end {
            if Instant::now() >= e {
                return Ok(None);
            }
        }
        std::thread::sleep(Duration::from_millis(100));
    }
}
