//! The area that is scanned, on film or on the glass, and the blocks that ask for it: the sensor's window (`1e 41`), the
//! motor's move (`1e 01`) and the announcement at the start (`1e 57`). Worked out from the colour scans in the captures, 22 of
//! film and 6 of the glass; all their blocks come out the same.
//!
//! The motor counts steps of 1/2400 inch. The sensor reads each colour in a different row, 72 steps apart from the first to
//! the last, and with the full sensor the even pixels are 6 steps behind: that is why more lines are read than asked for.

use crate::exposure::Sensor;
use crate::{Result, ScannerError};

const COLORS: u32 = 3;
const STEPS_PER_INCH: u32 = 2400;
/// Steps between the red row and the blue one, and between the even and the odd pixels when both are used.
const ROWS: u32 = 72;
const STAGGER: u32 = 6;
/// From the motor's origin to the edge of the film window, and to that of the glass.
const FILM: u32 = 3190;
const GLASS: u32 = 924;
/// What a fast move (256 and 256) and a slow one (64 and 64) travel starting and stopping, not counted in its steps.
const FAST: u32 = 512;
const SLOW: u32 = 128;
/// The shortest fast move in the captures; the longest slow one is 732. In between, slowly.
const WORTH_GOING_FAST: u32 = 2748;
/// How far the motor goes before the first line.
const LEAD_IN: u32 = 108;
/// Reading the white, the motor moves two steps per line: the line lasts 32 times its period.
pub const WHITE_LINE_PERIODS: u32 = 32;

/// Below this period the motor has to start with a ramp: Epson's driver used one at 76 and none at 79.
const PERIOD_WITHOUT_RAMP: u32 = 78;
const RAMP: u16 = 63;
/// What fits in a read.
const BYTES_PER_READ: u32 = 65_536;
/// The columns of the largest correction table the scanner has taken. With 27,200 it stopped answering, and not even a USB
/// reset put it right: what happens in between is not known.
const TESTED_COLUMNS: u32 = 9600;
/// The film window: 1.3 inches wide and 3,847 lines of 1/400 long.
const FILM_400: (u32, u32) = (520, 3847);
/// The whole glass, also in 1/400.
const GLASS_400: (u32, u32) = (3400, 4680);

/// Where the light comes from; the number is the one that sets it (`1e a2`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    Glass = 1,
    Film = 2,
}

impl Source {
    fn in_400ths(self) -> (u32, u32) {
        match self {
            Source::Glass => GLASS_400,
            Source::Film => FILM_400,
        }
    }

    /// The size of its window.
    pub fn inches(self) -> (f64, f64) {
        let (x, y) = self.in_400ths();
        (f64::from(x) / 400.0, f64::from(y) / 400.0)
    }
}

/// The resolutions the scanner reads, per source; Epson's driver gets any other by resampling one of these.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Resolution {
    /// The preview: 100 across and 133 along.
    P100,
    P200,
    P400,
    P800,
    P1200,
    /// 3200 across.
    P2400,
    P3200,
    /// 3200 across: the extra ones are interpolated along.
    P4800,
    P6400,
    /// The preview of the glass.
    C133,
    C400,
    C600,
    C1200,
    /// 3200 across.
    C2400,
    C3200,
}

/// What changes with the resolution across.
struct Across {
    ppi: u32,
    sensor: Sensor,
    /// Sensor columns per pixel asked for, as a fraction.
    columns: (u32, u32),
    /// The first column of the window.
    origin: u32,
    /// The width is asked for in multiples of this.
    grain: u32,
    /// How the scanner joins columns: the digit of `1e 41` and the fraction of pixels it returns.
    joins: u8,
    pixels: (u32, u32),
}

impl Resolution {
    pub const FOR_FILM: [Resolution; 9] = {
        use Resolution::*;
        [P100, P200, P400, P800, P1200, P2400, P3200, P4800, P6400]
    };
    pub const FOR_GLASS: [Resolution; 6] = {
        use Resolution::*;
        [C133, C400, C600, C1200, C2400, C3200]
    };

    pub fn source(self) -> Source {
        if Self::FOR_GLASS.contains(&self) { Source::Glass } else { Source::Film }
    }

