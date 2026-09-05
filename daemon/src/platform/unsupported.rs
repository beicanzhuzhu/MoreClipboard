use std::time::Duration;

use anyhow::{Result, bail};
use tokio::time::sleep;

use crate::clipboard_service::{ClipboardBackend, ClipboardReadResult};
use crate::platform::ClipboardWatcher;

pub(crate) struct UnsupportedClipboardBackend;

impl UnsupportedClipboardBackend {
    pub(crate) fn new() -> Self {
        Self
    }
}

impl ClipboardBackend for UnsupportedClipboardBackend {
    fn read(&self) -> Result<ClipboardReadResult> {
        bail!("clipboard backend is not implemented for this platform")
    }

    fn write_text(&self, _value: &str) -> Result<()> {
        bail!("clipboard backend is not implemented for this platform")
    }

    fn write_bytes(&self, _mime_type: &str, _bytes: &[u8]) -> Result<()> {
        bail!("clipboard backend is not implemented for this platform")
    }
}

pub(crate) struct UnsupportedClipboardWatcher;

impl UnsupportedClipboardWatcher {
    pub(crate) fn new() -> Result<Self> {
        Ok(Self)
    }
}

impl ClipboardWatcher for UnsupportedClipboardWatcher {
    fn next_change<'a>(
        &'a mut self,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = Result<()>> + Send + 'a>> {
        Box::pin(async move {
            sleep(Duration::from_secs(3600)).await;
            bail!("clipboard watcher is not implemented for this platform")
        })
    }
}
