//! The whole driver against a simulated V100 that remembers where the head is, whether the lamp is ready and which source it has. That
//! the commands are Epson's, byte by byte, is checked elsewhere, against captures of its driver: they carry its firmware, and so
//! they are not public.

use std::collections::VecDeque;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::Duration;

use cedar_v100::area::{Area, Bits, Resolution, Source};
use cedar_v100::v100::{Curves, V100, firmware};
use cedar_v100::{ControlRequest, Result, ScannerError, UsbTransport};
use proptest::prelude::*;

const ENDPOINT_OUT: u8 = 0x02;
const ENDPOINT_IN: u8 = 0x81;

fn with_status(mut data: Vec<u8>) -> Vec<u8> {
    let n = (data.len() as u32).to_le_bytes();
    data.extend([2, n[0], n[1], n[2], n[3], 0, 0x80, 0]);
    data
}

fn image_read(n: usize) -> Vec<u8> {
    with_status((0..n - 8).map(|i| (i % 251) as u8).collect())
}

/// Film at 400 ppi, in the middle of the holder.
fn holder_area() -> Area {
    Area::new(Resolution::P400, (79, 771), (367, 552), Bits::Sixteen).unwrap()
}

#[derive(Debug, PartialEq)]
enum Due {
    Command,
    Data(u8, usize),
    Destination,
    Table(usize),
    Firmware(usize),
}

/// What can be seen from outside once the driver has the scanner.
#[derive(Debug, Default)]
struct Seen {
    commands: Vec<[u8; 2]>,
    /// Where the head was at each read of the exposure and at the one of the white.
    light: Vec<u32>,
    firmware: usize,
    cancelled: bool,
    /// The blacks (`1e 42`) set before reading the white and before the image.
    blacks: Vec<[u16; 9]>,
    /// How long the driver has waited, by its clock.
    waited: Duration,
}

/// A V100 as seen in the captures and in the real scanner. What a real one does not forgive is an error here: a command with another
/// half done, with the head moving or before reading the answer.
struct Simulated {
    seen: Arc<Mutex<Seen>>,
    due: Due,
    answers: VecDeque<Vec<u8>>,
    has_firmware: bool,
    source: u8,
    /// Steps from its home.
    head_at: u32,
    lamp: bool,
    /// With the light off for a moment (`1e a2`, `00`) to read the black of the glass.
    dark_now: bool,
    /// How many more times it will answer that it is searching for the glass adjustment (`1e 04`), and what it answers at the end.
    searching: u32,
    adjusted: u8,
    /// The two passes of that adjustment since the light was set.
    adjustments: u32,
    /// Status questions left until the head stops.
    moving: u32,
    /// When the lamp will be ready, by the driver's clock.
    ready_at: Duration,
    travel: u32,
    level: [u8; 3],
    gain: [u8; 3],
    timing: [u8; 26],
    window: [u8; 22],
    delivering: bool,
    black: [u16; 9],
    /// When it was cancelled, by that clock: until a second later, what there is to read is still image.
    cancelled_at: Option<Duration>,
    /// Owing something from a program that was cut short: it accepts nothing until that is read.
    stuck: bool,
    /// What it sends after getting unstuck, when it looked as if there was nothing left.
    then_sends: Vec<Vec<u8>>,
    /// Accepts the first question and, once answered, nothing else until it is emptied.
    gets_stuck: bool,
    /// The next read of an image will not come, and meanwhile it only answers to the status and to cancelling.
    goes_silent: bool,
    silent: bool,
    /// The last motor table (`1e 84`, destination `04`).
    motor: Vec<u8>,
    destination: u8,
    /// The command it answers no to.
    refuses: Option<[u8; 2]>,
    /// Fails at the transfer of that number.
    fails_at: Option<usize>,
    transfers: usize,
    name: &'static [u8; 28],
}

const NAME: &[u8; 28] = b"EPSON   GT-S600         1.08";
const LIGHT: u32 = 2532;
/// What it answers when the glass adjustment ends.
const ADJUSTED: [u8; 12] = [0x7a, 0, 0x84, 0, 0x84, 0, 0, 0, 0x2e, 0x32, 0x33, 0];

