use std::future::Future;
use std::pin::Pin;

use anyhow::Result;

#[cfg(target_os = "linux")]
mod linux;
#[cfg(not(any(target_os = "linux", target_os = "windows")))]
mod unsupported;
#[cfg(target_os = "windows")]
mod windows;

pub(crate) trait ClipboardWatcher: Send {
    fn next_change<'a>(&'a mut self) -> Pin<Box<dyn Future<Output = Result<()>> + Send + 'a>>;
}

#[cfg(target_os = "linux")]
pub(crate) use linux::{
    LinuxClipboardBackend as PlatformClipboardBackend,
    LinuxClipboardWatcher as PlatformClipboardWatcher,
};
#[cfg(not(any(target_os = "linux", target_os = "windows")))]
pub(crate) use unsupported::{
    UnsupportedClipboardBackend as PlatformClipboardBackend,
    UnsupportedClipboardWatcher as PlatformClipboardWatcher,
};
#[cfg(target_os = "windows")]
pub(crate) use windows::{
    WindowsClipboardBackend as PlatformClipboardBackend,
    WindowsClipboardWatcher as PlatformClipboardWatcher,
};
