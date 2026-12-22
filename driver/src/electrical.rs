//! The V100's electrical level: how much each colour's signal is raised so that black does not fall below zero. Epson's driver
//! searches for it at the start, on the first columns of the sensor, outside the window: it sets three values (bytes 0, 2 and
//! 4 of `1e 31`), reads four lines and decides. Worked out from the 25 searches in the captures with film: their 140 steps
//! come out the same.
//!
//! It is a search bit by bit, each colour on its own: it starts at 0x80; if the average falls short it leaves the bit and
//! tries the next, if it goes over it takes the bit off and tries the next, and if it falls in the band it stays. It decides
//! again at every read: a colour that was right and drifts out of the band moves again, with the bits it has left. It ends
//! when the three are right in the same read.

use crate::{Result, ScannerError};

/// The good band for the average. The captures only bound it: short up to 911 and good from 1025; good up to 1517 and over
/// from 1547. Within that, the two round numbers in binary.
const BAND: std::ops::RangeInclusive<u32> = 0x400..=0x600;
const COLORS: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LevelSearch {
    values: [u8; COLORS],
    /// The bit being tried; 0 when there are none left.
    bit: u8,
}

impl Default for LevelSearch {
    fn default() -> Self {
        LevelSearch { values: [0x80; COLORS], bit: 0x80 }
    }
}

impl LevelSearch {
    /// The values to set before the next read or, once finished, the ones that stay.
    pub fn values(&self) -> [u8; COLORS] {
        self.values
    }

    /// Whether no more reads are needed: the three in the band, or the eight bits tried.
    pub fn finished(&self) -> bool {
        self.bit == 0
    }

    /// What was read with those values (16 bits, interleaved RGB, without the 8 status bytes at the end).
    pub fn measure(&mut self, reading: &[u16]) -> Result<()> {
        if self.finished() {
            return Err(ScannerError::Protocol("electrical level: the search had already ended".into()));
        }
        if reading.is_empty() || !reading.len().is_multiple_of(COLORS) {
            return Err(ScannerError::Protocol(format!("electrical level: {} values are not RGB", reading.len())));
        }
        let mut sums = [0u32; COLORS];
        for (i, &v) in reading.iter().enumerate() {
            sums[i % COLORS] += u32::from(v);
        }
        self.decide(sums, (reading.len() / COLORS) as u32);
        Ok(())
    }

    /// The step, with the sum of each colour and how many values it has.
    fn decide(&mut self, sums: [u32; COLORS], n: u32) {
        let next_bit = self.bit >> 1;
        let mut all_good = true;
        for color in 0..COLORS {
            let (short, over) = (sums[color] < BAND.start() * n, sums[color] > BAND.end() * n);
            if !short && !over {
                continue;
            }
            all_good = false;
            if next_bit == 0 {
                continue; // with no more bits to try, the value stays, also if it goes over
            }
            if over {
                self.values[color] &= !self.bit;
            }
            self.values[color] |= next_bit;
        }
        self.bit = if all_good { 0 } else { next_bit };
    }
}
