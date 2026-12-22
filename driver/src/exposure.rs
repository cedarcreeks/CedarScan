//! The V100's exposure with film: how long light is gathered and with what gain, so that the lamp's white gets close to the top
//! without clipping. Before each scan Epson's driver reads four 8-bit lines of the gap without film, corrects and repeats.
//! Worked out from the captures: the times come out the same in all of them; the gain, in all but one step of one.
//!
//! Three stages: with the three colours at the short exposure, green is measured and its own is made longer until it gets there;
//! then the three use that one, and the gain corrects what is missing; and it repeats until none changes.

use crate::area::WHITE_LINE_PERIODS;
use crate::{Result, ScannerError};

const COLORS: usize = 3;
const GREEN: usize = 1;
/// The lines of each read of the white.
pub const LINES: usize = 4;
/// Where the white should be, out of 255.
const TARGET: u32 = 230;
/// From here on green is done: Epson's driver went on with 221 and stopped with 224 (any of the three will do).
const GREEN_ENOUGH: u32 = 222;
/// Below this the gain is raised: Epson's driver raised it with 207 and left it with 216.
const TOO_DARK: u32 = 212;
/// Going up it aims lower than going down; there is only one case in the captures (from 30 to 33 with 207).
const TARGET_GOING_UP: u32 = 225;
/// The first exposure, the same in every mode.
const SHORT_EXPOSURE: u32 = 2561;
/// The gain grows as 1/(73 − g): the whole number that best reproduces what Epson's driver decides.
const CURVE: u32 = 73;
const MAX_GAIN: u32 = 63;
/// The captures end in six reads at most.
const MAX_READS: u32 = 12;

/// How the sensor reads, by the columns it joins. The pixels are those of the film window.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Sensor {
    /// 533 columns per inch, only on the glass: the exposure and its search are for film.
    Sixth,
    /// 1040 pixels: up to 300 ppi.
    Quarter,
    /// 2080 pixels: 600 and 1200 ppi.
    Half,
    /// 4160 pixels: from 2400 ppi.
    Full,
}

impl Sensor {
    pub fn pixels(self) -> usize {
        match self {
            Sensor::Sixth | Sensor::Quarter => 1040,
            Sensor::Half => 2080,
            Sensor::Full => 4160,
        }
    }

    /// The first columns of the sensor, where the electrical level is measured.
    pub fn edge(self) -> std::ops::Range<u32> {
        match self {
            Sensor::Sixth => 29..45,
            Sensor::Quarter => 34..50,
            Sensor::Half => 47..95,
            Sensor::Full => 74..170,
        }
    }

    /// The block's fixed time when only the edge is read.
    fn fixed_at_the_edge(self) -> u32 {
        match self {
            Sensor::Sixth | Sensor::Quarter => 220,
            Sensor::Half => 409,
            Sensor::Full => 789,
        }
    }

    /// How much longer than the exposure each line has to last.
    fn gap(self) -> u32 {
        match self {
            Sensor::Sixth | Sensor::Quarter => 2921,
            Sensor::Half => 3281,
            Sensor::Full => 4001,
        }
    }

    /// A fixed time of the block; what it is for is not known, only that it depends on the mode.
    fn fixed(self) -> u32 {
        match self {
            Sensor::Sixth | Sensor::Quarter => 3214,
            Sensor::Half => 4266,
            Sensor::Full => 6506,
        }
    }

    /// The steps in which a line's length can grow, given the motor steps it moves (the last byte of the resolution in `1e 41`):
    /// what leaves the motor's period whole in the image and also in the read of the white.
    fn unit(self, steps: u8) -> u32 {
        let (white, image) = (if self == Sensor::Full { 96 } else { WHITE_LINE_PERIODS }, 16 * u32::from(steps));
        (1..).map(|n| n * white).find(|u| u.is_multiple_of(image)).unwrap()
    }

    /// The gains Epson's driver starts with.
    fn gains(self, steps: u8) -> [u8; COLORS] {
        match self {
            Sensor::Sixth | Sensor::Quarter if steps > 6 => [39, 18, 30],
            Sensor::Sixth | Sensor::Quarter => [42, 20, 37],
            _ => [40, 19, 22],
        }
    }
}

/// The timing of a line: how long it lasts and what each colour waits before it gathers light.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Timing {
    pub line: u32,
    pub wait: [u32; COLORS],
}

impl Timing {
    /// The 26 bytes `1e 21` carries when reading the white.
    pub fn bytes(&self, sensor: Sensor) -> [u8; 26] {
        let mut b = [0u8; 26];
        let mut put = |i: usize, v: u32| b[i..i + 3].copy_from_slice(&v.to_le_bytes()[..3]);
        put(0, self.line);
        for (c, &e) in self.wait.iter().enumerate() {
            put(3 + 3 * c, e);
        }
        put(13, sensor.fixed());
        put(16, 2018);
        put(19, 2 * sensor.gap());
        put(22, 2 * self.wait.iter().max().unwrap() + 280);
        b[12] = 63;
        b[25] = 6;
        b
    }

