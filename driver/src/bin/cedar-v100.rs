//! The V100's driver as a program: CedarScan runs it, and so can anybody from a terminal.
//!
//! On standard output, a line per step: `progress 0` to `progress 100`, `saving` and `done 1101x1656 /path`. On SIGTERM or
//! Ctrl-C it leaves the scanner free and exits with 4. The other codes: 2, the command is wrong; 3, there is no scanner; 5, the
//! scanner or USB; 6, the file; 7, another program has the scanner; 8, that width is more than has been tested at that resolution.

use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::sync::atomic::{AtomicBool, Ordering};

use cedar_v100::area::{Bits, Source};
use cedar_v100::mac::UsbMac;
use cedar_v100::request::Request;
use cedar_v100::tiff::{self, Format};
use cedar_v100::v100::{self, Curves, V100};
use cedar_v100::{Result, ScannerError};

const USAGE: &str = "usage: cedar-v100 info
       cedar-v100 scan --source film|glass --ppi N --type color48|color24|gray16|gray8
                       --area X,Y,WIDTH,HEIGHT (mm) --out FILE.tif";

static CANCEL: AtomicBool = AtomicBool::new(false);

/// SIGINT and SIGTERM, as the Mac's `sigset_t`: a bit per signal.
const CANCEL_SIGNALS: u32 = 1 << (2 - 1) | 1 << (15 - 1);

unsafe extern "C" {
    fn pthread_sigmask(how: i32, signals: *const u32, before: *mut u32) -> i32;
    fn sigwait(signals: *const u32, which: *mut i32) -> i32;
}

/// A thread that does nothing else gets the signals that cancel. In the one that reads from USB they would cut the read short:
/// what it had would be lost, and it would look as if the scanner had been unplugged.
fn listen_for_signals() {
    const BLOCK: i32 = 1;
    // SAFETY: a Mac's `sigset_t` is a u32. They are blocked before any thread is created, and all of them inherit that.
    unsafe { pthread_sigmask(BLOCK, &CANCEL_SIGNALS, std::ptr::null_mut()) };
    std::thread::spawn(|| {
        let mut which = 0;
        // SAFETY: both pointers live as long as the call.
        while unsafe { sigwait(&CANCEL_SIGNALS, &mut which) } == 0 {
            CANCEL.store(true, Ordering::Relaxed);
        }
    });
}

struct Job {
    request: Request,
    format: Format,
    path: PathBuf,
}

fn parse_scan(args: &[String]) -> std::result::Result<Job, String> {
    const FIELDS: [&str; 5] = ["--source", "--ppi", "--type", "--area", "--out"];
    let mut values: [Option<&str>; 5] = [None; 5];
    for pair in args.chunks(2) {
        let i =
            FIELDS.iter().position(|c| *c == pair[0]).ok_or_else(|| format!("unknown option {}\n{USAGE}", pair[0]))?;
        let value = pair.get(1).ok_or_else(|| format!("{} needs a value", pair[0]))?;
        if values[i].replace(value).is_some() {
            return Err(format!("{} is given twice", pair[0]));
        }
    }
    let value = |i: usize| values[i].ok_or_else(|| format!("{} is missing\n{USAGE}", FIELDS[i]));
    let source = match value(0)? {
        "film" => Source::Film,
        "glass" => Source::Glass,
        other => return Err(format!("--source is film or glass, not {other}")),
    };
    let ppi = value(1)?.parse().map_err(|_| "--ppi takes a whole number".to_string())?;
    let (color, bits) = match value(2)? {
        "color48" => (true, Bits::Sixteen),
        "color24" => (true, Bits::Eight),
        "gray16" => (false, Bits::Sixteen),
        "gray8" => (false, Bits::Eight),
        other => return Err(format!("--type is color48, color24, gray16 or gray8, not {other}")),
    };
    let area = value(3)?.split(',').map(str::parse).collect::<std::result::Result<Vec<f64>, _>>().ok();
    let Some(&[x, y, width, height]) = area.as_deref() else {
        return Err("--area takes four numbers in millimetres: X,Y,WIDTH,HEIGHT".into());
    };
    // Always at 16 bits: the 8 are rounded after the gamma, where it does not show.
    let request = Request { source, ppi, bits: Bits::Sixteen, area_mm: (x, y, width, height) };
    match request.area() {
        // not a wrong command: `run_scan` says it, with its own code
        Ok(_) | Err(ScannerError::TooWide(_)) => {}
        Err(e) => {
            let (w, h) = source.inches();
            return Err(format!(
                "the V100 cannot scan that area at {ppi} ppi ({e:?}). Its window is {:.1} x {:.1} mm, up to {} ppi",
                w * 25.4,
                h * 25.4,
                if source == Source::Film { 6400 } else { 3200 },
            ));
        }
    }
    Ok(Job { request, format: Format { color, bits }, path: PathBuf::from(value(4)?) })
}

