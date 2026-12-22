//! The V100's driver: the whole conversation of a colour scan, of film or on the glass, over any transport. It sends the
//! commands Epson's own driver sends, in the same order. They were read from USB captures of that driver, and there is no
//! command here that is not in them.
//!
//! A command is two bytes. If it carries data, the scanner accepts with `06` before and after it; if it asks for something,
//! the scanner just answers.

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use crate::area::{Area, Move, Reading, Source, WHITE_LINE_PERIODS};
use crate::calibration::{self, Calibration};
use crate::electrical::LevelSearch;
use crate::exposure::{Exposure, Sensor};
use crate::glass;
use crate::image::{Image, Lines, STATUS, without_status};
use crate::{Result, ScannerError, UsbTransport};

const ENDPOINT_OUT: u8 = 0x02;
const ENDPOINT_IN: u8 = 0x81;
const ACCEPTED: u8 = 0x06;
const TIMEOUT: Duration = Duration::from_secs(30);
/// What the first command is given to be answered: it takes milliseconds.
const SHORT_TIMEOUT: Duration = Duration::from_secs(2);
/// Short reads given to the scanner to let go of what it owed: it accepts at the second one.
const RELEASE_ATTEMPTS: usize = 10;
/// The head's position, in steps, when it is at the film light.
const AT_THE_LIGHT: u16 = 2532;
/// The longest wait for the head or the lamp; in the captures, less than 4 and than 14 seconds.
const BUSY_TIMEOUT: Duration = Duration::from_secs(120);
/// And the wait for it to stop when another program has just used it: the head is home in less than 20 seconds.
const STOP_TIMEOUT: Duration = Duration::from_secs(25);
/// The bits of the status (`1b 03`): the head is moving, and the lamp has just been switched on or changed.
const MOVING: u8 = 0x40;
const WARMING_UP: u8 = 0x03;
const HAS_FIRMWARE: u8 = 0x10;
/// The size of a USB packet: reads are asked for in multiples of it.
const PACKET: usize = 512;

const COLORS: usize = 3;
const NAME: &str = "EPSON   GT-S600";
const FIRMWARE: usize = 65_536;

/// The destinations of `1e 84`.
const GAMMAS: [[u8; 5]; COLORS] = [[8, 0, 0xfc, 0x1f, 2], [8, 0, 0xfd, 0x1f, 2], [8, 0, 0xfe, 0x1f, 2]];
const CURVES: [[u8; 5]; COLORS] = [[2, 0, 0, 0x38, 0], [2, 0, 0x20, 0x38, 0], [2, 0, 0x40, 0x38, 0]];
const MOTOR: [u8; 5] = [4, 0, 0, 1, 2];
const CALIBRATION: [u8; 5] = [5, 0, 8, 1, 2];

/// The six values of `1e 43`. With film, half the range in every read but the first, which takes those of the glass; the
/// glass has others for the image.
const HALF: [u8; 12] = [0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80, 0, 0x80];
const HALF_GLASS: [u8; 12] = [0, 0x80, 0, 0x80, 0, 0x80, 0x6f, 0x78, 0xb3, 0x7a, 0x1f, 0x7c];
const HALF_GLASS_IMAGE: [u8; 12] = [0x6f, 0x78, 0xb3, 0x7a, 0x1f, 0x7c, 0x6f, 0x78, 0xb3, 0x7a, 0x1f, 0x7c];
const INITIAL_LEVEL: [u8; COLORS] = [0x80; COLORS];

/// The curve the scanner applies before it sends the image, per colour.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Curves {
    /// The 8-bit one, 256 values.
    pub coarse: [Vec<u8>; COLORS],
    /// The 12-bit one, 4,096 values: the one seen in the image.
    pub fine: [Vec<u16>; COLORS],
}

impl Curves {
    /// The image as the sensor measures it.
    pub fn straight() -> Self {
        Curves {
            coarse: std::array::from_fn(|_| (0..=u8::MAX).collect()),
            fine: std::array::from_fn(|_| (0..4096).collect()),
        }
    }

    fn check(&self) -> Result<()> {
        let good = self.coarse.iter().all(|g| g.len() == 256)
            && self.fine.iter().all(|f| f.len() == 4096 && f.iter().all(|&v| v < 4096));
        if good {
            Ok(())
        } else {
            Err(ScannerError::Unsupported("curves: they are not 256 and 4,096 values of 12 bits".into()))
        }
    }
}

