use anyhow::Result;
use tokio::sync::mpsc;
use tracing::{debug, error};

use std::sync::Arc;

use crate::dispatcher::Dispatcher;
use crate::message::Message;
use crate::platform::{ClipboardWatcher, PlatformClipboardWatcher};

pub struct ClipboardMonitor {
    dispatcher: Arc<Dispatcher>,
    watcher: PlatformClipboardWatcher,
    tx: mpsc::Sender<Message>,
}

impl ClipboardMonitor {
    pub fn new(dispatcher: Arc<Dispatcher>, tx: mpsc::Sender<Message>) -> Result<Self> {
        Ok(Self {
            dispatcher,
            watcher: PlatformClipboardWatcher::new()?,
            tx,
        })
    }

    pub fn spawn(
        dispatcher: Arc<Dispatcher>,
        tx: mpsc::Sender<Message>,
    ) -> tokio::task::JoinHandle<()> {
        tokio::spawn(async move {
            let mut monitor = match Self::new(dispatcher, tx) {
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
        loop {
            self.watcher.next_change().await?;
            debug!("clipboard monitor detected a new clipboard event");
            for message in self.dispatcher.handle_local_clipboard_changed().await {
                if self.tx.send(message).await.is_err() {
                    return Ok(());
                }
            }
        }
    }
}