impl Simulated {
    /// Switched on some time ago, with the lamp off.
    fn fresh() -> (Self, Arc<Mutex<Seen>>) {
        let seen = Arc::new(Mutex::new(Seen::default()));
        let s = Simulated {
            seen: seen.clone(),
            due: Due::Command,
            answers: VecDeque::new(),
            has_firmware: true,
            source: 2,
            head_at: 0,
            lamp: false,
            dark_now: false,
            searching: 0,
            adjusted: 1,
            adjustments: 0,
            moving: 0,
            ready_at: Duration::ZERO,
            travel: 0,
            level: [0; 3],
            gain: [0; 3],
            timing: [0; 26],
            window: [0; 22],
            delivering: false,
            black: [0; 9],
            cancelled_at: None,
            stuck: false,
            then_sends: vec![],
            gets_stuck: false,
            goes_silent: false,
            silent: false,
            motor: Vec::new(),
            destination: 0,
            refuses: None,
            fails_at: None,
            transfers: 0,
            name: NAME,
        };
        (s, seen)
    }

    fn seen(&self) -> MutexGuard<'_, Seen> {
        self.seen.lock().unwrap()
    }

    fn cold(&self) -> bool {
        self.seen().waited < self.ready_at
    }

    /// Eleven seconds, as in the captures.
    fn warm_up(&mut self) {
        let now = self.seen().waited;
        self.ready_at = now + Duration::from_secs(11);
    }

    fn count_transfer(&mut self) -> Result<()> {
        self.transfers += 1;
        match self.fails_at {
            Some(n) if self.transfers > n => Err(ScannerError::Disconnected),
            _ => Ok(()),
        }
    }

    fn accept(&mut self) {
        self.answers.push_back(vec![6]);
    }

    fn command(&mut self, command: [u8; 2]) {
        if command != [0x1b, 0x03] {
            assert_eq!(self.moving, 0, "{command:02x?} with the head moving");
            self.seen().commands.push(command);
        }
        assert!(self.has_firmware || command[0] == 0x1b, "{command:02x?} without firmware");
        assert!(
            !self.silent || matches!(command, [0x1b, 0x03] | [0x1e, 0x18]),
            "{command:02x?} with a read that does not come"
        );
        self.due = match command {
            [0x1b, 0x03] => {
                let warm_up = u8::from(self.cold());
                let moving_bit = if self.moving > 0 || self.silent { 0x40 } else { 0 };
                self.answers.push_back(match self.has_firmware {
                    true => vec![0x18 | moving_bit | warm_up, 0x81],
                    false => vec![0x08, 0],
                });
                self.moving = self.moving.saturating_sub(1);
                return;
            }
            [0x1b, 0x13] => return self.answers.push_back(self.name.to_vec()),
            [0x1e, 0x53] => return self.answers.push_back(vec![0; 42]),
            [0x1e, 0xa1] => return self.answers.push_back(vec![self.source]),
            [0x1e, 0x65] => return self.answers.push_back(vec![0]),
            [0x1e, 0x92] => {
                return self.answers.push_back(if self.adjustments == 2 { ADJUSTED.to_vec() } else { vec![0; 12] });
            }
            [0x1e, 0x04] => {
                let r = if self.searching > 0 { 2 } else { self.adjusted };
                self.searching = self.searching.saturating_sub(1);
                return self.answers.push_back(vec![r]);
            }
            [0x1e, 0x86] => {
                let p = (self.head_at as u16).to_le_bytes();
                return self.answers.push_back([p, p].concat());
            }
            [0x1e, 0x47] if std::mem::take(&mut self.goes_silent) => return self.silent = true,
            [0x1e, 0x47] => return self.parse_scan(),
            [0x1b, 0x40] => Due::Command,
            [0x1e, 0x05] => {
                self.head_at += self.travel;
                self.moving = 3;
                Due::Command
            }
            [0x1e, 0xfa] => {
                self.head_at = 0;
                Due::Command
            }
            [0x1e, 0x18] => {
                let a = {
                    let mut v = self.seen();
                    v.cancelled = true;
                    v.waited
                };
                (self.delivering, self.head_at, self.moving, self.cancelled_at) = (false, 0, 3, Some(a));
                self.answers.truncate(1);
                if std::mem::take(&mut self.silent) {
                    // Like the real one: before accepting, it closes, empty, the read it owed.
                    self.answers.push_back(vec![]);
                }
                Due::Command
            }
            [0x1b, 0x06] => Due::Firmware(0),
            [0x1b, 0x16] => Due::Data(0x16, 1),
            [0x1e, 0x84] => Due::Destination,
            [0x1e, what] => {
                let n = match what {
                    0x93 | 0xa2 | 0x8d | 0x25 | 0x11 | 0x87 => 1,
                    0x01 | 0x31 | 0x43 => 12,
                    0x46 => 8,
                    0x42 => 18,
                    0x41 => 22,
                    0x21 => 26,
                    0x57 => 42,
                    _ => panic!("a command that is not in the captures: {command:02x?}"),
                };
                Due::Data(what, n)
            }
            _ => panic!("a command that is not in the captures: {command:02x?}"),
        };
        match self.refuses {
            Some(r) if r == command => self.answers.push_back(vec![0x15]),
            _ => self.accept(),
        }
    }

    fn data(&mut self, what: u8, d: &[u8]) {
        let color = |i: usize| [d[i], d[i + 1], d[i + 2]];
        match what {
            0x93 => {
                // When it starts with the film source set, the head goes to the light by itself.
                if d[0] == 1 && !self.lamp {
                    self.warm_up();
                    self.head_at = if self.source == 2 { LIGHT } else { 0 };
                }
                self.lamp = d[0] == 1;
            }
            0xa2 if d[0] == 0 => self.dark_now = true,
            0xa2 if d[0] != self.source => {
                (self.source, self.head_at, self.dark_now) = (d[0], if d[0] == 2 { LIGHT } else { 0 }, false);
                self.warm_up();
            }
            0xa2 => self.dark_now = false,
            0x46 => {
                assert!(
                    !self.cold() && self.head_at == 0 && self.source == 1,
                    "adjusts without light or away from the strip"
                );
                assert_eq!(u32::from(d[1]), 1 - self.adjustments % 2, "the two passes of the adjustment, in order");
                (self.adjustments, self.searching) = (self.adjustments % 2 + 1, 3);
            }
            0x01 => self.travel = u32::from_le_bytes([d[0], d[1], d[2], d[3]]) + 512,
            0x31 => (self.level, self.gain) = ([d[0], d[2], d[4]], color(8)),
            0x21 => self.timing.copy_from_slice(d),
            0x41 => self.window.copy_from_slice(d),
            0x42 => self.black = std::array::from_fn(|i| u16::from_le_bytes([d[2 * i], d[2 * i + 1]])),
            0x16 => self.has_firmware = true,
            _ => {}
        }
        match what {
            // A question with a byte of data: it answers without accepting first.
            0x87 => self.answers.push_back(vec![0; 10]),
            _ => self.accept(),
        }
    }

    /// What the sensor would return with the current settings.
    fn parse_scan(&mut self) {
        let u32s = |i: usize| u32::from_le_bytes(self.window[i..i + 4].try_into().unwrap());
        let u24 = |i: usize| f64::from(u32::from_le_bytes([self.timing[i], self.timing[i + 1], self.timing[i + 2], 0]));
        let first = usize::from(u16::from_le_bytes([self.window[0], self.window[1]]));
        let columns = usize::from(u16::from_le_bytes([self.window[2], self.window[3]])) - first;
        let (lines, per_read, format) = (u32s(4), u32s(18), self.window[8]);
        let bytes = if format & 1 == 1 { 1 } else { 2 };
        let is_image = self.window[17] == 0xa0;
        let pixels = match format >> 4 {
            0 => columns,
            1 => columns / 2,
            2 => columns / 4,
            3 => columns / 8,
            _ => columns * 3 / 4,
        };
        if lines == 4 && bytes == 1 && !is_image || self.window[11] == 0x40 {
            assert!(!self.cold(), "calibrates with the lamp still cold");
            self.seen().light.push(self.head_at);
        }
        if is_image || self.window[11] == 0x40 {
            self.seen().blacks.push(self.black);
        }
        if is_image {
            assert!(!self.dark_now, "the image, with the light off");
        }
        if self.source == 1 && lines == 16 && !is_image {
            // The white of the glass reads 16 lines with light, and the black another 16 without it.
            assert_eq!(self.dark_now, self.window[11] != 0x40, "the white, with light; the black, without it");
            assert_eq!(
                (self.level, self.gain),
                ([0x7a, 0x84, 0x84], [0x2e, 0x32, 0x33]),
                "with the adjustment it found"
            );
        }
        // With light, in proportion to what each colour gathers; in the dark, the electrical level.
        let value: [u16; 3] = std::array::from_fn(|c| {
            let dark = (f64::from(self.level[c]) - 118.0) * 125.0;
            let joins = (u24(0) - u24(3 + 3 * c)) / 18000.0;
            let white = 230.0 * joins * [0.85, 1.0, 1.0][c] * 52.0 / f64::from(73 - self.gain[c]);
            let lit = match self.source {
                2 if self.head_at == LIGHT => 1.0,
                1 if self.head_at == 0 && !self.dark_now => 1.0,
                _ => 0.1,
            };
            match bytes {
                1 => (white * lit).min(255.0) as u16,
                _ if self.window[11] == 0x40 => (white * lit * 220.0).min(65535.0) as u16,
                _ => dark.clamp(0.0, 65535.0) as u16,
            }
        });
        let mut left = lines;
        while left > 0 {
            let n = left.min(per_read);
            // The sensor's even columns, from another row than the odd ones, are a little darker: 60 counts.
            let even_dark = |i: usize| u16::from((first + i % pixels).is_multiple_of(2) && bytes == 2) * 60;
            let samples = (0..n as usize * pixels).flat_map(|i| value.map(|v| v.saturating_sub(even_dark(i))));
            let data = match bytes {
                1 => samples.map(|v| v.min(255) as u8).collect(),
                _ => samples.flat_map(u16::to_le_bytes).collect(),
            };
            self.answers.push_back(with_status(data));
            left -= n;
        }
        self.delivering = is_image;
    }
}