    fn width(self) -> Across {
        let (ppi, sensor, columns, origin, grain, joins, pixels) = match self {
            Resolution::P100 => (100, Sensor::Quarter, (8, 1), 2079, 128, 3, (1, 8)),
            Resolution::P200 => (200, Sensor::Quarter, (4, 1), 2079, 64, 2, (1, 4)),
            Resolution::P400 => (400, Sensor::Quarter, (2, 1), 2079, 32, 1, (1, 2)),
            Resolution::P800 => (800, Sensor::Half, (2, 1), 2109, 32, 1, (1, 2)),
            // Four by four for three pixels, the width goes in multiples of 512: with film every capture asks for 1,536 columns; on the
            // glass, for 2,560, 3,584 and 4,608.
            Resolution::P1200 => (1200, Sensor::Half, (4, 3), 2109, 512, 0xa, (3, 4)),
            Resolution::C133 => (133, Sensor::Sixth, (4, 1), 138, 64, 2, (1, 4)),
            Resolution::C400 => (400, Sensor::Sixth, (4, 3), 138, 512, 0xa, (3, 4)),
            Resolution::C600 => (600, Sensor::Quarter, (4, 3), 192, 512, 0xa, (3, 4)),
            Resolution::C1200 => (1200, Sensor::Half, (4, 3), 353, 512, 0xa, (3, 4)),
            Resolution::C2400 | Resolution::C3200 => (3200, Sensor::Full, (1, 1), 676, 32, 0, (1, 1)),
            _ => (3200, Sensor::Full, (1, 1), 2170, 32, 0, (1, 1)),
        };
        Across { ppi, sensor, columns, origin, grain, joins, pixels }
    }

    /// Pixels per inch across and along.
    pub fn ppi(self) -> (u32, u32) {
        let along = match self {
            Resolution::P100 => 133,
            Resolution::P2400 | Resolution::C2400 => 2400,
            Resolution::P4800 => 4800,
            Resolution::P6400 => 6400,
            _ => self.width().ppi,
        };
        (self.width().ppi, along)
    }

    /// The real ones: what Epson calls 133 is 18 motor steps per line, or 24 columns of 3200 per pixel.
    pub fn exact_ppi(self) -> (f64, f64) {
        let exact = |ppi| if ppi == 133 { 400.0 / 3.0 } else { f64::from(ppi) };
        let (x, y) = self.ppi();
        (exact(x), exact(y))
    }

    /// The pixels that fit in the window.
    pub fn limit(self) -> (u32, u32) {
        let (px, py) = self.ppi();
        let (x, y) = self.source().in_400ths();
        (x * px / 400, y * py / 400)
    }

    pub fn sensor(self) -> Sensor {
        self.width().sensor
    }

    /// The even and the odd columns come from two rows of the sensor. Every capture starts at an odd pixel with film and at an even
    /// one on the glass, and this driver does not send what it has not seen.
    pub fn starts_on_even(self) -> Option<bool> {
        (self.sensor() == Sensor::Full).then_some(self.source() == Source::Glass)
    }

    /// Motor steps per line, as an irreducible fraction (lines, steps): at 3200 it moves 3 steps every 4 lines.
    pub fn advance(self) -> (u8, u8) {
        match self {
            Resolution::P100 | Resolution::C133 => (1, 18),
            Resolution::P200 => (1, 12),
            Resolution::P400 | Resolution::C400 => (1, 6),
            Resolution::C600 => (1, 4),
            Resolution::P800 => (1, 3),
            Resolution::P1200 | Resolution::C1200 => (1, 2),
            Resolution::P2400 | Resolution::C2400 => (1, 1),
            Resolution::P3200 | Resolution::C3200 => (4, 3),
            Resolution::P4800 => (2, 1),
            Resolution::P6400 => (8, 3),
        }
    }

