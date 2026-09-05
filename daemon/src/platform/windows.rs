use std::io::Write;
use std::process::{Command, Stdio};
use std::time::Duration;

use anyhow::{Result, bail};
use sha2::{Digest, Sha256};
use tokio::time::{MissedTickBehavior, interval};

use crate::clipboard_service::{
    ClipboardBackend, ClipboardReadResult, empty_payload, text_payload,
};
use crate::platform::ClipboardWatcher;

#[derive(Clone)]
pub(crate) struct WindowsClipboardBackend;

impl WindowsClipboardBackend {
    pub(crate) fn new() -> Self {
        Self
    }
}

impl ClipboardBackend for WindowsClipboardBackend {
    fn read(&self) -> Result<ClipboardReadResult> {
        let output = Command::new("powershell.exe")
            .args(["-NoProfile", "-Command", "Get-Clipboard -Raw"])
            .output()?;
        if !output.status.success() {
            return Ok(ClipboardReadResult {
                payload: empty_payload(),
                binary_data: None,
            });
        }

        let value = String::from_utf8_lossy(&output.stdout).into_owned();
        if value.is_empty() {
            return Ok(ClipboardReadResult {
                payload: empty_payload(),
                binary_data: None,
            });
        }

        Ok(ClipboardReadResult {
            payload: text_payload(value),
            binary_data: None,
        })
    }

    fn write_text(&self, value: &str) -> Result<()> {
        let mut child = Command::new("powershell.exe")
            .args([
                "-NoProfile",
                "-Command",
                "Set-Clipboard -Value ([Console]::In.ReadToEnd())",
            ])
            .stdin(Stdio::piped())
            .spawn()?;
        let mut stdin = child.stdin.take().expect("powershell stdin must be piped");
        stdin.write_all(value.as_bytes())?;
        drop(stdin);

        let status = child.wait()?;
        if !status.success() {
            bail!("Set-Clipboard failed with status {status}");
        }
        Ok(())
    }

    fn write_bytes(&self, mime_type: &str, bytes: &[u8]) -> Result<()> {
        if mime_type.starts_with("text/") {
            let value = String::from_utf8_lossy(bytes);
            return self.write_text(&value);
        }
        bail!("Windows clipboard binary write is not implemented yet: {mime_type}");
    }
}

pub(crate) struct WindowsClipboardWatcher {
    backend: WindowsClipboardBackend,
    last_fingerprint: Option<Vec<u8>>,
    tick: tokio::time::Interval,
}

impl WindowsClipboardWatcher {
    pub(crate) fn new() -> Result<Self> {
        let backend = WindowsClipboardBackend::new();
        let last_fingerprint = backend.read().ok().map(|clipboard| fingerprint(&clipboard));
        let mut tick = interval(Duration::from_millis(700));
        tick.set_missed_tick_behavior(MissedTickBehavior::Delay);
        Ok(Self {
            backend,
            last_fingerprint,
            tick,
        })
    }
}

impl ClipboardWatcher for WindowsClipboardWatcher {
    fn next_change<'a>(
        &'a mut self,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<()>> + Send + 'a>> {
        Box::pin(async move {
            loop {
                self.tick.tick().await;
                let current = self.backend.read()?;
                let next = fingerprint(&current);
                if self.last_fingerprint.as_deref() != Some(next.as_slice()) {
                    self.last_fingerprint = Some(next);
                    return Ok(());
                }
            }
        })
    }
}

fn fingerprint(clipboard: &ClipboardReadResult) -> Vec<u8> {
    let mut hasher = Sha256::new();
    hasher.update(clipboard.payload.to_string());
    if let Some(binary) = &clipboard.binary_data {
        hasher.update(binary);
    }
    hasher.finalize().to_vec()
}
