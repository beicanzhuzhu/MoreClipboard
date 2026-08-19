use std::io::{Read, Write};
use std::path::Path;
use std::process::{Command, Stdio};

use anyhow::Result;
use serde_json::{Value, json};
use tracing::{debug, warn};
use wl_clipboard_rs::paste::{
    ClipboardType, Error as PasteError, MimeType, Seat, get_contents, get_mime_types_ordered,
};

pub struct ClipboardService;

pub struct ClipboardReadResult {
    pub payload: Value,
    pub binary_data: Option<Vec<u8>>,
}

impl ClipboardService {
    pub fn new() -> Self {
        Self
    }

    pub fn read_local(&self) -> Result<ClipboardReadResult> {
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

    pub fn write_local(&self, value: &str) -> Result<()> {
        self.write_bytes_local("text/plain;charset=utf-8", value.as_bytes())
    }

    pub fn write_bytes_local(&self, mime_type: &str, bytes: &[u8]) -> Result<()> {
        let mut child = Command::new("wl-copy")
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

fn empty_payload() -> Value {
    json!({
        "content_type": "empty",
        "value": "",
    })
}

fn is_file_uri_mime(mime_type: &str) -> bool {
    matches!(
        mime_type,
        "text/uri-list" | "x-special/gnome-copied-files" | "application/x-kde4-urilist"
    )
}

fn parse_file_uris(text: &str) -> Vec<String> {
    text.lines()
        .map(str::trim)
        .filter(|line| !line.is_empty() && !line.starts_with('#'))
        .filter(|line| !matches!(*line, "copy" | "cut" | "move"))
        .filter(|line| line.starts_with("file://") || Path::new(line).is_absolute())
        .map(ToOwned::to_owned)
        .collect()
}

fn is_text_mime(mime_type: &str) -> bool {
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