fn can_be_saved(path: &Path) -> Result<()> {
    if path.exists() {
        return Err(ScannerError::File(format!("{} already exists", path.display())));
    }
    let folder = path.parent().filter(|c| !c.as_os_str().is_empty()).unwrap_or(Path::new("."));
    match std::fs::metadata(folder) {
        Ok(m) if m.is_dir() && !m.permissions().readonly() => Ok(()),
        _ => Err(ScannerError::File(format!("cannot write in {}", folder.display()))),
    }
}

fn run_scan(e: &Job) -> Result<()> {
    // the area is read at one of the scanner's own resolutions, which may not be the one asked for: the message names both
    let area = e.request.area().map_err(|why| match why {
        ScannerError::TooWide(w) => {
            ScannerError::TooWide(format!("{} ppi is too many for that width ({w})", e.request.ppi))
        }
        why => why,
    })?;
    can_be_saved(&e.path)?;
    listen_for_signals();
    let mut v100 = V100::new(UsbMac::v100()?);
    v100.prepare(v100::installed_firmware)?;
    let mut last = None;
    let mut progress = |a: f32| {
        let percent = (a * 100.0) as u32;
        if last.replace(percent) != Some(percent) {
            println!("progress {percent}");
        }
    };
    let scanned = v100.scan(&area, &Curves::straight(), &mut progress, &CANCEL)?;
    println!("saving");
    // The curve first and the reduction after, as with Epson, where the scanner applies the curve: the other way round, noise
    // lightens the blacks.
    let developed = if e.format.color { scanned.like_epson_on_mac()? } else { scanned.like_epson_on_mac_in_gray()? };
    let image = e.request.deliver(developed)?;
    tiff::write(&image, e.request.ppi, e.format, &e.path)?;
    println!("done {}x{} {}", image.width, image.height, e.path.display());
    Ok(())
}

fn info() -> Result<()> {
    let (status, name, source) = V100::new(UsbMac::v100()?).identify(v100::installed_firmware)?;
    println!("{} status {status:02x?} source {source}", name.trim_matches(['\0', ' ']));
    Ok(())
}

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let outcome = match args.split_first() {
        Some((o, [])) if o == "info" => info(),
        Some((o, rest)) if o == "scan" => match parse_scan(rest) {
            Ok(e) => run_scan(&e),
            Err(e) => {
                eprintln!("{e}");
                return ExitCode::from(2);
            }
        },
        _ => {
            eprintln!("{USAGE}");
            return ExitCode::from(2);
        }
    };
    let Err(e) = outcome else { return ExitCode::SUCCESS };
    let (code, what) = match e {
        ScannerError::NotFound => (3, "no Epson Perfection V100 on USB: connect it and switch it on".into()),
        ScannerError::Cancelled => (4, "cancelled".into()),
        ScannerError::File(e) => (6, e),
        ScannerError::InUse => (7, "another program has the scanner open (Image Capture, Preview, a scan with Epson's driver): close it, and try again".into()),
        ScannerError::TooWide(e) => (8, format!("{e}: ask for a narrower area or fewer ppi")),
        e => (5, format!("the scanner failed: {e:?}")),
    };
    eprintln!("{what}");
    ExitCode::from(code)
}
