//! Run a program and stream its output as engine events.

use anyhow::{Context, Result};
use tokio::io::{AsyncBufReadExt, AsyncRead, BufReader};
use tokio::process::Command;
use tokio::sync::mpsc;

use crate::{Event, LogStream, Step};

/// How a run ended, plus solnix-install's last `FATAL:` line, which is the
/// error worth showing on the failure page.
pub(crate) struct Status {
    pub success: bool,
    pub code: Option<i32>,
    pub fatal: Option<String>,
}

impl Status {
    pub fn describe(&self) -> String {
        match self.code {
            Some(c) => format!("status {c}"),
            None => "a signal".into(),
        }
    }
}

/// Run `prog args` with `env` added, stdin from /dev/null, and send every
/// output line as [`Event::Log`].  With `step` set, solnix-install's step
/// counter lines also become [`Event::StepChanged`] and [`Event::Progress`].
pub(crate) async fn stream(
    prog: &str,
    args: &[String],
    env: &[(String, String)],
    events: &mpsc::Sender<Event>,
    step: Option<Step>,
) -> Result<Status> {
    let mut child = Command::new(prog)
        .args(args)
        .envs(env.iter().map(|(k, v)| (k, v)))
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .kill_on_drop(true)
        .spawn()
        .with_context(|| format!("starting {prog}"))?;
    let out = child.stdout.take().context("stdout pipe")?;
    let err = child.stderr.take().context("stderr pipe")?;
    let (o, e) = tokio::join!(
        pump(out, LogStream::Stdout, events, step),
        pump(err, LogStream::Stderr, events, step)
    );
    let st = child
        .wait()
        .await
        .with_context(|| format!("waiting for {prog}"))?;
    Ok(Status {
        success: st.success(),
        code: st.code(),
        fatal: e.or(o),
    })
}

/// Forward one pipe line by line; returns the last FATAL: message seen.
async fn pump(
    pipe: impl AsyncRead + Unpin,
    stream: LogStream,
    events: &mpsc::Sender<Event>,
    step: Option<Step>,
) -> Option<String> {
    let mut lines = BufReader::new(pipe).lines();
    let mut fatal = None;
    while let Ok(Some(line)) = lines.next_line().await {
        if let Some(f) = line.strip_prefix("FATAL: ") {
            fatal = Some(f.to_owned());
        }
        if let (Some(step), Some((n, total, text))) = (step, step_line(&line)) {
            let _ = events
                .send(Event::StepChanged {
                    step,
                    detail: text.to_owned(),
                })
                .await;
            let percent = progress(step.start_percent(), n, total);
            let _ = events.send(Event::Progress { percent, step }).await;
        }
        let _ = events.send(Event::Log { stream, line }).await;
    }
    fatal
}

/// solnix-install's step() line: `=== [N/T] text ===`.
fn step_line(line: &str) -> Option<(u32, u32, &str)> {
    let inner = line.strip_prefix("=== [")?.strip_suffix(" ===")?;
    let (count, text) = inner.split_once("] ")?;
    let (n, t) = count.split_once('/')?;
    Some((n.parse().ok()?, t.parse().ok()?, text))
}

/// Step N of T starting: `base` plus N-1 of T shares of the rest, so the bar
/// reaches 100 only when the run itself succeeds.
fn progress(base: u8, n: u32, total: u32) -> u8 {
    let span = u32::from(100 - base);
    let done = n.saturating_sub(1).min(total);
    (u32::from(base) + span * done / total.max(1)).min(99) as u8
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_solnix_install_steps() {
        assert_eq!(
            step_line("=== [3/9] partitioning c1t0d0 ==="),
            Some((3, 9, "partitioning c1t0d0"))
        );
        assert_eq!(step_line("=== creating admin user bob ==="), None);
        assert_eq!(step_line("=== [x/9] y ==="), None);
    }

    #[test]
    fn progress_is_monotonic_and_below_100() {
        let ps: Vec<u8> = (1..=12).map(|n| progress(10, n, 9)).collect();
        assert_eq!(ps[0], 10);
        assert!(ps.windows(2).all(|w| w[0] <= w[1]));
        assert!(ps.iter().all(|&p| p < 100));
    }

    #[tokio::test]
    async fn streams_lines_and_the_fatal_message() {
        let (tx, mut rx) = mpsc::channel(64);
        let script = "echo '=== [2/9] building ==='; echo out; echo 'FATAL: no disk' >&2; exit 3";
        let st = stream(
            "/bin/sh",
            &["-c".into(), script.into()],
            &[],
            &tx,
            Some(Step::Install),
        )
        .await
        .unwrap();
        drop(tx);
        assert!(!st.success);
        assert_eq!(st.code, Some(3));
        assert_eq!(st.fatal.as_deref(), Some("no disk"));
        let mut steps = 0;
        let mut logs = 0;
        while let Some(e) = rx.recv().await {
            match e {
                Event::StepChanged { detail, .. } => {
                    assert_eq!(detail, "building");
                    steps += 1;
                }
                Event::Log { .. } => logs += 1,
                Event::Progress { .. } => {}
            }
        }
        assert_eq!((steps, logs), (1, 3));
    }
}