/// The firmware, inside the file `Esfw66.bin` of Epson's driver, after a 256-byte header. It is Epson's and is not
/// distributed with this driver.
pub fn firmware(file: &[u8]) -> Result<&[u8]> {
    match file.get(256..256 + FIRMWARE) {
        // What Epson's driver sent when the scanner was switched on is this part, and it adds up to 0x88.
        Some(f) if file.len() == 65_793 && checksum(f) == 0x88 => Ok(f),
        _ => Err(ScannerError::Unsupported("this is not the V100's firmware (Esfw66.bin)".into())),
    }
}

/// The firmware of the Epson driver installed on this Mac.
pub fn installed_firmware() -> Result<Vec<u8>> {
    const WHERE: &str = "/Library/Image Capture/Devices/EPSON Scanner.app/Contents/PlugIns/Interpreter 66.bundle/Contents/Resources/Esfw66.bin";
    let missing =
        |e| ScannerError::Unsupported(format!("without Epson's driver installed there is no firmware to give it: {e}"));
    firmware(&std::fs::read(WHERE).map_err(missing)?).map(<[u8]>::to_vec)
}

/// Running out of things to read is the end; anything else, an error.
fn only_a_timeout(e: ScannerError) -> Result<bool> {
    if e == ScannerError::Timeout { Ok(false) } else { Err(e) }
}

fn checksum(d: &[u8]) -> u8 {
    d.iter().fold(0, |s, &b| s.wrapping_add(b))
}

pub struct V100<T> {
    usb: T,
    pause: Box<dyn FnMut(Duration) + Send>,
}

impl<T: UsbTransport> V100<T> {
    pub fn new(usb: T) -> Self {
        Self::with_pauses(usb, std::thread::sleep)
    }

    /// With another way of waiting.
    pub fn with_pauses(usb: T, pause: impl FnMut(Duration) + Send + 'static) -> Self {
        V100 { usb, pause: Box::new(pause) }
    }

    /// Without waiting on the clock, to replay a capture.
    pub fn without_pauses(usb: T) -> Self {
        Self::with_pauses(usb, |_| ())
    }

    /// The transport, at the end.
    pub fn into_inner(self) -> T {
        self.usb
    }

    // The pieces of the conversation.

    fn write(&mut self, data: &[u8]) -> Result<()> {
        self.write_within(data, TIMEOUT)
    }

    fn write_within(&mut self, data: &[u8], timeout: Duration) -> Result<()> {
        match self.usb.bulk_write(ENDPOINT_OUT, data, timeout)? {
            n if n == data.len() => Ok(()),
            n => Err(ScannerError::Transport(format!("{n} bytes written of {}", data.len()))),
        }
    }

    fn read(&mut self, wanted: usize) -> Result<Vec<u8>> {
        let mut got = Vec::with_capacity(wanted);
        while got.len() < wanted {
            let mut chunk = vec![0; (wanted - got.len()).next_multiple_of(PACKET)];
            let n = self.usb.bulk_read(ENDPOINT_IN, &mut chunk, TIMEOUT)?;
            if n == 0 || got.len() + n > wanted {
                let what = format!("{n} bytes arrived with {} of {wanted} read", got.len());
                return Err(ScannerError::Protocol(what));
            }
            got.extend(&chunk[..n]);
        }
        Ok(got)
    }

    fn accepted(&mut self, what: &[u8]) -> Result<()> {
        match self.read(1)?[0] {
            ACCEPTED => Ok(()),
            r => Err(ScannerError::Protocol(format!("the scanner answered {r:#04x} to {what:02x?}"))),
        }
    }

    /// A command without data, which the scanner accepts.
    fn command(&mut self, command: [u8; 2]) -> Result<()> {
        self.write(&command)?;
        self.accepted(&command)
    }

    /// A question: it answers whatever it is, without accepting first.
    fn ask(&mut self, command: [u8; 2], bytes: usize) -> Result<Vec<u8>> {
        self.write(&command)?;
        self.read(bytes)
    }

    /// A command with its data.
    fn send(&mut self, command: [u8; 2], data: &[u8]) -> Result<()> {
        self.command(command)?;
        self.write(data)?;
        self.accepted(&command)
    }