impl UsbTransport for Simulated {
    fn bulk_write(&mut self, endpoint: u8, data: &[u8], _: Duration) -> Result<usize> {
        self.count_transfer()?;
        assert_eq!(endpoint, ENDPOINT_OUT);
        if self.stuck {
            return Err(ScannerError::Timeout);
        }
        let cancels = data == [0x1e, 0x18];
        // Half way through an image it also accepts the question about the status, and answers it after what is left.
        let ask = data == [0x1b, 0x03];
        assert!(
            self.answers.is_empty() || (self.delivering && (cancels || ask)),
            "{data:02x?} without reading what is left"
        );
        match std::mem::replace(&mut self.due, Due::Command) {
            Due::Command => self.command(data.try_into().expect("a command is two bytes")),
            Due::Data(what, n) => {
                assert_eq!(data.len(), n, "the data of 1e {what:02x}");
                self.data(what, data);
            }
            Due::Destination => {
                assert_eq!(data.len(), 8);
                self.destination = data[0];
                self.due = Due::Table(u32::from_le_bytes([data[5], data[6], data[7], 0]) as usize);
            }
            Due::Table(n) => {
                assert_eq!(data.len(), n);
                if self.destination == 4 {
                    if let Ok(period) = <[u8; 2]>::try_from(data) {
                        // Like the real one, which delivers nothing when the motor and the line are out of step.
                        let line = u32::from_le_bytes([self.timing[0], self.timing[1], self.timing[2], 0]);
                        let (lines, steps) = (u32::from(self.window[9]), u32::from(self.window[10]));
                        assert_eq!(
                            line * lines,
                            16 * steps * u32::from(u16::from_le_bytes(period)),
                            "the motor and the line"
                        );
                    }
                    self.motor = data.to_vec();
                }
                self.accept();
            }
            Due::Firmware(0) => {
                assert_eq!(data, [1, 0, 1, 0]);
                self.due = Due::Firmware(1);
            }
            Due::Firmware(1) => {
                self.seen().firmware = data.len();
                self.due = Due::Firmware(2);
            }
            Due::Firmware(_) => self.accept(),
        }
        Ok(data.len())
    }

