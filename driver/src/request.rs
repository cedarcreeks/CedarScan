//! What the user asks for, in ppi and millimetres, and what it takes to give it: which area is read and at which of the
//! scanner's resolutions, and the image that was read brought to the ppi asked for.
//!
//! Epson's driver does the same: for 300 it reads at 400, for 600 at 800 and for 2400 it reads 3200 across, and it reduces by
//! interpolating between neighbours. Here the weight of each neighbour is that of the interpolation, averaged over how much
//! larger the pixel asked for is: when reducing a lot it is the average of the area, and there is no moiré. At one of the
//! scanner's own resolutions nothing is touched.

use std::collections::VecDeque;

use crate::area::{Area, Bits, Resolution, Source};
use crate::image::Image;
use crate::{Result, ScannerError};

const COLORS: usize = 3;
const MM: f64 = 25.4;
const MIN_PPI: u32 = 50;
/// What is forgiven when comparing millimetres with the edge.
const SLACK_MM: f64 = 1e-6;

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Request {
    pub source: Source,
    pub ppi: u32,
    pub bits: Bits,
    /// From the corner of the glass or of the film window: x, y, width and height.
    pub area_mm: (f64, f64, f64, f64),
}

/// The width or the length of a request: the pixels that are read and the ones that are delivered.
#[derive(Debug, Clone, Copy)]
struct Axis {
    from: u32,
    read: u32,
    output: u32,
    /// Pixels read for each one asked for, and where the centre of the first falls. `None`, if the ones read are delivered.
    step: Option<(f64, f64)>,
}

impl Axis {
    /// `native`, the scanner's ppi: the ones it says and the exact ones. `even`, whether the area has to start at an even pixel or
    /// at an odd one.
    fn new(ppi: u32, native: (u32, f64), (from, extent): (f64, f64), limit: u32, even: Option<bool>) -> Self {
        let output = (extent / MM * f64::from(ppi)).round() as u32;
        let start = from / MM * native.1;
        let step = native.1 / f64::from(ppi);
        let center = start + step / 2.0 - 0.5;
        let (mut from, to) = if native.0 == ppi {
            let d = (start.round() as u32).min(limit.saturating_sub(output));
            (d, d + output)
        } else {
            let radius = 1.0 + averaging_width(step) / 2.0;
            let last = center + f64::from(output.max(1) - 1) * step;
            ((center - radius).floor().max(0.0) as u32, (last + radius).ceil() as u32 + 1)
        };
        if even.is_some_and(|even| from.is_multiple_of(2) != even) {
            from = from.checked_sub(1).unwrap_or(1);
        }
        let read = if native.0 == ppi { output.min(limit - from) } else { to.min(limit) - from };
        let step = (native.0 != ppi).then(|| (step, center - f64::from(from)));
        Axis { from, read, output, step }
    }

    /// Which pixels read make up pixel `n`, and with what weight. Those outside the edge count as the one at the edge.
    fn weights(&self, n: u32) -> Vec<(usize, f64)> {
        let last = i64::from(self.read) - 1;
        let Some((step, first)) = self.step else { return vec![(i64::from(n).min(last) as usize, 1.0)] };
        let (center, average) = (first + f64::from(n) * step, averaging_width(step));
        let radius = 1.0 + average / 2.0;
        let mut weights: Vec<(usize, f64)> = Vec::new();
        for k in (center - radius).ceil() as i64..=(center + radius).floor() as i64 {
            let d = center - k as f64;
            let weight = if average < 1e-9 {
                1.0 - d.abs()
            } else {
                (area_up_to(d + average / 2.0) - area_up_to(d - average / 2.0)) / average
            };
            let k = k.clamp(0, last) as usize;
            match weights.last_mut() {
                Some((same, p)) if *same == k => *p += weight,
                _ => weights.push((k, weight)),
            }
        }
        weights
    }
}

/// Over how many pixels read the interpolation is averaged: how much larger the ones asked for are.
fn averaging_width(step: f64) -> f64 {
    (step - 1.0).max(0.0)
}

/// The area of the triangle of the linear interpolation, from -1 to 1, up to `t`.
fn area_up_to(t: f64) -> f64 {
    match t.clamp(-1.0, 1.0) {
        t if t < 0.0 => (t + 1.0).powi(2) / 2.0,
        t => 1.0 - (1.0 - t).powi(2) / 2.0,
    }
}

