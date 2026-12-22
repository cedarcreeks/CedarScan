//! The Mac's USB: Apple's `IOUSBHost` framework, which is Objective-C, behind `UsbTransport`. It has the scanner's interface
//! open, for itself alone, while it lives.

use std::ffi::c_void;
use std::ptr;
use std::time::{Duration, Instant};

use objc2::encode::{Encode, Encoding};
use objc2::rc::{Allocated, Retained, autoreleasepool};
use objc2::runtime::{AnyClass, AnyObject};
use objc2::{AnyThread, class, msg_send};
use objc2_foundation::{NSDictionary, NSError, NSMutableData, NSNumber, NSObject, NSString, ns_string};

use crate::{ControlRequest, Result, ScannerError, UsbId, UsbTransport};

#[link(name = "IOKit", kind = "framework")]
unsafe extern "C" {
    /// Keeps a reference to the dictionary.
    fn IOServiceGetMatchingService(port: u32, matching: *mut NSDictionary<NSString, NSObject>) -> u32;
    fn IOObjectRelease(object: u32) -> i32;
}

#[link(name = "IOUSBHost", kind = "framework")]
unsafe extern "C" {}

/// The block that is not given here.
#[repr(transparent)]
struct NoBlock(*const c_void);

// SAFETY: a null pointer where Objective-C expects an optional block.
unsafe impl Encode for NoBlock {
    const ENCODING: Encoding = Encoding::Block;
}

pub struct UsbMac {
    interface: Retained<AnyObject>,
    output: (u8, Retained<AnyObject>),
    input: (u8, Retained<AnyObject>),
}

// SAFETY: IOUSBHost's objects belong to no thread; here they have a single owner, which uses them one at a time (`&mut self`).
unsafe impl Send for UsbMac {}

impl UsbMac {
    /// The V100 that is plugged in, if any.
    pub fn v100() -> Result<Self> {
        Self::open(UsbId { vendor: 0x04b8, product: 0x012d }, 0x02, 0x81)
    }

    /// Opens the device's interface 0 and its two endpoints.
    pub fn open(id: UsbId, output: u8, input: u8) -> Result<Self> {
        autoreleasepool(|_| {
            let service = interface_of(id)?;
            let interface = open_object(class!(IOUSBHostInterface), service)?;
            let pipe = |endpoint: u8| -> Result<(u8, Retained<AnyObject>)> {
                // SAFETY: the signature is the one in `IOUSBHostInterface.h`.
                let r: std::result::Result<Retained<AnyObject>, Retained<NSError>> =
                    unsafe { msg_send![&*interface, copyPipeWithAddress: usize::from(endpoint), error: _] };
                r.map(|t| (endpoint, t)).map_err(|e| failure(&e))
            };
            match (pipe(output), pipe(input)) {
                (Ok(output), Ok(input)) => Ok(UsbMac { interface, output, input }),
                (Err(e), _) | (_, Err(e)) => {
                    close(&interface);
                    Err(e)
                }
            }
        })
    }

    /// A transfer; says how many bytes went through.
    fn transfer_data(pipe: &AnyObject, data: &NSMutableData, timeout: Duration) -> Result<usize> {
        let mut passed = 0usize;
        // SAFETY: the signature is the one in `IOUSBHostPipe.h`, and it returns when the transfer has ended.
        let r: std::result::Result<(), Retained<NSError>> = unsafe {
            msg_send![
                pipe,
                sendIORequestWithData: data,
                bytesTransferred: &mut passed,
                completionTimeout: timeout.as_secs_f64(),
                error: _,
            ]
        };
        r.map(|()| passed).map_err(|e| failure(&e))
    }
}

impl UsbTransport for UsbMac {
    fn bulk_write(&mut self, endpoint: u8, data: &[u8], timeout: Duration) -> Result<usize> {
        let (own, pipe) = &self.output;
        if *own != endpoint {
            return Err(ScannerError::Transport(format!("there is no output endpoint {endpoint:#04x}")));
        }
        autoreleasepool(|_| Self::transfer_data(pipe, &NSMutableData::with_bytes(data), timeout))
    }

    fn bulk_read(&mut self, endpoint: u8, buf: &mut [u8], timeout: Duration) -> Result<usize> {
        let (own, pipe) = &self.input;
        if *own != endpoint {
            return Err(ScannerError::Transport(format!("there is no input endpoint {endpoint:#04x}")));
        }
        autoreleasepool(|_| {
            let data = NSMutableData::initWithLength(NSMutableData::alloc(), buf.len())
                .ok_or_else(|| ScannerError::Transport("no memory to read".into()))?;
            let n = Self::transfer_data(pipe, &data, timeout)?.min(buf.len());
            // SAFETY: nobody else has `data`, and the transfer has ended.
            buf[..n].copy_from_slice(&unsafe { data.as_bytes_unchecked() }[..n]);
            Ok(n)
        })
    }

    fn control(&mut self, request: ControlRequest, _data: &mut [u8], _timeout: Duration) -> Result<usize> {
        Err(ScannerError::Unsupported(format!("a control request this driver does not use: {request:?}")))
    }
}