    fn bulk_read(&mut self, endpoint: u8, buf: &mut [u8], _: Duration) -> Result<usize> {
        self.count_transfer()?;
        assert_eq!(endpoint, ENDPOINT_IN);
        if let Some(a) = self.cancelled_at.take()
            && self.seen().waited - a >= Duration::from_secs(1)
        {
            self.answers.drain(..self.answers.len() - 1);
        }
        if self.stuck && self.answers.is_empty() {
            self.stuck = false;
            self.delivering = !self.then_sends.is_empty();
            self.answers.extend(self.then_sends.drain(..));
            return Err(ScannerError::Timeout);
        }
        if self.silent && self.answers.is_empty() {
            return Err(ScannerError::Timeout);
        }
        let mut data = self.answers.pop_front().expect("it reads and the scanner has nothing to say");
        // Like the real one: a piece at a time, in whole packets.
        if data.len() > buf.len().min(65_024) {
            self.answers.push_front(data.split_off(buf.len().min(65_024)));
        }
        buf[..data.len()].copy_from_slice(&data);
        self.stuck |= std::mem::take(&mut self.gets_stuck);
        if self.answers.is_empty() && self.then_sends.is_empty() && self.delivering {
            (self.delivering, self.head_at, self.moving) = (false, 0, 2);
        }
        Ok(data.len())
    }