    /// A table in the scanner's memory (`1e 84`).
    fn load(&mut self, destination: [u8; 5], data: &[u8]) -> Result<()> {
        let size = (data.len() as u32).to_le_bytes();
        self.command([0x1e, 0x84])?;
        self.write(&[&destination[..], &size[..3]].concat())?;
        self.write(data)?;
        self.accepted(&[0x1e, 0x84])
    }

    fn status(&mut self) -> Result<[u8; 2]> {
        let e = self.ask([0x1b, 0x03], 2)?;
        Ok([e[0], e[1]])
    }

    /// A command, even if the program before left a read half done: the scanner then takes none until somebody collects what it
    /// has to deliver.
    fn write_draining(&mut self, command: [u8; 2]) -> Result<()> {
        if !self.write_within(&command, SHORT_TIMEOUT).map_or_else(only_a_timeout, |()| Ok(true))? {
            let mut pending = vec![0; 128 * PACKET];
            while self
                .usb
                .bulk_read(ENDPOINT_IN, &mut pending, SHORT_TIMEOUT)
                .map_or_else(only_a_timeout, |_| Ok(true))?
            {}
            self.write(&command)?;
        }
        Ok(())
    }

    /// The status, whatever the program before left behind.
    fn wake_up(&mut self) -> Result<[u8; 2]> {
        self.write_draining([0x1b, 0x03])?;
        match self.read(2) {
            Ok(e) if e[0] & MOVING == 0 => return Ok([e[0], e[1]]),
            // Either it ends soon, or it owes a read nobody waits for any more.
            Ok(_) => match self.insist(Duration::from_secs(1), STOP_TIMEOUT, |s| Ok(s.status()?[0] & MOVING == 0)) {
                Err(ScannerError::Timeout) => self.release()?,
                r => r?,
            },
            // Not the status: the image the other program did not finish reading.
            Err(ScannerError::Protocol(_)) => self.release()?,
            Err(e) => return Err(e),
        }
        self.status()
    }

    /// Waits until it stops moving.
    fn wait_until_idle(&mut self) -> Result<()> {
        self.wait(MOVING, Duration::from_millis(50), |_| Ok(()))
    }

    /// Waits until the lamp is ready. Epson's driver asks for the light source meanwhile, once a second.
    fn wait_for_the_lamp(&mut self) -> Result<()> {
        self.wait(MOVING | WARMING_UP, Duration::from_secs(1), Self::check_source)
    }

    fn wait(&mut self, bits: u8, every: Duration, meanwhile: fn(&mut Self) -> Result<()>) -> Result<()> {
        self.insist(every, BUSY_TIMEOUT, |s| {
            let ready = s.status()?[0] & bits == 0;
            if !ready {
                meanwhile(s)?;
            }
            Ok(ready)
        })
    }

    /// Asks every so often until it is ready, and gives up when the time is over: the clock's, or the time it has asked to wait,
    /// which are not the same in the tests.
    fn insist(
        &mut self,
        every: Duration,
        timeout: Duration,
        mut ready: impl FnMut(&mut Self) -> Result<bool>,
    ) -> Result<()> {
        let (from, mut paused) = (Instant::now(), Duration::ZERO);
        while !ready(self)? {
            if from.elapsed().max(paused) > timeout {
                return Err(ScannerError::Timeout);
            }
            (self.pause)(every);
            paused += every;
        }
        Ok(())
    }

    // The scanner.

    /// The status, the name and the light source, moving nothing. Gives it the firmware first if it lacks it: without it the
    /// scanner has another name (`EPSON SCANNER`) and never answers the question about the source.
    pub fn identify(&mut self, firmware: impl FnOnce() -> Result<Vec<u8>>) -> Result<([u8; 2], String, u8)> {
        self.prepare(firmware)?;
        let status = self.status()?;
        let name = self.name()?;
        Ok((status, name, self.source()?))
    }

    fn name(&mut self) -> Result<String> {
        let name = self.ask([0x1b, 0x13], 28)?;
        Ok(String::from_utf8_lossy(&name).into_owned())
    }

