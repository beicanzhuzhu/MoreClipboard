use anyhow::Result;
use tokio::io::{AsyncBufReadExt, BufReader};
use tokio::process::Command;
use tokio::sync::mpsc;
use tracing::{debug, error, info};

use crate::clipboard_service::ClipboardService;
use crate::clipboard_store::ClipboardStore;
use crate::message::Message;

pub struct ClipboardMonitor {
    clipboard_service: ClipboardService,
    clipboard_store: ClipboardStore,
    tx: mpsc::Sender<Message>,
}

impl ClipboardMonitor {
    pub fn new(tx: mpsc::Sender<Message>) -> Result<Self> {
        Ok(Self {
            clipboard_service: ClipboardService::new(),
            clipboard_store: ClipboardStore::new()?,
            tx,
        })
    }

    pub fn spawn(tx: mpsc::Sender<Message>) -> tokio::task::JoinHandle<()> {
        tokio::spawn(async move {
            let mut monitor = match Self::new(tx) {
                Ok(monitor) => monitor,
                Err(error) => {
                    error!("failed to initialize clipboard monitor: {error}");
                    return;
                }
            };
            if let Err(error) = monitor.run().await {
                error!("clipboard monitor stopped with error: {error}");
            }
        })
    }

    pub async fn run(&mut self) -> Result<()> {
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
            .ok_or_else(|| anyhow::anyhow!("failed to capture wl-paste stdout"))?;
        let mut lines = BufReader::new(stdout).lines();

        while let Some(line) = lines.next_line().await? {
            if line.trim() != "__CLIPBOARD_CHANGED__" {
                continue;
            }

            debug!("clipboard monitor detected a new clipboard event");
            let current = self.clipboard_service.read_local()?;
            if let Some(record) = self.clipboard_store.persist_if_changed(&current)? {
                info!(
                    "persisted clipboard record id={} hash={}",
                    record.id, record.content_hash
                );
            }
            let message =
                Message::local_updated_payload_with_binary(current.payload, current.binary_data);
            if self.tx.send(message).await.is_err() {
                break;
            }
        }

        let status = child.wait().await?;
        if !status.success() {
            error!("wl-paste --watch exited with status {status}");
        }

        Ok(())
    }
}