    fn control(&mut self, _: ControlRequest, _: &mut [u8], _: Duration) -> Result<usize> {
        panic!("the driver uses no control requests")
    }
}

fn driver(s: Simulated) -> V100<Simulated> {
    let seen = s.seen.clone();
    V100::with_pauses(s, move |t| seen.lock().unwrap().waited += t)
}

fn run_scan(v100: &mut V100<Simulated>, area: &Area) -> Result<cedar_v100::image::Image> {
    v100.scan(area, &Curves::straight(), &mut |_| (), &AtomicBool::new(false))
}

fn small_area(r: Resolution, bits: Bits) -> Area {
    let x = if r.source() == Source::Glass { 50 } else { 51 };
    Area::new(r, (x, 200), (64, 40), bits).unwrap()
}

fn all_resolutions() -> Vec<Resolution> {
    [&Resolution::FOR_FILM[..], &Resolution::FOR_GLASS].concat()
}

/// What the real scanner showed and no capture did: with the lamp cold the head is already at the light, and sent there again it ends
/// up twice as far and calibrates on the film, without any error.
#[test]
fn always_calibrates_at_the_light_wherever_it_comes_from() {
    for (source, lamp) in [(2, false), (2, true), (1, false), (1, true)] {
        let (mut s, seen) = Simulated::fresh();
        (s.source, s.lamp) = (source, lamp);
        let mut v100 = driver(s);
        for time in 0..2 {
            let i = run_scan(&mut v100, &small_area(Resolution::P400, Bits::Sixteen)).unwrap();
            assert_eq!((i.width, i.height), (64, 40));
            let light = std::mem::take(&mut seen.lock().unwrap().light);
            assert!(light.len() >= 4 && light.iter().all(|&p| p == LIGHT), "source {source}, time {time}: {light:?}");
        }
        assert_eq!(v100.into_inner().source, 2);
    }
}

/// On the glass the scanner finds the adjustment by itself, on its white strip and with the head at home, wherever it comes from; and
/// nothing that is only for film is sent: the exposure search, going to the light or coming back.
#[test]
fn on_the_glass_it_calibrates_on_the_white_strip_with_the_scanners_adjustment() {
    for (source, lamp) in [(2, false), (2, true), (1, false), (1, true)] {
        let (mut s, seen) = Simulated::fresh();
        (s.source, s.lamp) = (source, lamp);
        s.head_at = if source == 2 && lamp { LIGHT } else { 0 };
        let mut v100 = driver(s);
        for time in 0..2 {
            let i = run_scan(&mut v100, &small_area(Resolution::C400, Bits::Sixteen)).unwrap();
            assert_eq!((i.width, i.height, i.source), (64, 40, Source::Glass));
            let mut v = seen.lock().unwrap();
            let (light, commands) = (std::mem::take(&mut v.light), std::mem::take(&mut v.commands));
            assert_eq!(light, [0], "source {source}, time {time}: only the white is read");
            assert_eq!(commands.iter().filter(|o| **o == [0x1e, 0x46]).count(), 2);
            assert!(!commands.iter().any(|o| [[0x1e, 0xfa], [0x1e, 0x25]].contains(o)), "{commands:02x?}");
        }
        let s = v100.into_inner();
        assert_eq!((s.source, s.dark_now), (1, false));
    }
}

/// From one source to the other without switching anything off.
#[test]
fn goes_from_the_glass_to_film_and_back() {
    let (s, seen) = Simulated::fresh();
    let mut v100 = driver(s);
    for (r, at) in
        [(Resolution::P400, LIGHT), (Resolution::C400, 0), (Resolution::P1200, LIGHT), (Resolution::C3200, 0)]
    {
        run_scan(&mut v100, &small_area(r, Bits::Eight)).unwrap();
        let light = std::mem::take(&mut seen.lock().unwrap().light);
        assert!(!light.is_empty() && light.iter().all(|&p| p == at), "{r:?}: {light:?}");
    }
}