    /// Leaves the scanner ready to scan. It has no firmware when it is switched on: it has to be given one (`firmware`).
    pub fn prepare(&mut self, firmware: impl FnOnce() -> Result<Vec<u8>>) -> Result<()> {
        // Just switched on it answers `08 00`; with the firmware, `18 81` or `58 81`.
        if self.wake_up()?[0] & HAS_FIRMWARE != 0 {
            return Ok(());
        }
        let f = firmware()?;
        if f.len() != FIRMWARE {
            return Err(ScannerError::Unsupported(format!("a firmware of {} bytes", f.len())));
        }
        self.command([0x1b, 0x06])?;
        self.write(&[1, 0, 1, 0])?;
        self.write(&f)?;
        self.write(&[checksum(&f)])?;
        self.accepted(&[0x1b, 0x06])?;
        self.send([0x1b, 0x16], &[0x80])
    }

    /// Scans the area. `progress` gets 0 to 1 as the image arrives. `cancel` is looked at before starting and between reads of
    /// the image, which is where Epson's driver cancels; the calibration, a few seconds, is not cut short.
    pub fn scan(
        &mut self,
        area: &Area,
        curves: &Curves,
        progress: &mut dyn FnMut(f32),
        cancel: &AtomicBool,
    ) -> Result<Image> {
        curves.check()?;
        if cancel.load(Ordering::Relaxed) {
            return Err(ScannerError::Cancelled);
        }
        let r = self.run_scan(area, curves, progress, cancel);
        if r == Err(ScannerError::Timeout) {
            // What is reported is the read that never came; if the scanner does not let go either, it has to be switched off and on.
            let _ = self.release();
        }
        r
    }

    /// Gets the scanner out of a read that does not come: while it owes one it only answers to the status, and it stays so until
    /// it is switched off. Cancelling frees it (measured): it closes the read empty and accepts two seconds later.
    fn release(&mut self) -> Result<()> {
        self.write_draining([0x1e, 0x18])?;
        // If it was the image, in this second it throws away the part it had ready, as when cancelling.
        (self.pause)(Duration::from_secs(1));
        let mut rest = vec![0; 128 * PACKET];
        for _ in 0..RELEASE_ATTEMPTS {
            match self.usb.bulk_read(ENDPOINT_IN, &mut rest, SHORT_TIMEOUT) {
                Ok(1) if rest[0] == ACCEPTED => return self.wait_until_idle(),
                Ok(_) | Err(ScannerError::Timeout) => {}
                Err(e) => return Err(e),
            }
        }
        Err(ScannerError::Timeout)
    }

    fn run_scan(
        &mut self,
        area: &Area,
        curves: &Curves,
        progress: &mut dyn FnMut(f32),
        cancel: &AtomicBool,
    ) -> Result<Image> {
        self.wait_until_idle()?;
        self.greet(area, curves)?;
        let (setup, calibration) = match area.resolution().source() {
            Source::Film => {
                let setup = self.adjust(area)?;
                area.in_step(setup.line)?;
                let calibration = self.calibrate(area, &setup)?;
                (setup, calibration)
            }
            Source::Glass => {
                let setup = self.adjust_on_glass(area)?;
                area.in_step(setup.line)?;
                let calibration = self.calibrate_on_glass(area, &setup)?;
                (setup, calibration)
            }
        };
        self.start_scan(area, curves, &setup, &calibration)?;
        let image = self.receive(area, progress, cancel)?;
        self.wait_until_idle()?;
        self.send([0x1e, 0x93], &[0])?;
        Ok(image)
    }

    fn report(&mut self) -> Result<()> {
        self.ask([0x1e, 0x53], 42).map(drop)
    }

    /// The light source it is set to: 1, the glass, which is how it starts; 2, film.
    fn source(&mut self) -> Result<u8> {
        Ok(self.ask([0x1e, 0xa1], 1)?[0])
    }

    /// Epson's driver always asks for it together with something else, which is zero in every capture.
    fn check_source(&mut self) -> Result<()> {
        self.source()?;
        self.ask([0x1e, 0x65], 1).map(drop)
    }

    /// Announces the area and sets its light. Says which source it had.
    fn set_source(&mut self, area: &Area) -> Result<u8> {
        self.check_source()?;
        self.report()?;
        self.send([0x1e, 0x57], &area.announcement())?;
        let had = self.source()?;
        self.send([0x1e, 0xa2], &[area.resolution().source() as u8])?;
        self.send([0x1e, 0x8d], &[division(area.resolution().sensor())])?;
        Ok(had)
    }

