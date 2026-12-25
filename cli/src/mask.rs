//! `nxp run --mask`: the command's output with secret values hidden.
//!
//! Output is copied line by line (or in 8 KiB pieces when a line runs
//! longer), so a value split across that boundary, or printed encoded
//! (base64, URL-escaped, JSON-escaped), is not caught. It is a guard
//! against accidents in logs, not a security boundary.

use std::io::{BufRead, BufReader, Read, Write};
use std::process::{Command, ExitCode, Stdio};
use std::thread;

use crate::client::Failure;

pub fn run_masked(mut cmd: Command, secrets: Vec<String>) -> Result<ExitCode, Failure> {
    // Longest first, so a value that contains another is hidden whole.
    let mut secrets = secrets;
    secrets.sort_by_key(|s| std::cmp::Reverse(s.len()));

    let mut child = cmd
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| Failure::new("exec", format!("could not start the command: {e}")))?;
    ignore_terminal_signals();

    let out = child.stdout.take();
    let err = child.stderr.take();
    let s1 = secrets.clone();
    let t1 = out.map(|o| thread::spawn(move || pump(o, std::io::stdout(), &s1)));
    let t2 = err.map(|e| thread::spawn(move || pump(e, std::io::stderr(), &secrets)));
    let status = child
        .wait()
        .map_err(|e| Failure::new("exec", format!("the command could not be waited on: {e}")))?;
    for t in [t1, t2].into_iter().flatten() {
        let _ = t.join();
    }
    Ok(exit_code(status))
}

fn pump(from: impl Read, mut to: impl Write, secrets: &[String]) {
    let mut reader = BufReader::with_capacity(8192, from);
    let mut buf = Vec::new();
    loop {
        buf.clear();
        match reader.by_ref().take(8192).read_until(b'\n', &mut buf) {
            Ok(0) | Err(_) => return,
            Ok(_) => {
                let masked = mask(&buf, secrets);
                if to.write_all(&masked).and_then(|_| to.flush()).is_err() {
                    return;
                }
            }
        }
    }
}

/// `chunk` with every occurrence of a secret replaced by `****`.
pub fn mask(chunk: &[u8], secrets: &[String]) -> Vec<u8> {
    let mut out = chunk.to_vec();
    for s in secrets {
        let needle = s.as_bytes();
        if needle.is_empty() {
            continue;
        }
        let mut result = Vec::with_capacity(out.len());
        let mut i = 0;
        while i < out.len() {
            if out[i..].starts_with(needle) {
                result.extend_from_slice(b"****");
                i += needle.len();
            } else {
                result.push(out[i]);
                i += 1;
            }
        }
        out = result;
    }
    out
}

/// Ctrl-C and Ctrl-\ reach the whole foreground process group: the command
/// handles them, and nxp stays alive to copy its last output and exit code.
#[allow(unsafe_code)]
fn ignore_terminal_signals() {
    // SAFETY: installing SIG_IGN for two signals has no other effect; it is
    // done after the child is spawned, so the child keeps the defaults.
    unsafe {
        libc::signal(libc::SIGINT, libc::SIG_IGN);
        libc::signal(libc::SIGQUIT, libc::SIG_IGN);
    }
}

fn exit_code(status: std::process::ExitStatus) -> ExitCode {
    use std::os::unix::process::ExitStatusExt;
    if let Some(code) = status.code() {
        return ExitCode::from(u8::try_from(code).unwrap_or(1));
    }
    // Killed by a signal: report it the way shells do.
    ExitCode::from(128u8.saturating_add(u8::try_from(status.signal().unwrap_or(1)).unwrap_or(1)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hides_every_occurrence_longest_first() {
        let secrets = vec!["abcdef".to_string(), "abc1".to_string()];
        let out = mask(b"x abcdef y abc1 abcdef\n", &secrets);
        assert_eq!(out, b"x **** y **** ****\n");
    }
}