#[test]
fn a_glass_adjustment_that_does_not_end_or_answers_otherwise_is_an_error() {
    let (mut s, seen) = Simulated::fresh();
    s.adjusted = 2;
    let r = run_scan(&mut driver(s), &small_area(Resolution::C400, Bits::Eight));
    assert_eq!(r.err(), Some(ScannerError::Timeout));
    assert!(seen.lock().unwrap().waited < Duration::from_secs(150), "it gives up after two minutes");

    let (mut s, seen) = Simulated::fresh();
    s.adjusted = 0;
    let r = run_scan(&mut driver(s), &small_area(Resolution::C400, Bits::Eight));
    let Err(ScannerError::Protocol(what)) = r else { panic!("{:?}", r.err()) };
    assert!(what.contains("adjustment") && what.contains("0x00"), "{what}");
    assert!(!seen.lock().unwrap().commands.contains(&[0x1e, 0x05]), "nothing moves");
}

#[test]
fn scans_at_every_resolution_and_both_depths() {
    for r in all_resolutions() {
        for bits in [Bits::Eight, Bits::Sixteen] {
            let (s, _) = Simulated::fresh();
            let i = run_scan(&mut driver(s), &small_area(r, bits)).unwrap();
            assert_eq!((i.width, i.height, i.bits, i.data.len()), (64, 40, bits, 64 * 40 * 3), "{r:?}");
        }
    }
}

/// At 3200 the sensor's odd and even columns come from two rows, and each has its own black. The one of the area's first column goes
/// first: the odd one with film and the even one, darker, on the glass. Below that, a single one. The same counts before reading the
/// white and before the image.
#[test]
fn at_3200_each_row_of_the_sensor_has_its_own_black() {
    for (r, two) in [
        (Resolution::P3200, Some(60)),
        (Resolution::C3200, Some(-60)),
        (Resolution::P1200, None),
        (Resolution::P400, None),
        (Resolution::C1200, None),
    ] {
        let (s, seen) = Simulated::fresh();
        run_scan(&mut driver(s), &small_area(r, Bits::Eight)).unwrap();
        let blacks = std::mem::take(&mut seen.lock().unwrap().blacks);
        let [white, image] = blacks[..] else { panic!("{blacks:?}") };
        for color in 0..3 {
            let [b0, b1, i0, i1] =
                [white[3 + 2 * color], white[4 + 2 * color], image[3 + 2 * color], image[4 + 2 * color]];
            assert!((400..1800).contains(&b0), "{r:?}: {b0}");
            if let Some(two) = two {
                assert_eq!((i32::from(b0) - i32::from(b1), i0, i1), (two, b0, b1), "{r:?}");
            } else {
                assert_eq!((b0, i0), (b1, i1), "{r:?}");
            }
        }
        assert_eq!(white[..3], [0; 3], "no white is subtracted when reading the white");
        assert!(image[..3].iter().all(|&b| b > 30_000), "{image:?}");
    }
}

/// The motor does not jump to a short step: if its period is below 78, it gets there with a ramp of 1,024 steps. The preview of the
/// glass has its own, in whole steps.
#[test]
fn the_motor_starts_with_a_ramp_when_it_goes_fast() {
    let mut with_ramp = 0;
    for r in all_resolutions() {
        let mut v100 = driver(Simulated::fresh().0);
        run_scan(&mut v100, &small_area(r, Bits::Eight)).unwrap();
        let s = v100.into_inner();
        let motor: Vec<u16> = s.motor.as_chunks().0.iter().copied().map(u16::from_le_bytes).collect();
        let last = *motor.last().unwrap();
        if r == Resolution::C133 {
            assert_eq!((motor.len(), motor[0], last), (384, 2500, 192));
        } else if motor.len() == 1 {
            assert!(last >= 78, "{r:?}: {last} without a ramp");
        } else {
            with_ramp += 1;
            assert_eq!((motor.len(), motor[0]), (1024, 156), "{r:?}");
            assert!(last < 78 && motor.is_sorted_by(|a, b| a >= b), "{r:?}: down to {last}");
        }
    }
    assert!(with_ramp > 2 && with_ramp < Resolution::FOR_FILM.len(), "{with_ramp}");
}

