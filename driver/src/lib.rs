//! A driver for the Epson Perfection V100 Photo on macOS, over USB and without Epson's in between (it only takes the
//! scanner's firmware from it). Every command comes from a USB capture of Epson's own driver: none is made up.
//!
//! The layers are apart so that the protocol does not depend on how macOS gives access to USB: transport (`UsbTransport`,
//! `mac`), protocol (`v100`), what is asked for (`request`), the image (`image`) and its file (`tiff`).

use std::time::Duration;

pub mod area;
pub mod calibration;
pub mod electrical;
pub mod exposure;
pub mod glass;
pub mod image;
#[cfg(target_os = "macos")]
pub mod mac;
pub mod request;
pub mod tiff;
pub mod v100;

/// The USB identity of a device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct UsbId {
    pub vendor: u16,
    pub product: u16,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ScannerError {
    NotFound,
    Disconnected,
    /// Another program has it open: macOS gives the USB interface to one at a time.
    InUse,
    Timeout,
    Protocol(String),
    Transport(String),
    Cancelled,
    Unsupported(String),
    /// More of the glass's width than has been tested at that resolution: narrower, or a lower one, does go.
    TooWide(String),
    /// What was scanned could not be saved.
    File(String),
}

pub type Result<T> = std::result::Result<T, ScannerError>;

/// Low-level USB transport: raw transfers. The scanner's protocol goes on top and does not know whether there is IOKit below
/// or a recording to test with.
pub trait UsbTransport: Send {
    fn bulk_write(&mut self, endpoint: u8, data: &[u8], timeout: Duration) -> Result<usize>;
    fn bulk_read(&mut self, endpoint: u8, buf: &mut [u8], timeout: Duration) -> Result<usize>;
    fn control(&mut self, request: ControlRequest, data: &mut [u8], timeout: Duration) -> Result<usize>;
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ControlRequest {
    pub request_type: u8,
    pub request: u8,
    pub value: u16,
    pub index: u16,
}
