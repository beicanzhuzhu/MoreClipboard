use std::io::{Read, Write};
use std::process::{Command as StdCommand, Stdio};

use anyhow::{Result, anyhow};
use serde_json::json;
use tokio::io::{AsyncBufReadExt, BufReader, Lines};
use tokio::process::{Child, ChildStdout, Command};
use tracing::{debug, info, warn};
use wl_clipboard_rs::paste::{
    ClipboardType, Error as PasteError, MimeType, Seat, get_contents, get_mime_types_ordered,
};

use crate::clipboard_service::{
    ClipboardBackend, ClipboardReadResult, empty_payload, is_file_uri_mime, is_text_mime,
    parse_file_uris,
};
use crate::platform::ClipboardWatcher;

pub(crate) struct LinuxClipboardBackend;

impl LinuxClipboardBackend {
    pub(crate) fn new() -> Self {
        Self
    }

    fn read_bytes(&self, mime_type: &str) -> Result<Vec<u8>> {
        match get_contents(
            ClipboardType::Regular,
            Seat::Unspecified,
            MimeType::Specific(mime_type),
        ) {
            Ok((mut pipe, actual_mime_type)) => {
                let mut contents = Vec::new();
                pipe.read_to_end(&mut contents)?;
                debug!(
                    "read local clipboard via wl-clipboard-rs, requested_mime_type={}, actual_mime_type={}, bytes={}",
                    mime_type,
                    actual_mime_type,
                    contents.len()
                );
                Ok(contents)
            }
            Err(PasteError::NoSeats)
            | Err(PasteError::ClipboardEmpty)
            | Err(PasteError::NoMimeType) => Ok(Vec::new()),
            Err(error) => Err(error.into()),
        }
    }
}

impl ClipboardBackend for LinuxClipboardBackend {
    fn read(&self) -> Result<ClipboardReadResult> {
        let mime_types = match get_mime_types_ordered(ClipboardType::Regular, Seat::Unspecified) {
            Ok(mime_types) => mime_types,
            Err(PasteError::NoSeats) | Err(PasteError::ClipboardEmpty) => {
                return Ok(ClipboardReadResult {
                    payload: empty_payload(),
                    binary_data: None,
                });
            }
            Err(error) => return Err(error.into()),
        };

        debug!("offered clipboard mime types: {:?}", mime_types);

        if mime_types.is_empty() {
            return Ok(ClipboardReadResult {
                payload: empty_payload(),
                binary_data: None,
            });
        }

        if let Some(mime_type) = mime_types.iter().find(|mime| is_file_uri_mime(mime)) {
            let bytes = self.read_bytes(mime_type)?;
            let text = String::from_utf8_lossy(&bytes).into_owned();
            let uris = parse_file_uris(&text);

            if !uris.is_empty() {
                return Ok(ClipboardReadResult {
                    payload: json!({
                        "content_type": "file",
                        "value": uris.join("\n"),
                        "raw_value": text,
                        "uris": uris,
                    }),
                    binary_data: None,
                });
            }
        }

        if let Some(mime_type) = mime_types.iter().find(|mime| is_text_mime(mime)) {
            let bytes = self.read_bytes(mime_type)?;
            let text = String::from_utf8_lossy(&bytes).into_owned();

            return Ok(ClipboardReadResult {
                payload: json!({
                    "content_type": "text",
                    "value": text,
                }),
                binary_data: None,
            });
        }

        if let Some(mime_type) = mime_types.iter().find(|mime| mime.starts_with("image/")) {
            let bytes = self.read_bytes(mime_type)?;

            return Ok(ClipboardReadResult {
                payload: json!({
                    "content_type": "image",
                    "value": format!("[image bytes={}]", bytes.len()),
                    "size": bytes.len(),
                }),
                binary_data: Some(bytes),
            });
        }

        let mime_type = mime_types[0].clone();
        let bytes = self.read_bytes(&mime_type)?;
        warn!("reading clipboard as generic binary mime_type={mime_type}");

        Ok(ClipboardReadResult {
            payload: json!({
                "content_type": "binary",
                "value": format!("[binary bytes={}]", bytes.len()),
                "size": bytes.len(),
            }),
            binary_data: Some(bytes),
        })
    }

    fn write_text(&self, value: &str) -> Result<()> {
        self.write_bytes("text/plain;charset=utf-8", value.as_bytes())
    }

    fn write_bytes(&self, mime_type: &str, bytes: &[u8]) -> Result<()> {
        let mut child = StdCommand::new("wl-copy")
            .arg("--type")
            .arg(mime_type)
            .stdin(Stdio::piped())
            .spawn()?;
        let mut stdin = child.stdin.take().expect("wl-copy stdin must be piped");
        stdin.write_all(bytes)?;
        drop(stdin);
        let status = child.wait()?;
        if !status.success() {
            anyhow::bail!("wl-copy failed with status {status}");
        }
        Ok(())
    }
}

pub(crate) struct LinuxClipboardWatcher {
    child: Child,
    lines: Lines<BufReader<ChildStdout>>,
}

impl LinuxClipboardWatcher {
    pub(crate) fn new() -> Result<Self> {
        let mut child = Command::new("wl-paste")
            .arg("--watch")
            .arg("sh")
            .arg("-c")
            .arg("cat >/dev/null; printf '__CLIPBOARD_CHANGED__\\n'")
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .spawn()?;

        info!("clipboard monitor started with wl-paste --watch");

        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| anyhow!("failed to capture wl-paste stdout"))?;
        let lines = BufReader::new(stdout).lines();
        Ok(Self { child, lines })
    }
}

impl ClipboardWatcher for LinuxClipboardWatcher {
    fn next_change<'a>(
        &'a mut self,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<()>> + Send + 'a>> {
        Box::pin(async move {
            while let Some(line) = self.lines.next_line().await? {
                if line.trim() == "__CLIPBOARD_CHANGED__" {
                    return Ok(());
                }
            }

            let status = self.child.wait().await?;
            if status.success() {
                Err(anyhow!("wl-paste --watch exited"))
            } else {
                Err(anyhow!("wl-paste --watch exited with status {status}"))
            }
        })
    }
}