#[test]
fn if_the_scanner_refuses_it_stops_and_says_what() {
    for command in [[0x1e, 0x01], [0x1e, 0x31], [0x1e, 0x84]] {
        let (mut s, _) = Simulated::fresh();
        s.refuses = Some(command);
        let mut v100 = driver(s);
        let Err(ScannerError::Protocol(what)) = run_scan(&mut v100, &holder_area()) else { panic!("{command:02x?}") };
        assert!(what.contains("0x15") && what.contains(&format!("{command:02x?}")), "{what}");
    }
}

#[test]
fn a_head_where_it_is_not_expected_is_an_error_and_does_not_move() {
    let (mut s, seen) = Simulated::fresh();
    (s.lamp, s.head_at) = (true, 5064);
    let Err(ScannerError::Protocol(what)) = run_scan(&mut driver(s), &holder_area()) else { panic!("it scans") };
    assert!(what.contains("5064"), "{what}");
    assert!(!seen.lock().unwrap().commands.contains(&[0x1e, 0x05]));

    let (mut s, seen) = Simulated::fresh();
    (s.lamp, s.source, s.head_at) = (true, 1, 36);
    let r = run_scan(&mut driver(s), &small_area(Resolution::C400, Bits::Eight));
    let Err(ScannerError::Protocol(what)) = r else { panic!("it scans") };
    assert!(what.contains("at 36"), "{what}");
    assert!(!seen.lock().unwrap().commands.contains(&[0x1e, 0x46]), "it does not search for the adjustment either");
}

#[test]
fn gives_the_firmware_only_if_the_scanner_lacks_it() {
    let fake = vec![7u8; 65_536];
    let (mut s, seen) = Simulated::fresh();
    s.has_firmware = false;
    let mut v100 = driver(s);
    assert!(v100.prepare(|| Ok(vec![0; 100])).is_err(), "half a firmware is not sent");
    assert_eq!(seen.lock().unwrap().firmware, 0);
    v100.prepare(|| Ok(fake.clone())).unwrap();
    assert_eq!(seen.lock().unwrap().firmware, 65_536);
    v100.prepare(|| panic!("it already has it")).unwrap();
    run_scan(&mut v100, &small_area(Resolution::P400, Bits::Eight)).unwrap();
}

#[test]
fn asking_one_just_switched_on_gives_it_the_firmware_first() {
    let (mut s, seen) = Simulated::fresh();
    s.has_firmware = false;
    let mut v100 = driver(s);
    let (status, _, source) = v100.identify(|| Ok(vec![7u8; 65_536])).unwrap();
    assert_eq!((status[0] & 0x10, source), (0x10, 2));
    assert_eq!(seen.lock().unwrap().firmware, 65_536);
    v100.identify(|| panic!("it already has it")).unwrap();
}

#[test]
fn the_firmware_comes_from_epsons_file_and_no_other() {
    // What the scanner receives adds up to 0x88.
    let mut file = vec![0u8; 65_793];
    (file[256], file[255], file[65_792]) = (0x88, 9, 9);
    assert_eq!(firmware(&file).unwrap().len(), 65_536);
    assert!(firmware(&file[..65_792]).is_err());
    file[300] = 1;
    assert!(firmware(&file).is_err());
}

#[test]
fn cancelling_says_so_and_leaves_the_scanner_for_the_next() {
    let (s, seen) = Simulated::fresh();
    let mut v100 = driver(s);
    let cancel = AtomicBool::new(false);
    let area = Area::new(Resolution::P400, (101, 200), (64, 2000), Bits::Sixteen).unwrap();
    let mut last = 0.0;
    let r = v100.scan(
        &area,
        &Curves::straight(),
        &mut |a| {
            last = a;
            cancel.store(a > 0.3, Ordering::Relaxed);
        },
        &cancel,
    );
    assert_eq!(r.err(), Some(ScannerError::Cancelled));
    assert!(last > 0.3 && last < 1.0 && seen.lock().unwrap().cancelled, "{last}");
    let commands = seen.lock().unwrap().commands.len();
    assert_eq!(v100.scan(&area, &Curves::straight(), &mut |_| (), &cancel).err(), Some(ScannerError::Cancelled));
    assert_eq!(seen.lock().unwrap().commands.len(), commands, "cancelled before starting, it sends nothing");
    run_scan(&mut v100, &area).unwrap();
}

