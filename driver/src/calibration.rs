//! The V100's calibration table, which the computer works out and sends in `1e 84`. Found by comparing what Epson's driver
//! reads with what it sends in 27 captures (100–6400 ppi, film and glass): the same byte by byte in every column, but for the
//! last one of two of them, a mistake of Epson's driver that is not copied.
//!
//! Each column and colour has two bytes, black and gain: how far that column is from a common level (those of `1e 42`), in
//! steps that are powers of two (the exponents, in byte 15 of `1e 41`).

use crate::{Result, ScannerError};

/// Lines of the read with the lamp on and no film.
pub const WHITE_LINES: usize = 16;
/// Lines of the read with the lamp off, with film and on the glass.
pub const BLACK_LINES: usize = 64;
pub const GLASS_BLACK_LINES: usize = 16;
/// The white of a column is the highest average of these groups of consecutive lines: a speck of dust does not darken it.
const GROUP: usize = 4;
const COLORS: usize = 3;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Calibration {
    /// The nine u16 of `1e 42`: the white of R, G and B, and the black of each colour in even and odd columns.
    pub levels: [u16; 9],
    /// Per column, `[black, gain]` of R, G and B: six bytes, and zeros outside the window.
    pub table: Vec<u8>,
    /// Exponent of the gain's step: 5 is 32 by 32.
    pub gain_step: u8,
    /// Exponent of the black's step.
    pub black_step: u8,
}

impl Calibration {
    /// The two exponents as byte 15 of `1e 41` carries them.
    pub fn steps(&self) -> u8 {
        self.gain_step << 4 | self.black_step
    }
}

/// Works out the table from the two reads (16 bits, interleaved RGB). `useful` are the columns of the actual window: the width is
/// asked for 64 by 64, and what is over does not count and goes to zero. `two_levels`, with the sensor at 1/3200", where the even
/// and the odd columns come from two rows and each has its own black.
pub fn compute(white: &[u16], black: &[u16], columns: usize, useful: usize, two_levels: bool) -> Result<Calibration> {
    if useful == 0 || useful > columns {
        return Err(ScannerError::Protocol(format!("calibration: {useful} useful columns of {columns}")));
    }
    let line = columns * COLORS;
    let black_lines = if black.len() == GLASS_BLACK_LINES * line { GLASS_BLACK_LINES } else { BLACK_LINES };
    for (what, data, lines) in [("white", white, WHITE_LINES), ("black", black, black_lines)] {
        if data.len() != lines * line {
            return Err(ScannerError::Protocol(format!(
                "calibration: the {what} read has {} values and it should have {}",
                data.len(),
                lines * line
            )));
        }
    }
    // Sums instead of averages, so as not to round: the white over GROUP lines and the black over all of them.
    let sum = |data: &[u16], i: usize| data[i..].iter().step_by(line).map(|&v| u32::from(v)).sum::<u32>();
    let whites: Vec<u32> =
        (0..useful * COLORS).map(|i| white.chunks_exact(line * GROUP).map(|g| sum(g, i)).max().unwrap_or(0)).collect();
    let blacks: Vec<u32> = (0..useful * COLORS).map(|i| sum(black, i)).collect();

    let minimum = |v: &[u32], color: usize, lines: usize, side: Option<usize>| -> u16 {
        let own = v.iter().skip(color).step_by(COLORS).enumerate();
        let m = own.filter(|(c, _)| side.is_none_or(|l| c % 2 == l)).map(|(_, &s)| s).min();
        (m.unwrap_or(0) / lines as u32) as u16
    };
    let mut levels = [0u16; 9];
    for color in 0..COLORS {
        levels[color] = minimum(&whites, color, GROUP, None);
        for side in 0..2 {
            levels[COLORS + color * 2 + side] = minimum(&blacks, color, black_lines, two_levels.then_some(side));
        }
    }
    let above = |v: &[u32], lines: usize, level: &dyn Fn(usize, usize) -> u16| -> Vec<u32> {
        v.iter()
            .enumerate()
            .map(|(i, &s)| (s - u32::from(level(i / COLORS, i % COLORS)) * lines as u32) / lines as u32)
            .collect()
    };
    let gain = above(&whites, GROUP, &|_, color| levels[color]);
    let dark = above(&blacks, black_lines, &|c, color| levels[COLORS + color * 2 + c % 2]);
    let (gain_step, black_step) = (step(&gain), step(&dark));

    let mut table = vec![0u8; line * 2];
    let (pairs, _) = table.as_chunks_mut::<2>();
    for (i, pair) in pairs.iter_mut().take(useful * COLORS).enumerate() {
        pair[0] = (dark[i] >> black_step) as u8;
        pair[1] = (gain[i] >> gain_step) as u8;
    }
    Ok(Calibration { levels, table, gain_step, black_step })
}

/// The smallest exponent with which the largest fits in a byte.
fn step(v: &[u32]) -> u8 {
    let largest = v.iter().copied().max().unwrap_or(0);
    (0u8..).find(|&e| largest >> e <= 255).unwrap_or(0)
}
