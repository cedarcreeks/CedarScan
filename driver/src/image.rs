//! From the V100's reads to the image. Each read brings some RGB lines and ends in eight status bytes; each colour comes from
//! another row of the sensor, so the green and the blue of a pixel arrive some lines after its red.
//!
//! Epson's driver also mixes the colours with a matrix in 1/32, one for film and another for the glass. With both things, its
//! image at 1200 ppi comes out the same pixel by pixel. At 3200 it smooths across and this driver does not: the image is the
//! sensor's.

use crate::area::{Area, Bits, Source};
use crate::{Result, ScannerError};

const COLORS: usize = 3;
/// The status bytes at the end of each read: `02`, how many bytes there were (u32) and `00 80 00`.
pub const STATUS: usize = 8;

/// What each output colour takes from the sensor's, in 1/32.
const FILM_MATRIX: [[i32; COLORS]; COLORS] = [[41, -8, -1], [-2, 36, -2], [-1, -11, 44]];
const GLASS_MATRIX: [[i32; COLORS]; COLORS] = [[35, -2, -1], [-3, 37, -2], [-2, -17, 51]];

/// Epson's driver for the Mac uses the same ones, but for the row of green with film.
const FILM_MATRIX_MAC: [[i32; COLORS]; COLORS] = [[41, -8, -1], [-1, 35, -2], [-1, -11, 44]];

/// The gamma of the files of Epson's driver for the Mac.
pub const GAMMA: f64 = 1.8;
/// How Epson corrects each channel before mixing them: an exponent on the light, from the tables of its driver for Windows.
const FILM_CORRECTION: [f64; COLORS] = [1.014, 0.991, 1.0035];
const GLASS_CORRECTION: [f64; COLORS] = [1.0245, 0.979, 1.0035];
/// The gain of each channel. That of the glass is the one in those tables; that of film was measured with the scanner against
/// Epson's driver for the Mac.
const GANANCIA_PELICULA: [f64; COLORS] = [1.002, 0.989, 0.999];
const GANANCIA_CRISTAL: [f64; COLORS] = [1.005; COLORS];
/// The weight of each channel in Epson's grey, in 1/128.
const GRAY_WEIGHTS: [u32; COLORS] = [25, 78, 25];
/// The light Epson's driver for the Mac takes off before the correction, out of 65,535: only with film and in grey, not in
/// colour.
const GRAY_BLACK_MAC: f64 = 57.0;

/// An interleaved RGB image; with 8 bits, the values go from 0 to 255.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Image {
    pub width: u32,
    pub height: u32,
    pub bits: Bits,
    pub source: Source,
    pub data: Vec<u16>,
}

/// The lines of a scan, as they arrive.
#[derive(Debug)]
pub struct Lines {
    area: Area,
    data: Vec<u16>,
    remaining: u32,
}

impl Lines {
    pub fn new(area: Area) -> Self {
        let remaining = area.lines_read();
        let data = Vec::with_capacity(remaining as usize * area.pixels_read() as usize * COLORS);
        Lines { area, data, remaining }
    }

    /// The bytes of the next read, with its status; 0 if they are all here.
    pub fn next_read(&self) -> usize {
        match self.remaining.min(self.area.lines_per_read()) {
            0 => 0,
            n => (n * self.area.bytes_per_line()) as usize + STATUS,
        }
    }

    /// How much has arrived, from 0 to 1.
    pub fn progress(&self) -> f32 {
        1.0 - self.remaining as f32 / self.area.lines_read() as f32
    }

    pub fn take_in(&mut self, reading: &[u8]) -> Result<()> {
        if self.remaining == 0 {
            return Err(ScannerError::Protocol("image: more lines than expected".into()));
        }
        if reading.len() != self.next_read() {
            let what = format!("image: a read of {} bytes, and {} were due", reading.len(), self.next_read());
            return Err(ScannerError::Protocol(what));
        }
        let data = without_status(reading)?;
        match self.area.bits() {
            Bits::Eight => self.data.extend(data.iter().copied().map(u16::from)),
            Bits::Sixteen => self.data.extend(data.as_chunks().0.iter().copied().map(u16::from_le_bytes)),
        }
        self.remaining -= (data.len() / self.area.bytes_per_line() as usize) as u32;
        Ok(())
    }

    /// The image, with the sensor's colours, each in its place.
    pub fn image(self) -> Result<Image> {
        if self.remaining > 0 {
            return Err(ScannerError::Protocol(format!("image: {} lines are missing", self.remaining)));
        }
        let (width, height) = self.area.size();
        let (colors, stagger) = self.area.resolution().separation();
        let data = place(
            &self.data,
            self.area.pixels_read() as usize,
            (width as usize, height as usize),
            (colors as usize, stagger as usize),
            usize::from(self.area.resolution().source() == Source::Glass),
        );
        Ok(Image { width, height, bits: self.area.bits(), source: self.area.resolution().source(), data })
    }
}