impl Request {
    /// Pixels and lines of the image that is delivered.
    pub fn size(&self) -> (u32, u32) {
        let pixels = |mm: f64| (mm / MM * f64::from(self.ppi)).round() as u32;
        (pixels(self.area_mm.2), pixels(self.area_mm.3))
    }

    /// The scanner's smallest resolution that reaches the one asked for. Across, the sensor does not go beyond 3200.
    fn resolution(&self) -> Result<Resolution> {
        let own = match self.source {
            Source::Film => &Resolution::FOR_FILM[..],
            Source::Glass => &Resolution::FOR_GLASS,
        };
        let reaches = |r: &&Resolution| r.ppi().1 >= self.ppi && r.ppi().0 >= self.ppi.min(3200);
        own.iter()
            .find(reaches)
            .filter(|_| self.ppi >= MIN_PPI)
            .copied()
            .ok_or_else(|| ScannerError::Unsupported(format!("{} ppi", self.ppi)))
    }

    fn axes(&self) -> Result<(Resolution, Axis, Axis)> {
        let r = self.resolution()?;
        let (x, y, width, height) = self.area_mm;
        let limit = self.source.inches();
        let fits =
            |from: f64, extent: f64, limit: f64| from >= 0.0 && extent > 0.0 && from + extent <= limit * MM + SLACK_MM;
        let (pixels, lines) = self.size();
        if !fits(x, width, limit.0) || !fits(y, height, limit.1) || pixels == 0 || lines == 0 {
            return Err(ScannerError::Unsupported(format!("an area of {:?} mm at {} ppi", self.area_mm, self.ppi)));
        }
        let ((px, py), exact, most) = (r.ppi(), r.exact_ppi(), r.limit());
        let width = Axis::new(self.ppi, (px, exact.0), (x, width), most.0, r.starts_on_even());
        let height = Axis::new(self.ppi, (py, exact.1), (y, height), most.1, None);
        Ok((r, width, height))
    }

    /// What the scanner is asked for.
    pub fn area(&self) -> Result<Area> {
        let (r, width, height) = self.axes()?;
        Area::new(r, (width.from, height.from), (width.read, height.read), self.bits)
    }

    /// What was read of that area, with the pixels asked for.
    pub fn deliver(&self, scanned: Image) -> Result<Image> {
        let (r, width, height) = self.axes()?;
        let pixels = width.read as usize * height.read as usize * COLORS;
        if (scanned.width, scanned.height, scanned.source, scanned.bits)
            != (width.read, height.read, r.source(), self.bits)
            || scanned.data.len() != pixels
        {
            let what = format!(
                "an image of {}×{} where {}×{} was due",
                scanned.width, scanned.height, width.read, height.read
            );
            return Err(ScannerError::Protocol(what));
        }
        let same = |e: &Axis| e.step.is_none() && e.read == e.output;
        if same(&width) && same(&height) {
            return Ok(scanned);
        }

        let columns: Vec<Vec<(usize, f64)>> = (0..width.output).map(|n| width.weights(n)).collect();
        let per_line = width.read as usize * COLORS;
        let across_line = |y: usize| -> Vec<f64> {
            let line = &scanned.data[y * per_line..][..per_line];
            let color = |weights: &[(usize, f64)], c: usize| -> f64 {
                weights.iter().map(|&(x, p)| p * f64::from(line[x * COLORS + c])).sum()
            };
            columns.iter().flat_map(|weights| (0..COLORS).map(move |c| color(weights, c))).collect()
        };
        // Only the lines still needed are kept: a whole strip at 6400 has 60,000.
        let mut ready_lines: VecDeque<(usize, Vec<f64>)> = VecDeque::new();
        let mut data = Vec::with_capacity(width.output as usize * height.output as usize * COLORS);
        let mut sum = vec![0.0; width.output as usize * COLORS];
        for n in 0..height.output {
            let weights = height.weights(n);
            while ready_lines.front().is_some_and(|(y, _)| *y < weights[0].0) {
                ready_lines.pop_front();
            }
            sum.fill(0.0);
            for &(y, p) in &weights {
                if ready_lines.back().is_none_or(|(last, _)| *last < y) {
                    ready_lines.push_back((y, across_line(y)));
                }
                let line = &ready_lines[y - ready_lines[0].0].1;
                sum.iter_mut().zip(line).for_each(|(s, v)| *s += p * v);
            }
            data.extend(sum.iter().map(|&s| s.round() as u16));
        }
        Ok(Image { width: width.output, height: height.output, data, ..scanned })
    }
}
