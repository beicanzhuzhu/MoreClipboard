mod clipboard_monitor;
mod clipboard_service;
mod clipboard_store;
mod cloud_client;
mod dispatcher;
mod message;
mod message_constants;
mod platform;

use std::sync::Arc;

use anyhow::Result;
use futures_util::StreamExt;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::mpsc;
use tokio::time::{Duration, sleep};
use tracing::{debug, error, info, warn};

use crate::clipboard_monitor::ClipboardMonitor;
use crate::cloud_client::CloudEvent;
use crate::dispatcher::Dispatcher;
use crate::message::Message;

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(
            tracing_subscriber::EnvFilter::try_from_default_env()
                .unwrap_or_else(|_| "more_clipboard_daemon=debug,info".into()),
        )
        .init();

    let listener = TcpListener::bind("127.0.0.1:9001").await?;
    let dispatcher = Arc::new(Dispatcher::new());

    info!("more_clipboard daemon listening on 127.0.0.1:9001");

    loop {
        let (stream, addr) = listener.accept().await?;
        let dispatcher = Arc::clone(&dispatcher);

        info!("client connected: {addr}");

        tokio::spawn(async move {
            if let Err(error) = handle_session(stream, dispatcher).await {
                error!("session error: {error}");
            }
        });
    }
}

async fn handle_session(stream: TcpStream, dispatcher: Arc<Dispatcher>) -> Result<()> {
    let (reader, writer) = stream.into_split();
    let (tx, rx) = mpsc::channel::<Message>(16);

    for response in dispatcher.initial_messages().await {
        tx.send(response).await?;
    }

    let monitor_task = ClipboardMonitor::spawn(Arc::clone(&dispatcher), tx.clone());
    let cloud_task = spawn_cloud_event_loop(Arc::clone(&dispatcher), tx.clone());
    let write_task = tokio::spawn(write_loop(writer, rx));
    let read_result = read_loop(reader, dispatcher, tx.clone()).await;

    drop(tx);
    monitor_task.abort();
    cloud_task.abort();

    match write_task.await {
        Ok(Ok(())) => {}
        Ok(Err(error)) => return Err(error),
        Err(error) => return Err(error.into()),
    }

    read_result?;
    info!("client disconnected");
    Ok(())
}

fn spawn_cloud_event_loop(
    dispatcher: Arc<Dispatcher>,
    tx: mpsc::Sender<Message>,
) -> tokio::task::JoinHandle<()> {
    tokio::spawn(async move {
        loop {
            match dispatcher.connect_cloud_events().await {
                Ok(response) => {
                    if let Err(error) =
                        read_cloud_events(response, Arc::clone(&dispatcher), tx.clone()).await
                    {
                        warn!("cloud events stream ended: {error}");
                    }
                }
                Err(error) => {
                    debug!("cloud events not connected: {error}");
                }
            }

            if tx.is_closed() {
                return;
            }
            sleep(Duration::from_secs(2)).await;
        }
    })
}

async fn read_cloud_events(
    response: reqwest::Response,
    dispatcher: Arc<Dispatcher>,
    tx: mpsc::Sender<Message>,
) -> Result<()> {
    let mut stream = response.bytes_stream();
    let mut buffer = String::new();
    let mut data = String::new();

    while let Some(chunk) = stream.next().await {
        let chunk = chunk?;
        buffer.push_str(&String::from_utf8_lossy(&chunk));

        while let Some(index) = buffer.find('\n') {
            let mut line = buffer[..index].to_string();
            if line.ends_with('\r') {
                line.pop();
            }
            buffer.drain(..=index);

            if line.is_empty() {
                if !data.is_empty() {
                    handle_cloud_event_data(&data, Arc::clone(&dispatcher), &tx).await?;
                    data.clear();
                }
                continue;
            }

            if line.starts_with(':') {
                continue;
            }

            if let Some(rest) = line.strip_prefix("data:") {
                data.push_str(rest.trim_start());
                data.push('\n');
            }
        }
    }

    Ok(())
}

async fn handle_cloud_event_data(
    data: &str,
    dispatcher: Arc<Dispatcher>,
    tx: &mpsc::Sender<Message>,
) -> Result<()> {
    let event: CloudEvent = serde_json::from_str(data.trim())?;
    for message in dispatcher.handle_cloud_event(event).await {
        tx.send(message).await?;
    }
    Ok(())
}

async fn read_loop(
    mut reader: tokio::net::tcp::OwnedReadHalf,
    dispatcher: Arc<Dispatcher>,
    tx: mpsc::Sender<Message>,
) -> Result<()> {
    while let Some(message) = read_frame(&mut reader).await? {
        info!(
            "received message domain={} action={} binary_bytes={}",
            message.domain,
            message.action,
            message.binary_data.as_ref().map_or(0, Vec::len)
        );
        let responses = dispatcher.handle(message).await;

        for response in responses {
            tx.send(response).await?;
        }
    }

    Ok(())
}

async fn write_loop(
    mut writer: tokio::net::tcp::OwnedWriteHalf,
    mut rx: mpsc::Receiver<Message>,
) -> Result<()> {
    while let Some(message) = rx.recv().await {
        info!(
            "sending response domain={} action={} binary_bytes={}",
            message.domain,
            message.action,
            message.binary_data.as_ref().map_or(0, Vec::len)
        );
        write_frame(&mut writer, &message).await?;
    }

    Ok(())
}

async fn read_frame(reader: &mut tokio::net::tcp::OwnedReadHalf) -> Result<Option<Message>> {
    let mut header = [0u8; 8];
    match reader.read_exact(&mut header).await {
        Ok(_) => {}
        Err(error) if error.kind() == std::io::ErrorKind::UnexpectedEof => return Ok(None),
        Err(error) => return Err(error.into()),
    }

    let metadata_len = u32::from_be_bytes(header[0..4].try_into().unwrap()) as usize;
    let binary_len = u32::from_be_bytes(header[4..8].try_into().unwrap()) as usize;

    let mut metadata_bytes = vec![0u8; metadata_len];
    reader.read_exact(&mut metadata_bytes).await?;

    let mut binary_data = vec![0u8; binary_len];
    if binary_len > 0 {
        reader.read_exact(&mut binary_data).await?;
    }

    let mut message: Message = serde_json::from_slice(&metadata_bytes)?;
    if binary_len > 0 {
        message.binary_data = Some(binary_data);
    }

    Ok(Some(message))
}

async fn write_frame(
    writer: &mut tokio::net::tcp::OwnedWriteHalf,
    message: &Message,
) -> Result<()> {
    let metadata = serde_json::to_vec(message)?;
    let binary = message.binary_data.as_deref().unwrap_or(&[]);

    writer
        .write_all(&(metadata.len() as u32).to_be_bytes())
        .await?;
    writer
        .write_all(&(binary.len() as u32).to_be_bytes())
        .await?;
    writer.write_all(&metadata).await?;
    if !binary.is_empty() {
        writer.write_all(binary).await?;
    }
    Ok(())
}
