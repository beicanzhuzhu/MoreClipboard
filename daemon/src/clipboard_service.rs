use std::path::Path;

use anyhow::Result;
use serde_json::{Value, json};

use crate::platform::PlatformClipboardBackend;

pub struct ClipboardService {
    backend: Box<dyn ClipboardBackend>,
}

pub trait ClipboardBackend: Send + Sync {
    fn read(&self) -> Result<ClipboardReadResult>;
    fn write_text(&self, value: &str) -> Result<()>;
    fn write_bytes(&self, mime_type: &str, bytes: &[u8]) -> Result<()>;
}

pub struct ClipboardReadResult {
    pub payload: Value,
    pub binary_data: Option<Vec<u8>>,
}

impl ClipboardService {
    pub fn new() -> Self {
        Self {
            backend: Box::new(PlatformClipboardBackend::new()),
        }
    }

    pub fn read_local(&self) -> Result<ClipboardReadResult> {
        self.backend.read()
    }

    pub fn write_local(&self, value: &str) -> Result<()> {
        self.backend.write_text(value)
    }

    pub fn write_bytes_local(&self, mime_type: &str, bytes: &[u8]) -> Result<()> {
        self.backend.write_bytes(mime_type, bytes)
    }
}

impl Default for ClipboardService {
    fn default() -> Self {
        Self::new()
    }
}

pub(crate) fn empty_payload() -> Value {
    json!({
        "content_type": "empty",
        "value": "",
    })
}

#[cfg(target_os = "windows")]
pub(crate) fn text_payload(value: impl Into<String>) -> Value {
    json!({
        "content_type": "text",
        "value": value.into(),
    })
}

pub(crate) fn is_file_uri_mime(mime_type: &str) -> bool {
    matches!(
        mime_type,
        "text/uri-list" | "x-special/gnome-copied-files" | "application/x-kde4-urilist"
    )
}

pub(crate) fn parse_file_uris(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .filter(|line| !matches!(*line, "copy" | "cut" | "move"))
        .filter(|line| line.starts_with("file://") || Path::new(line).is_absolute())
        .map(ToOwned::to_owned)
        .collect()
}

pub(crate) fn is_text_mime(mime_type: &str) -> bool {
    mime_type == "UTF8_STRING"
        || mime_type == "STRING"
        || mime_type.starts_with("text/")
        || mime_type.contains("json")
        || mime_type.contains("xml")
}

#[cfg(test)]
mod tests {
    use super::parse_file_uris;

    #[test]
    fn parses_gnome_copied_files() {
        let uris = parse_file_uris("copy\nfile:///tmp/a.txt\nfile:///tmp/b.txt\n");
        assert_eq!(uris, vec!["file:///tmp/a.txt", "file:///tmp/b.txt"]);
    }

    #[test]
    fn ignores_non_file_control_lines() {
        let uris = parse_file_uris("cut\n# comment\nhttps://example.com\n/tmp/local.txt\n");
        assert_eq!(uris, vec!["/tmp/local.txt"]);
    }
}