/// What was read without its status bytes, if they say it is whole.
pub fn without_status(reading: &[u8]) -> Result<&[u8]> {
    let Some((data, status)) = reading.split_last_chunk::<STATUS>() else {
        return Err(ScannerError::Protocol(format!(
            "a read of {} bytes does not even bring its status",
            reading.len()
        )));
    };
    let n = (data.len() as u32).to_le_bytes();
    if *status != [2, n[0], n[1], n[2], n[3], 0, 0x80, 0] {
        return Err(ScannerError::Protocol(format!("a read of {} bytes ends in {status:02x?}", data.len())));
    }
    Ok(data)
}

/// Puts each colour in its line, and the sensor's even pixels, which come from another row and lag behind. `first` is 1 if the
/// first column is an even pixel, as on the glass, and 0 if it is odd, as with film. The other way round, edges come out like a
/// saw.
pub fn place(
    lines: &[u16],
    pixels: usize,
    (width, height): (usize, usize),
    (colors, stagger): (usize, usize),
    first: usize,
) -> Vec<u16> {
    let mut out = Vec::with_capacity(width * height * COLORS);
    for y in 0..height {
        for x in 0..width {
            for c in 0..COLORS {
                let line = y + c * colors + ((x + first) % 2) * stagger;
                out.push(lines[(line * pixels + x) * COLORS + c]);
            }
        }
    }
    out
}

/// The curve `f`, from 0 to 1, for each 16-bit value.
fn table(f: impl Fn(f64) -> f64) -> Vec<u16> {
    let limit = f64::from(u16::MAX);
    (0..=u16::MAX).map(|v| (f(f64::from(v) / limit).min(1.0) * limit).round() as u16).collect()
}

impl Image {
    /// As Epson's driver for the Mac saves it: each channel's correction with gamma 1.8 and, on that, the matrix.
    pub fn like_epson_on_mac(self) -> Result<Self> {
        let matrix = match self.source {
            Source::Film => FILM_MATRIX_MAC,
            Source::Glass => GLASS_MATRIX,
        };
        Ok(self.corrected(0.0)?.mixed(matrix))
    }

    /// Its image in grey, which comes from the corrected channels and skips the matrix.
    pub fn like_epson_on_mac_in_gray(self) -> Result<Self> {
        // On the glass its grey is also darker than the formula, but how much it takes off is not known.
        let black = match self.source {
            Source::Film => GRAY_BLACK_MAC,
            Source::Glass => 0.0,
        };
        Ok(self.corrected(black / f64::from(u16::MAX))?.in_gray())
    }

    /// The three channels with Epson's grey.
    pub fn in_gray(mut self) -> Self {
        for p in self.data.as_chunks_mut::<COLORS>().0 {
            let sum: u32 = p.iter().zip(GRAY_WEIGHTS).map(|(&v, weight)| u32::from(v) * weight).sum();
            *p = [(sum >> 7) as u16; COLORS];
        }
        self
    }

    /// Each channel without its `black`, with its correction and gamma 1.8.
    fn corrected(mut self, black: f64) -> Result<Self> {
        if self.bits != Bits::Sixteen {
            return Err(ScannerError::Unsupported("developing an 8-bit image: scans are 16-bit".into()));
        }
        let (correction, gain) = match self.source {
            Source::Film => (FILM_CORRECTION, GANANCIA_PELICULA),
            Source::Glass => (GLASS_CORRECTION, GANANCIA_CRISTAL),
        };
        let curves: [_; COLORS] = std::array::from_fn(|c| {
            table(|light| (gain[c] * (light - black).max(0.0).powf(correction[c])).min(1.0).powf(1.0 / GAMMA))
        });
        for p in self.data.as_chunks_mut::<COLORS>().0 {
            for (v, curve) in p.iter_mut().zip(&curves) {
                *v = curve[usize::from(*v)];
            }
        }
        Ok(self)
    }

    /// The colour mix of Epson's driver for Windows.
    pub fn with_epson_windows_color(self) -> Self {
        let matrix = match self.source {
            Source::Film => FILM_MATRIX,
            Source::Glass => GLASS_MATRIX,
        };
        self.mixed(matrix)
    }

    fn mixed(mut self, matrix: [[i32; COLORS]; COLORS]) -> Self {
        let limit = match self.bits {
            Bits::Eight => i32::from(u8::MAX),
            Bits::Sixteen => i32::from(u16::MAX),
        };
        for p in self.data.as_chunks_mut::<COLORS>().0 {
            let s = p.map(i32::from);
            for (v, row) in p.iter_mut().zip(matrix) {
                let mix: i32 = row.iter().zip(s).map(|(m, s)| m * s).sum();
                *v = (mix >> 5).clamp(0, limit) as u16;
            }
        }
        self
    }
}