    /// From idle to having the light set and the head where it calibrates: at the gap of the film holder, or at home.
    fn greet(&mut self, area: &Area, curves: &Curves) -> Result<()> {
        let reset = [0x1b, 0x40];
        self.command(reset)?;
        self.send([0x1e, 0x93], &[1])?;
        self.report()?;
        self.command(reset)?;
        self.report()?;
        let name = self.name()?;
        if !name.starts_with(NAME) {
            return Err(ScannerError::Unsupported(format!("not a V100: its name is \"{name}\"")));
        }
        self.check_source()?;
        self.check_source()?;
        self.command(reset)?;
        self.report()?;
        self.check_source()?;
        for (destination, gamma) in GAMMAS.into_iter().zip(&curves.coarse) {
            self.load(destination, gamma)?;
        }
        self.wait_for_the_lamp()?;
        let source = area.resolution().source();
        if self.set_source(area)? != source as u8 {
            // When the source changes, the head goes to its place by itself.
            self.wait_for_the_lamp()?;
            self.set_source(area)?;
            return Ok(());
        }
        match source {
            Source::Glass => Ok(()),
            Source::Film => self.go_to_the_light(),
        }
    }

    /// Takes the head to the gap of the film holder, unless it is there.
    fn go_to_the_light(&mut self) -> Result<()> {
        match self.position()? {
            // The lamp took it there when it was switched on. Sending it again leaves it twice as far, and it calibrates on the film.
            AT_THE_LIGHT => return Ok(()),
            0 => {}
            p => return Err(head_at(p, &format!("0 or at {AT_THE_LIGHT}"))),
        }
        self.send([0x1e, 0x25], &[0])?;
        self.load(MOTOR, &to_bytes(&Move::TO_THE_LIGHT.table()))?;
        self.send([0x1e, 0x01], &Move::TO_THE_LIGHT.bytes())?;
        self.command([0x1e, 0x05])?;
        self.wait_until_idle()
    }

    /// Where the head is, in steps from its home.
    fn position(&mut self) -> Result<u16> {
        let p = self.ask([0x1e, 0x86], 4)?;
        Ok(u16::from_le_bytes([p[0], p[1]]))
    }

    /// The electrical levels and the gains (`1e 31`).
    fn levels(&mut self, level: [u8; COLORS], gains: [u8; COLORS]) -> Result<()> {
        let [r, g, b] = level;
        let [gr, gg, gb] = gains;
        self.send([0x1e, 0x31], &[r, 0, g, 0, b, 0, 0, 0, gr, gg, gb, 0])
    }

    /// Epson's driver reads them back before setting them again.
    fn refresh_levels(&mut self, level: [u8; COLORS], gains: [u8; COLORS]) -> Result<()> {
        self.ask([0x1e, 0x92], 12)?;
        self.levels(level, gains)
    }

    /// What goes before each read: the mode, the timing, the window, the black that is subtracted and `1e 43`.
    fn prepare_read(
        &mut self,
        (mode, half): (u8, &[u8; 12]),
        timing: &[u8; 26],
        window: &[u8; 22],
        levels: [u16; 9],
    ) -> Result<()> {
        self.send([0x1e, 0x11], &[mode])?;
        self.send([0x1e, 0x21], timing)?;
        self.send([0x1e, 0x41], window)?;
        let mut b = [0u8; 18];
        for (i, n) in levels.into_iter().enumerate() {
            b[2 * i..2 * i + 2].copy_from_slice(&n.to_le_bytes());
        }
        self.send([0x1e, 0x42], &b)?;
        self.send([0x1e, 0x43], half)
    }

    /// A calibration read (`1e 47`), which arrives whole with a single status at the end.
    fn read_calibration(&mut self, columns: usize, lines: usize, bytes: usize) -> Result<Vec<u8>> {
        self.write(&[0x1e, 0x47])?;
        let mut reading = self.read(columns * COLORS * bytes * lines + STATUS)?;
        let useful = without_status(&reading)?.len();
        reading.truncate(useful);
        Ok(reading)
    }

    /// A question that follows the change of settings in every capture; what it tells is not known.
    fn ask_87(&mut self) -> Result<()> {
        self.command([0x1e, 0x87])?;
        self.write(&[0])?;
        self.read(10).map(drop)
    }

