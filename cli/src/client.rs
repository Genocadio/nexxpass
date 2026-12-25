//! The socket to the NexxPass app: one JSON request, one JSON reply, each
//! framed by a 4-byte big-endian length (`docs/cli-env.md`, protocol v1).

use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::PathBuf;
use std::time::Duration;

use serde_json::{json, Map, Value};

pub const PROTOCOL: u64 = 1;
/// The app's own limit for one message.
const MAX_REPLY: usize = 1024 * 1024;

/// What went wrong, with a code callers can match and a sentence for people.
#[derive(Debug)]
pub struct Failure {
    pub code: String,
    pub message: String,
}

impl Failure {
    pub fn new(code: &str, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }
}

/// `$NXP_SOCKET`, or `~/.nxp-cli.sock`.
pub fn socket_path() -> PathBuf {
    if let Some(p) = std::env::var_os("NXP_SOCKET") {
        return PathBuf::from(p);
    }
    let home = std::env::var_os("HOME").unwrap_or_default();
    PathBuf::from(home).join(".nxp-cli.sock")
}

/// Sends `op` with `fields` and returns the reply's fields on success.
pub fn call(op: &str, fields: Value) -> Result<Map<String, Value>, Failure> {
    let path = socket_path();
    let mut stream = UnixStream::connect(&path).map_err(|_| {
        Failure::new(
            "no_app",
            format!(
                "NexxPass is not answering on {}. Open NexxPass and turn on \
                 Settings → Command Line.",
                path.display()
            ),
        )
    })?;
    // Long enough for the user to find Touch ID; the app gives up at 120 s.
    let _ = stream.set_read_timeout(Some(Duration::from_secs(130)));

    let mut body = match fields {
        Value::Object(m) => m,
        _ => Map::new(),
    };
    body.insert("v".into(), json!(PROTOCOL));
    body.insert("op".into(), json!(op));
    let bytes = serde_json::to_vec(&Value::Object(body))
        .map_err(|e| Failure::new("internal", e.to_string()))?;
    let len = u32::try_from(bytes.len())
        .map_err(|_| Failure::new("too_large", "The request is too large."))?;
    stream
        .write_all(&len.to_be_bytes())
        .and_then(|_| stream.write_all(&bytes))
        .map_err(|e| Failure::new("io", format!("Could not reach NexxPass: {e}")))?;

    let mut head = [0u8; 4];
    stream
        .read_exact(&mut head)
        .map_err(|e| Failure::new("io", format!("NexxPass did not answer: {e}")))?;
    let size = u32::from_be_bytes(head) as usize;
    if size == 0 || size > MAX_REPLY {
        return Err(Failure::new("io", "NexxPass sent an unreadable answer."));
    }
    let mut reply = vec![0u8; size];
    stream
        .read_exact(&mut reply)
        .map_err(|e| Failure::new("io", format!("NexxPass did not answer: {e}")))?;
    let value: Value = serde_json::from_slice(&reply)
        .map_err(|_| Failure::new("io", "NexxPass sent an unreadable answer."))?;
    let Value::Object(map) = value else {
        return Err(Failure::new("io", "NexxPass sent an unreadable answer."));
    };
    if map.get("ok") == Some(&Value::Bool(true)) {
        Ok(map)
    } else {
        let text = |k: &str| map.get(k).and_then(Value::as_str).unwrap_or("").to_string();
        let code = text("error");
        let message = text("message");
        Err(Failure::new(
            if code.is_empty() { "failed" } else { &code },
            if message.is_empty() {
                "NexxPass refused the request.".to_string()
            } else {
                message
            },
        ))
    }
}