    /// Lines between a colour's row and the next one's, and between the even and the odd columns (0 if they go together).
    pub fn separation(self) -> (u32, u32) {
        let to_lines = |steps: u32| (steps * self.ppi().1 + STEPS_PER_INCH / 2) / STEPS_PER_INCH;
        let stagger = if self.sensor() == Sensor::Full { to_lines(STAGGER) } else { 0 };
        (to_lines(ROWS / 2), stagger)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bits {
    Eight,
    Sixteen,
}

impl Bits {
    pub fn bytes(self) -> u32 {
        match self {
            Bits::Eight => 1,
            Bits::Sixteen => 2,
        }
    }
}

/// The motor's periods at constant acceleration, from `initial`: the square of the speed rises by the same at every step,
/// 1 / `rate`.
fn accelerate(initial: f64, rate: f64, steps: u32, end: u16) -> Vec<u16> {
    let speed2 = |n: u32| 1.0 / (initial * initial) + f64::from(n) / rate;
    (0..steps).map(|n| (speed2(n).sqrt().recip() as u16).max(end)).collect()
}

/// The same, almost from a standstill: the first four steps are a little slower than that law.
fn from_rest(first_bytes: [u16; 4], initial: f64, rate: f64, steps: u32) -> Vec<u16> {
    let mut t = accelerate(initial, rate, steps, 0);
    t[..4].copy_from_slice(&first_bytes);
    t
}

/// A move of the motor.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Move {
    pub steps: u32,
    lead_in: u16,
    ramps: [u16; 2],
    speed: u16,
}

impl Move {
    /// From where the head parks to where the light is measured, through the gap of the film holder.
    pub const TO_THE_LIGHT: Move = Move { steps: 2020, lead_in: 0, ramps: [255; 2], speed: 16 };
    /// The short travel of the calibration reads.
    pub const CALIBRATE: Move = Move { steps: 36, lead_in: 4, ramps: [0; 2], speed: 24 };

    /// The periods it starts and stops with.
    pub fn table(&self) -> Vec<u16> {
        if self.ramps[0] == RAMP {
            accelerate(156.24, 451_825.0, 1024, 20)
        } else {
            from_rest([2500, 1932, 1634, 1442], 2473.75, 9_439_250.0, 256)
        }
    }

    pub fn with_ramp(&self) -> bool {
        self.ramps[0] != 0
    }

    pub fn bytes(&self) -> [u8; 12] {
        let mut b = [0u8; 12];
        b[..4].copy_from_slice(&self.steps.to_le_bytes());
        for (i, v) in [self.lead_in, self.ramps[0], self.ramps[1], self.speed].into_iter().enumerate() {
            b[4 + 2 * i..6 + 2 * i].copy_from_slice(&v.to_le_bytes());
        }
        b
    }
}

/// What is read with the window set.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Reading {
    /// Four lines of 512 columns, at the start; Epson's driver does nothing with them that can be seen on USB.
    First,
    /// Four lines of the first columns of the sensor, for the electrical level.
    Edge,
    /// Four 8-bit lines of the whole film window, for the exposure.
    Light,
    /// 16 lines with light for the calibration.
    White,
    /// 64 lines without light for the calibration; on the glass, 16.
    Black,
    /// The image, with the exponents of the calibration table (`Calibration`).
    Image { exponents: u8 },
}

/// An area of the film window or of the glass, in pixels and lines of its resolution.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Area {
    resolution: Resolution,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    bits: Bits,
}

impl Area {
    pub fn new(resolution: Resolution, (x, y): (u32, u32), (width, height): (u32, u32), bits: Bits) -> Result<Self> {
        let (px, py) = resolution.ppi();
        let fits = |from: u32, extent: u32, limit: u32, ppi: u32| {
            extent > 0 && (u64::from(from) + u64::from(extent)) * 400 <= u64::from(limit) * u64::from(ppi)
        };
        let limit = resolution.source().in_400ths();
        if !fits(x, width, limit.0, px) || !fits(y, height, limit.1, py) {
            let whose = match resolution.source() {
                Source::Glass => "the glass",
                Source::Film => "the film window",
            };
            let what = format!("the area {width}×{height} at ({x}, {y}), at {px}×{py} ppi, goes out of {whose}");
            return Err(ScannerError::Unsupported(what));
        }
        if resolution.starts_on_even().is_some_and(|even| x.is_multiple_of(2) != even) {
            let parity = if resolution.starts_on_even() == Some(true) { "even" } else { "odd" };
            return Err(ScannerError::Unsupported(format!(
                "at {px} ppi the area has to start at an {parity} pixel, not at {x}"
            )));
        }
        let area = Area { resolution, x, y, width, height, bits };
        let columns = area.columns().len() as u32;
        if columns > TESTED_COLUMNS {
            return Err(ScannerError::Unsupported(format!(
                "at {px} ppi an area of {width} pixels is {columns} columns, and no more than {TESTED_COLUMNS} have been tested"
            )));
        }
        Ok(area)
    }