    /// The electrical level and the gains, which the scanner finds by itself on its white strip when it uses the glass.
    fn adjust_on_glass(&mut self, area: &Area) -> Result<Setup> {
        let resolution = area.resolution();
        let (sensor, line) = (resolution.sensor(), glass::line(resolution));
        self.ask_87()?;
        self.report()?;
        self.send([0x1e, 0x57], &area.announcement())?;
        match self.position()? {
            0 => {}
            p => return Err(head_at(p, "0")),
        }
        let [a, b, c, d] = line.to_le_bytes();
        for begin in [1, 0] {
            self.send([0x1e, 0x46], &[division(sensor), begin, a, b, c, d, 0, 0])?;
            self.wait_for_adjustment()?;
        }
        let r = self.ask([0x1e, 0x92], 12)?;
        let (level, gains) = ([r[0], r[2], r[4]], [r[8], r[9], r[10]]);
        let calibration_timing = glass::timing(resolution, false);
        let mode = (division(sensor), &HALF_GLASS);
        self.levels(level, gains)?;
        self.prepare_read(mode, &calibration_timing, &area.window(Reading::Edge), [0; 9])?;
        let black = u16s(&self.read_calibration(sensor.edge().len(), 4, 2)?);
        Ok(Setup {
            sensor,
            mode,
            line,
            calibration_timing,
            image: (glass::timing(resolution, true), &HALF_GLASS_IMAGE),
            level,
            gains,
            black: blacks(&black, area),
        })
    }

    /// `1e 04` answers 2 while it searches and 1 when it is done.
    fn wait_for_adjustment(&mut self) -> Result<()> {
        self.insist(Duration::from_millis(400), BUSY_TIMEOUT, |s| match s.ask([0x1e, 0x04], 1)?[0] {
            1 => Ok(true),
            2 => Ok(false),
            r => Err(ScannerError::Protocol(format!("the glass adjustment answered {r:#04x}"))),
        })
    }

    /// The white of the strip and, with the light off, the black.
    fn calibrate_on_glass(&mut self, area: &Area, setup: &Setup) -> Result<Calibration> {
        let columns = area.columns().len();
        self.levels(setup.level, setup.gains)?;
        let white = self.read_white(area, setup)?;
        self.wait_until_idle()?;
        self.send([0x1e, 0xa2], &[0])?;
        self.levels(setup.level, setup.gains)?;
        let window = area.window(Reading::Black);
        self.prepare_read(setup.mode, &setup.calibration_timing, &window, [0; 9])?;
        self.send([0x1e, 0x41], &window)?;
        let black = u16s(&self.read_calibration(columns, calibration::GLASS_BLACK_LINES, 2)?);
        self.send([0x1e, 0xa2], &[Source::Glass as u8])?;
        self.position()?;
        setup.table(area, &white, &black)
    }