impl Drop for UsbMac {
    fn drop(&mut self) {
        close(&self.interface);
    }
}

fn close(object: &AnyObject) {
    // SAFETY: `destroy` closes the session with the kernel; it is the last thing called.
    unsafe { msg_send![object, destroy] }
}

/// The longest it takes for the interface to appear after configuring the device (the call does not wait for it).
const INTERFACE_WAIT: Duration = Duration::from_secs(3);

/// The device's interface 0. Just switched on it has none: its class is vendor specific, and macOS leaves unconfigured what it
/// does not know. If nobody else has done it (Epson's driver does), it is asked here for its only configuration, as in the
/// captures when it is switched on (`00 09 01 00 00 00 00 00`).
fn interface_of(id: UsbId) -> Result<u32> {
    if let Some(service) = find_interface(id) {
        return Ok(service);
    }
    let device = open_object(class!(IOUSBHostDevice), find_device(id).ok_or(ScannerError::NotFound)?)?;
    // With the device open, look again: configuring it once more would take the interface from whoever has it.
    let found = match find_interface(id) {
        Some(service) => Ok(Some(service)),
        None => {
            // SAFETY: the signature is the one in `IOUSBHostDevice.h`.
            let r: std::result::Result<(), Retained<NSError>> =
                unsafe { msg_send![&*device, configureWithValue: 1usize, matchInterfaces: true, error: _] };
            r.map(|()| None).map_err(|e| failure(&e))
        }
    };
    close(&device);
    if let Some(service) = found? {
        return Ok(service);
    }
    let limit = Instant::now() + INTERFACE_WAIT;
    loop {
        if let Some(service) = find_interface(id) {
            return Ok(service);
        }
        if Instant::now() >= limit {
            return Err(ScannerError::Transport("the scanner is on USB, but it has not given its interface".into()));
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

/// Opens an `IOUSBHost` device or interface, for this process alone. Takes over the reference to `service`.
fn open_object(cls: &AnyClass, service: u32) -> Result<Retained<AnyObject>> {
    let mut error: Option<Retained<NSError>> = None;
    // SAFETY: the signature is the one in `IOUSBHostObject.h`, which both classes inherit from; no queue and no block, both optional.
    let object: Option<Retained<AnyObject>> = unsafe {
        let fresh: Allocated<AnyObject> = msg_send![cls, alloc];
        msg_send![
            fresh,
            initWithIOService: service,
            options: 0usize,
            queue: ptr::null_mut::<AnyObject>(),
            error: &mut error,
            interestHandler: NoBlock(ptr::null()),
        ]
    };
    // SAFETY: `service` comes from `IOServiceGetMatchingService` and is not used again: the object keeps its own.
    unsafe { IOObjectRelease(service) };
    object.ok_or_else(|| match &error {
        // «Failed to create IOUSBHostInterface»: what a scanner that Epson's driver has open answers (measured, 22-dec).
        Some(e) if e.code() as u32 == 0xe000_02c9 => ScannerError::InUse,
        Some(e) => failure(e),
        None => ScannerError::Transport("the USB could not be opened".into()),
    })
}

fn find_interface(id: UsbId) -> Option<u32> {
    let number = |n: u16| NSNumber::new_u16(n);
    let (vendor, product, one, zero) = (number(id.vendor), number(id.product), number(1), number(0));
    find_service(NSDictionary::from_slices(
        &[
            ns_string!("IOProviderClass"),
            ns_string!("idVendor"),
            ns_string!("idProduct"),
            ns_string!("bConfigurationValue"),
            ns_string!("bInterfaceNumber"),
        ],
        &[ns_string!("IOUSBHostInterface") as &NSObject, &vendor, &product, &one, &zero],
    ))
}

fn find_device(id: UsbId) -> Option<u32> {
    let (vendor, product) = (NSNumber::new_u16(id.vendor), NSNumber::new_u16(id.product));
    find_service(NSDictionary::from_slices(
        &[ns_string!("IOProviderClass"), ns_string!("idVendor"), ns_string!("idProduct")],
        &[ns_string!("IOUSBHostDevice") as &NSObject, &vendor, &product],
    ))
}

fn find_service(matching: Retained<NSDictionary<NSString, NSObject>>) -> Option<u32> {
    // SAFETY: an `NSDictionary` is a `CFDictionary`, and the function takes over the reference it is given.
    match unsafe { IOServiceGetMatchingService(0, Retained::into_raw(matching)) } {
        0 => None,
        service => Some(service),
    }
}

/// The codes of `IOReturn.h` that have an error of their own.
fn failure(e: &NSError) -> ScannerError {
    match e.code() as u32 {
        0xe000_02d6 => ScannerError::Timeout,
        0xe000_02c0 | 0xe000_02d8 | 0xe000_02eb | 0xe000_02ed => ScannerError::Disconnected,
        0xe000_02c5 => ScannerError::InUse,
        code => ScannerError::Transport(format!("{code:#010x}: {}", e.localizedDescription())),
    }
}