    pub fn resolution(&self) -> Resolution {
        self.resolution
    }

    pub fn bits(&self) -> Bits {
        self.bits
    }

    /// The first pixel and the first line.
    pub fn origin(&self) -> (u32, u32) {
        (self.x, self.y)
    }

    /// Pixels and lines of the image that is asked for.
    pub fn size(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    /// The sensor columns of so many pixels. When they go four by four for three pixels and there is one over, Epson's driver
    /// counts one more group: that is how the start and the width of every capture come out.
    fn in_columns(&self, pixels: u32) -> u32 {
        let (n, d) = self.resolution.width().columns;
        pixels * n / d + if pixels.is_multiple_of(d) { 0 } else { n }
    }

    /// The sensor columns.
    pub fn columns(&self) -> std::ops::Range<u32> {
        let a = self.resolution.width();
        let from = a.origin + self.in_columns(self.x);
        from..from + self.in_columns(self.width).next_multiple_of(a.grain)
    }

    /// The sensor columns that end up in the image; the others are there to round the width, and are not calibrated.
    pub fn useful_columns(&self) -> u32 {
        self.in_columns(self.width)
    }

    /// The pixels the scanner returns in each line: the ones asked for and those that round the width.
    pub fn pixels_read(&self) -> u32 {
        let (n, d) = self.resolution.width().pixels;
        self.columns().len() as u32 * n / d
    }

    /// The lines to read to have the three colours of all the ones asked for.
    pub fn lines_read(&self) -> u32 {
        let (colors, stagger) = self.resolution.separation();
        (self.height + 2 * colors + stagger).next_multiple_of(u32::from(self.resolution.advance().0))
    }

    fn sensor(&self) -> Sensor {
        self.resolution.sensor()
    }

    /// The table of periods the motor starts with when its own is short: from 156 to the one it needs, at constant acceleration.
    /// It is within one count of the one Epson's driver sends, at 15 of the 1,024 steps at most.
    pub fn startup(&self, line: u32) -> Option<Vec<u16>> {
        if self.resolution == Resolution::C133 {
            // The only one that goes in whole steps, always at the same speed: two starts, the second with twice the acceleration.
            let mut t = from_rest([2500, 1932, 1634, 1442], 2473.75, 9_439_250.0, 256);
            t[255] = 192;
            t.extend(from_rest([2500, 1615, 1292, 1108], 2382.0, 4_693_500.0, 128));
            t[383] = 192;
            return Some(t);
        }
        let end = f64::from(self.period(line));
        let speed2 = |period: f64| 1.0 / (period * period);
        let (from, to) = (speed2(156.25), speed2(end));
        let step = |n: u32| (from + (to - from) * f64::from(n) / 1023.0).sqrt().recip() as u16;
        (self.ramp(line) > 0).then(|| (0..1024).map(|n| step(n).max(end as u16)).collect())
    }

    /// The lines of each read of the image.
    pub fn lines_per_read(&self) -> u32 {
        BYTES_PER_READ / self.bytes_per_line()
    }

    pub fn bytes_per_line(&self) -> u32 {
        self.pixels_read() * COLORS * self.bits.bytes()
    }

    /// The period of the motor's step (`1e 84`, destination `04`), given how long a line lasts.
    pub fn period(&self, line: u32) -> u32 {
        let (lines, steps) = self.resolution.advance();
        line * u32::from(lines) / (16 * u32::from(steps))
    }

    /// Whether the motor's period comes out whole, for the white and for the image. With a truncated one the motor and the line do
    /// not keep in step, and the scanner waits for ever, delivering nothing, until it is switched off: that is not sent.
    pub fn in_step(&self, line: u32) -> Result<()> {
        let (lines, steps) = self.resolution.advance();
        if line.is_multiple_of(WHITE_LINE_PERIODS) && (line * u32::from(lines)).is_multiple_of(16 * u32::from(steps)) {
            return Ok(());
        }
        Err(ScannerError::Protocol(format!(
            "a line of {line} does not give the motor a whole period at {:?}",
            self.resolution
        )))
    }

    fn ramp(&self, line: u32) -> u16 {
        match self.resolution {
            Resolution::C133 => 255,
            _ if self.period(line) < PERIOD_WITHOUT_RAMP => RAMP,
            _ => 0,
        }
    }

    /// From where the head parks to the start of the area.
    pub fn to_the_area(&self, line: u32) -> Move {
        let y = self.y * STEPS_PER_INCH / self.resolution.ppi().1;
        let startup = match self.ramp(line) {
            0 => 0,
            r => u32::from(r) + 1,
        };
        let distance = match self.resolution.source() {
            Source::Glass => GLASS + y - startup,
            Source::Film => FILM + y - startup,
        };
        if distance < WORTH_GOING_FAST + FAST && self.resolution.source() == Source::Glass {
            return Move { steps: distance - SLOW, lead_in: 0, ramps: [RAMP; 2], speed: 24 };
        }
        Move { steps: distance - FAST, ..Move::TO_THE_LIGHT }
    }

    /// The travel of the image.
    pub fn sweep(&self, line: u32) -> Move {
        let (lines, steps) = self.resolution.advance();
        let travel = self.lines_read() * u32::from(steps) / u32::from(lines);
        let (ramps, speed) = match self.resolution {
            Resolution::C133 => ([255, 127], 0),
            _ => ([self.ramp(line); 2], 8),
        };
        Move { steps: LEAD_IN + travel, lead_in: LEAD_IN as u16, ramps, speed }
    }

    /// The 42 bytes of `1e 57`.
    pub fn announcement(&self) -> [u8; 42] {
        let (px, py) = self.resolution.ppi();
        let bits = match self.bits {
            Bits::Eight => 0x0813,
            Bits::Sixteen => 0x1013,
        };
        // Lines per delivery in 256 KB; with film, 32 at most.
        let per_delivery = 4 * BYTES_PER_READ / (self.width * COLORS * self.bits.bytes());
        let (format, per_delivery) = match self.resolution.source() {
            Source::Glass => (bits, per_delivery.min(255)),
            Source::Film => (0x1_0000 | bits, per_delivery.min(32)),
        };
        let mut b = [0u8; 42];
        for (i, v) in
            [px, py, self.x, self.y, self.width, self.height, format, 0x300 | per_delivery].into_iter().enumerate()
        {
            b[4 * i..4 * i + 4].copy_from_slice(&v.to_le_bytes());
        }
        b
    }

    /// The 22 bytes of `1e 41`.
    pub fn window(&self, what: Reading) -> [u8; 22] {
        let columns = match what {
            Reading::First => 3376..3888,
            Reading::Edge => self.sensor().edge(),
            Reading::Light => self.columns().start..self.columns().start + self.sensor().pixels() as u32,
            _ => self.columns(),
        };
        let (a, p) = self.resolution.advance();
        let joins = self.resolution.width().joins << 4;
        let (lines, per_read, format, advance, tail) = match what {
            Reading::First => (4, 4, 0, (1, 3), [0, 0, 0, 0, 0, 0x80, 0]),
            Reading::Edge => (4, 4, 0, (a, p), [0, 0, 0, 0, 0, 0x80, 0]),
            Reading::Light => (4, 4, 1, (a, p), [0, 0, 0, 0, 0, 0x80, 0]),
            Reading::White => (16, 16, 0, (1, 2), [0x40, 0, 0, 0, 0, 0x80, 0x80]),
            Reading::Black => {
                let n = if self.resolution.source() == Source::Glass { 16 } else { 64 };
                (n, n, 0, (a, p), [0, 0, 0, 0, 0, 0x80, 0])
            }
            Reading::Image { exponents } => {
                let format = joins | u8::from(self.bits == Bits::Eight);
                let tail = [0x80, 0x80, 0, 0, exponents, 0, 0xa0];
                (self.lines_read(), self.lines_per_read(), format, (a, p), tail)
            }
        };
        let mut b = [0u8; 22];
        b[..2].copy_from_slice(&(columns.start as u16).to_le_bytes());
        b[2..4].copy_from_slice(&(columns.end as u16).to_le_bytes());
        b[4..8].copy_from_slice(&lines.to_le_bytes());
        b[8..11].copy_from_slice(&[format, advance.0, advance.1]);
        b[11..18].copy_from_slice(&tail);
        b[18..].copy_from_slice(&per_read.to_le_bytes());
        b
    }
}