/// A program cut short during a scan: the scanner accepts nothing until what it had is read. Before this, only by switching it off.
#[test]
fn a_scanner_left_half_way_comes_back_without_switching_it_off() {
    let (mut s, _) = Simulated::fresh();
    s.stuck = true;
    s.answers.extend([image_read(62_216), vec![6]]);
    let mut v100 = driver(s);
    v100.prepare(|| panic!("it already has the firmware")).unwrap();
    run_scan(&mut v100, &small_area(Resolution::P400, Bits::Eight)).unwrap();
}

/// The other two leftovers of a program cut short: the image half read, and a read the scanner owes and does not send.
#[test]
fn what_another_program_left_half_done_is_let_go_before_starting() {
    let (mut s, _) = Simulated::fresh();
    s.delivering = true;
    s.answers.extend([image_read(62_216), image_read(62_216)]);
    let (mut t, _) = Simulated::fresh();
    t.silent = true;
    // Measured: 1,914 bytes, two seconds of silence and, when asked, more image.
    let (mut u, _) = Simulated::fresh();
    u.stuck = true;
    u.answers.push_back(image_read(1914));
    u.then_sends = vec![image_read(62_216); 2];
    // And killed with a third of the image read: 512 bytes of image instead of a status, and then it does not even accept cancelling.
    let (mut w, _) = Simulated::fresh();
    (w.delivering, w.gets_stuck) = (true, true);
    w.answers.push_back(image_read(512 + 1334));
    w.then_sends = vec![image_read(62_216); 2];
    for s in [s, t, u, w] {
        let mut v100 = driver(s);
        v100.prepare(|| panic!("it already has the firmware")).unwrap();
        run_scan(&mut v100, &small_area(Resolution::P400, Bits::Eight)).unwrap();
    }
}

/// A calibration read that never came. It says so, and the scanner is left for the next one.
#[test]
fn a_read_that_never_comes_is_cancelled_and_does_not_leave_the_scanner_stuck() {
    let (mut s, seen) = Simulated::fresh();
    s.goes_silent = true;
    let mut v100 = driver(s);
    let area = small_area(Resolution::P400, Bits::Eight);
    assert_eq!(run_scan(&mut v100, &area).unwrap_err(), ScannerError::Timeout);
    assert_eq!(seen.lock().unwrap().commands.last(), Some(&[0x1e, 0x18]));
    run_scan(&mut v100, &area).unwrap();
}

#[test]
fn another_scanner_or_other_curves_are_refused() {
    let (mut s, seen) = Simulated::fresh();
    s.name = b"EPSON   GT-X900         1.00";
    let Err(ScannerError::Unsupported(what)) = run_scan(&mut driver(s), &holder_area()) else { panic!("it scans") };
    assert!(what.contains("GT-X900"), "{what}");
    assert!(!seen.lock().unwrap().commands.contains(&[0x1e, 0x01]), "nothing moves");

    let spoiled: [fn(&mut Curves); 3] = [|c| c.coarse[0].truncate(9), |c| c.fine[1].push(0), |c| c.fine[2][7] = 4096];
    for spoil in spoiled {
        let mut c = Curves::straight();
        spoil(&mut c);
        let (s, seen) = Simulated::fresh();
        let r = driver(s).scan(&holder_area(), &c, &mut |_| (), &AtomicBool::new(false));
        assert!(matches!(r, Err(ScannerError::Unsupported(_))));
        assert_eq!(seen.lock().unwrap().commands.len(), 0);
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    /// Unplugged at any moment: the usual error, and not one transfer more.
    #[test]
    fn unplugged_it_says_so_and_does_not_insist(
        n in 0usize..620,
        r in prop::sample::select(vec![Resolution::P400, Resolution::C400]),
    ) {
        let (mut s, _) = Simulated::fresh();
        s.fails_at = Some(n);
        let mut v100 = driver(s);
        let r = run_scan(&mut v100, &small_area(r, Bits::Eight));
        let made = v100.into_inner().transfers;
        match r {
            Err(ScannerError::Disconnected) => prop_assert_eq!(made, n + 1),
            Ok(_) => prop_assert!(made <= n),
            Err(e) => prop_assert!(false, "{:?}", e),
        }
    }
}