    /// The electrical level and the exposure.
    fn adjust(&mut self, area: &Area) -> Result<Setup> {
        let sensor = area.resolution().sensor();
        let (_, steps) = area.resolution().advance();
        let mode = (FILM | division(sensor), &HALF);
        let mut exposure = Exposure::new(sensor, steps)?;

        // A read that decides nothing, always the same.
        let one = [1; COLORS];
        self.levels(INITIAL_LEVEL, one)?;
        self.refresh_levels(INITIAL_LEVEL, one)?;
        let mut timing = [0u8; 26];
        (timing[1], timing[12]) = (0x4b, 0x2a);
        self.prepare_read((2, &HALF_GLASS), &timing, &area.window(Reading::First), [0; 9])?;
        self.read_calibration(512, 4, 2)?;
        self.ask_87()?;
        self.report()?;
        self.send([0x1e, 0x57], &area.announcement())?;
        self.position()?;

        // The electrical level.
        let gains = exposure.gains();
        self.levels(INITIAL_LEVEL, gains)?;
        let at_the_edge = exposure.timing().bytes_at_the_edge(sensor);
        let mut first_bytes = at_the_edge;
        first_bytes[25] = 0;
        self.send([0x1e, 0x21], &first_bytes)?;
        self.refresh_levels(INITIAL_LEVEL, gains)?;
        let edge = area.window(Reading::Edge);
        self.prepare_read(mode, &at_the_edge, &edge, [0; 9])?;
        self.ask([0x1e, 0x92], 12)?;
        self.refresh_levels(INITIAL_LEVEL, gains)?;
        let mut search = LevelSearch::default();
        while !search.finished() {
            self.levels(search.values(), gains)?;
            self.send([0x1e, 0x41], &edge)?;
            search.measure(&u16s(&self.read_calibration(sensor.edge().len(), 4, 2)?))?;
        }
        let level = search.values();

        // The exposure.
        self.send([0x1e, 0xa2], &[2])?;
        self.refresh_levels(level, gains)?;
        self.send([0x1e, 0x21], &exposure.timing().bytes(sensor))?;
        let light = area.window(Reading::Light);
        self.refresh_levels(level, gains)?;
        self.prepare_read(mode, &exposure.timing().bytes(sensor), &light, [0; 9])?;
        while exposure.needs_light() {
            self.send([0x1e, 0x21], &exposure.timing().bytes(sensor))?;
            self.send([0x1e, 0x41], &light)?;
            exposure.measure(&self.read_calibration(sensor.pixels(), 4, 1)?)?;
        }
        let timing = exposure.timing();
        self.send([0x1e, 0x21], &timing.bytes(sensor))?;
        self.refresh_levels(level, exposure.gains())?;
        self.prepare_read(mode, &timing.bytes(sensor), &light, [0; 9])?;
        while !exposure.finished() {
            self.levels(level, exposure.gains())?;
            self.send([0x1e, 0x41], &light)?;
            exposure.measure(&self.read_calibration(sensor.pixels(), 4, 1)?)?;
        }
        let gains = exposure.gains();

        // The black with those settings, to subtract it from the white.
        let at_the_edge = timing.bytes_at_the_edge(sensor);
        self.send([0x1e, 0x21], &at_the_edge)?;
        self.levels(level, gains)?;
        self.prepare_read(mode, &at_the_edge, &edge, [0; 9])?;
        let black = u16s(&self.read_calibration(sensor.edge().len(), 4, 2)?);
        let bytes = timing.bytes(sensor);
        Ok(Setup {
            sensor,
            mode,
            line: timing.line,
            calibration_timing: bytes,
            image: (bytes, &HALF),
            level,
            gains,
            black: blacks(&black, area),
        })
    }

    /// The 16 lines with light, moving two motor steps per line.
    fn read_white(&mut self, area: &Area, setup: &Setup) -> Result<Vec<u16>> {
        self.send([0x1e, 0x01], &Move::CALIBRATE.bytes())?;
        self.prepare_read(setup.mode, &setup.calibration_timing, &area.window(Reading::White), setup.black)?;
        self.load(MOTOR, &((setup.line / WHITE_LINE_PERIODS) as u16).to_le_bytes())?;
        Ok(u16s(&self.read_calibration(area.columns().len(), calibration::WHITE_LINES, 2)?))
    }

    /// The white and the black of every column.
    fn calibrate(&mut self, area: &Area, setup: &Setup) -> Result<Calibration> {
        self.send([0x1e, 0x21], &setup.calibration_timing)?;
        self.levels(setup.level, setup.gains)?;
        let white = self.read_white(area, setup)?;

        // The head comes back from the lines of the white.
        self.wait_until_idle()?;
        self.command([0x1e, 0xfa])?;
        self.send([0x1e, 0x21], &setup.calibration_timing)?;
        self.levels(setup.level, setup.gains)?;
        self.prepare_read(setup.mode, &setup.calibration_timing, &area.window(Reading::Black), [0; 9])?;
        let black = u16s(&self.read_calibration(area.columns().len(), calibration::BLACK_LINES, 2)?);
        self.position()?;
        // What comes before loading the curves, with film only.
        self.send([0x1e, 0x21], &setup.calibration_timing)?;
        setup.table(area, &white, &black)
    }