    /// Those of the reads of the sensor's edge.
    pub fn bytes_at_the_edge(&self, sensor: Sensor) -> [u8; 26] {
        let mut b = self.bytes(sensor);
        b[13..16].copy_from_slice(&sensor.fixed_at_the_edge().to_le_bytes()[..3]);
        b[16..19].copy_from_slice(&[6, 0, 0]);
        b
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Stage {
    Green,
    Gains,
    Done,
}

#[derive(Debug, Clone)]
pub struct Exposure {
    sensor: Sensor,
    steps: u8,
    stage: Stage,
    /// Green's; in the last stage, the one that rules the three.
    exposure: u32,
    gains: [u8; COLORS],
    reads: u32,
}

impl Exposure {
    pub fn new(sensor: Sensor, steps: u8) -> Result<Self> {
        if sensor == Sensor::Sixth {
            return Err(ScannerError::Unsupported("exposure: on the glass the scanner decides it".into()));
        }
        if steps == 0 {
            return Err(ScannerError::Protocol("exposure: a line cannot move zero steps".into()));
        }
        let gains = sensor.gains(steps);
        Ok(Exposure { sensor, steps, stage: Stage::Green, exposure: SHORT_EXPOSURE, gains, reads: 0 })
    }

    pub fn finished(&self) -> bool {
        self.stage == Stage::Done
    }

    /// Whether it is still looking for how long is needed; after that only the gains are touched.
    pub fn needs_light(&self) -> bool {
        self.stage == Stage::Green
    }

    pub fn gains(&self) -> [u8; COLORS] {
        self.gains
    }

    /// The timing of the next read or, once finished, that of the scan.
    pub fn timing(&self) -> Timing {
        let (gap, unit) = (self.sensor.gap(), self.sensor.unit(self.steps));
        if self.stage == Stage::Green {
            let line = (self.exposure + gap).next_multiple_of(unit);
            let (short, green) = (line - SHORT_EXPOSURE, line - self.exposure);
            Timing { line, wait: [short, green, short] }
        } else {
            // Red and green, the whole line; blue starts when the gap ends.
            Timing { line: self.exposure.next_multiple_of(unit), wait: [0, 0, gap] }
        }
    }

    /// What was read with that timing and those gains: four 8-bit lines, interleaved RGB, without the status bytes at the end.
    pub fn measure(&mut self, reading: &[u8]) -> Result<()> {
        if self.finished() {
            return Err(ScannerError::Protocol("exposure: it had already ended".into()));
        }
        let white = white(reading, self.sensor.pixels())?;
        self.reads += 1;
        if self.reads > MAX_READS {
            return Err(ScannerError::Protocol(format!("exposure: it does not settle (white at {white:?} of 255)")));
        }
        match self.stage {
            Stage::Green => self.lengthen(white[GREEN]),
            _ => self.adjust(white),
        }
    }

    fn lengthen(&mut self, green: u32) -> Result<()> {
        if (GREEN_ENOUGH..=TARGET + 1).contains(&green) {
            self.stage = Stage::Gains;
            return Ok(());
        }
        let next_exposure = (self.exposure * TARGET).checked_div(green).unwrap_or(u32::MAX);
        // More than 16 times the longest one in the captures: there is no lamp, or something covers it.
        if next_exposure > 300_000 {
            return Err(ScannerError::Protocol(format!(
                "exposure: no light arrives from the lamp (green at {green} of 255)"
            )));
        }
        self.exposure = next_exposure;
        Ok(())
    }

    fn adjust(&mut self, white: [u32; COLORS]) -> Result<()> {
        let next_gains = std::array::from_fn(|c| gain(self.gains[c], white[c]));
        if next_gains == self.gains {
            if let Some(c) = white.iter().position(|b| !(TOO_DARK..=TARGET).contains(b)) {
                let color = ["red", "green", "blue"][c];
                let what = format!("exposure: {color} stays at {} of 255 and the gain has no more to give", white[c]);
                return Err(ScannerError::Protocol(what));
            }
            self.stage = Stage::Done;
        }
        self.gains = next_gains;
        Ok(())
    }
}

/// The white of each colour: the highest of each line, averaged over the four and truncated.
pub fn white(reading: &[u8], pixels: usize) -> Result<[u32; COLORS]> {
    let width = pixels * COLORS;
    if reading.len() != width * LINES {
        let what = format!("exposure: {} bytes are not {LINES} lines of {pixels} RGB pixels", reading.len());
        return Err(ScannerError::Protocol(what));
    }
    Ok(std::array::from_fn(|c| {
        let maxima = reading.chunks(width).map(|l| u32::from(l.iter().skip(c).step_by(COLORS).copied().max().unwrap()));
        maxima.sum::<u32>() / LINES as u32
    }))
}

/// The next gain, given the white that was measured.
fn gain(g: u8, white: u32) -> u8 {
    let target = match white {
        b if b > TARGET => TARGET,
        b if b < TOO_DARK => TARGET_GOING_UP,
        _ => return g,
    };
    let far = (CURVE - u32::from(g)) * white;
    CURVE.saturating_sub(far.div_ceil(target)).min(MAX_GAIN) as u8
}