    /// Takes the head to the area and starts reading.
    fn start_scan(&mut self, area: &Area, curves: &Curves, setup: &Setup, calibration: &Calibration) -> Result<()> {
        let line = setup.line;
        let (timing, half) = setup.image;
        for (destination, curve) in CURVES.into_iter().zip(&curves.fine) {
            self.load(destination, &to_bytes(curve))?;
        }
        let approach = area.to_the_area(line);
        self.load(MOTOR, &to_bytes(&approach.table()))?;
        self.send([0x1e, 0x01], &approach.bytes())?;
        self.command([0x1e, 0x05])?;
        self.wait_until_idle()?;
        self.levels(setup.level, setup.gains)?;
        self.send([0x1e, 0x01], &area.sweep(line).bytes())?;
        let window = area.window(Reading::Image { exponents: calibration.steps() });
        self.prepare_read((setup.mode.0, half), &timing, &window, calibration.levels)?;
        self.load(CALIBRATION, &calibration.table)?;
        match area.startup(line) {
            Some(ramp) => self.load(MOTOR, &to_bytes(&ramp))?,
            None => self.load(MOTOR, &(area.period(line) as u16).to_le_bytes())?,
        }
        self.write(&[0x1e, 0x47])
    }

    fn receive(&mut self, area: &Area, progress: &mut dyn FnMut(f32), cancel: &AtomicBool) -> Result<Image> {
        let mut lines = Lines::new(*area);
        while lines.next_read() > 0 {
            if cancel.load(Ordering::Relaxed) {
                self.write(&[0x1e, 0x18])?;
                // In this second the scanner throws away the image it had ready. Reading earlier collects that instead of the answer, and
                // leaves it half done, taking no commands.
                (self.pause)(Duration::from_secs(1));
                self.accepted(&[0x1e, 0x18])?;
                self.wait_until_idle()?;
                return Err(ScannerError::Cancelled);
            }
            let reading = self.read(lines.next_read())?;
            lines.take_in(&reading)?;
            progress(lines.progress());
        }
        lines.image()
    }
}

/// What is decided before calibrating and holds for the whole scan.
struct Setup {
    sensor: Sensor,
    /// The value of `1e 11`, and that of `1e 43` in the calibration reads.
    mode: (u8, &'static [u8; 12]),
    /// How long a line lasts.
    line: u32,
    /// The timing (`1e 21`) of the calibration, and that of the image with its `1e 43`.
    calibration_timing: [u8; 26],
    image: ([u8; 26], &'static [u8; 12]),
    level: [u8; COLORS],
    gains: [u8; COLORS],
    black: [u16; 9],
}

impl Setup {
    fn table(&self, area: &Area, white: &[u16], black: &[u16]) -> Result<Calibration> {
        let useful = area.useful_columns() as usize;
        calibration::compute(white, black, area.columns().len(), useful, self.sensor == Sensor::Full)
    }
}

/// The bit of `1e 11` that film reads carry.
const FILM: u8 = 0x08;

/// The value of `1e 8d`: how the sensor joins columns. It is also that of `1e 11` on the glass.
fn division(sensor: Sensor) -> u8 {
    match sensor {
        Sensor::Sixth => 3,
        Sensor::Quarter => 2,
        Sensor::Half => 1,
        Sensor::Full => 0,
    }
}

fn head_at(position: u16, expected: &str) -> ScannerError {
    ScannerError::Protocol(format!("the head is at {position}, and it was expected at {expected}"))
}

/// The average of each colour, truncated; at 3200, that of the odd columns of the sensor and that of the even ones, which come
/// from two rows. The one of the area's first column goes first.
fn blacks(reading: &[u16], area: &Area) -> [u16; 9] {
    let mut levels = [0; 9];
    let sensor = area.resolution().sensor();
    let begin = area.columns().start as usize;
    let pixels = reading.as_chunks::<COLORS>().0;
    let first = sensor.edge().start as usize;
    let per_line = sensor.edge().len();
    for color in 0..COLORS {
        for side in 0..2 {
            let own = pixels
                .iter()
                .enumerate()
                .filter(|(i, _)| sensor != Sensor::Full || (first + i % per_line + begin + side).is_multiple_of(2));
            let (sum, n) = own.fold((0u32, 0u32), |(s, n), (_, p)| (s + u32::from(p[color]), n + 1));
            levels[COLORS + 2 * color + side] = (sum / n.max(1)) as u16;
        }
    }
    levels
}

fn u16s(b: &[u8]) -> Vec<u16> {
    b.as_chunks().0.iter().copied().map(u16::from_le_bytes).collect()
}

fn to_bytes(v: &[u16]) -> Vec<u8> {
    v.iter().flat_map(|v| v.to_le_bytes()).collect()
}
