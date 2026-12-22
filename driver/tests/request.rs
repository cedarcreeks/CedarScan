//! From what the user asks for, in ppi and millimetres, to what the scanner does, and back.

use cedar_v100::ScannerError;
use cedar_v100::area::{Area, Bits, Resolution, Source};
use cedar_v100::image::Image;
use cedar_v100::request::Request;
use proptest::prelude::*;

const MM: f64 = 25.4;

fn request(source: Source, ppi: u32, area_mm: (f64, f64, f64, f64)) -> Request {
    Request { source, ppi, bits: Bits::Sixteen, area_mm }
}

/// What the scanner would read in that area if the original were `light`, in inches from the corner.
fn read(z: &Area, light: impl Fn(f64, f64, usize) -> f64) -> Image {
    let (px, py) = z.resolution().exact_ppi();
    let ((x0, y0), (width, height)) = (z.origin(), z.size());
    let mut data = Vec::new();
    for y in 0..height {
        for x in 0..width {
            let (a, b) = ((f64::from(x0 + x) + 0.5) / px, (f64::from(y0 + y) + 0.5) / py);
            data.extend((0..3).map(|c| light(a, b, c).round() as u16));
        }
    }
    Image { width, height, bits: z.bits(), source: z.resolution().source(), data }
}

#[test]
fn chooses_the_scanners_smallest_resolution_that_is_enough() {
    let r = |f, ppi| request(f, ppi, (0.0, 0.0, 10.0, 10.0)).area().unwrap().resolution();
    // Those of Epson's driver in the captures: 300 from 400 and 600 from 800 with film, 150 from 200 and 100 from 133 on the glass.
    for (ppi, own) in [
        (100, Resolution::P100),
        (150, Resolution::P200),
        (300, Resolution::P400),
        (600, Resolution::P800),
        (1200, Resolution::P1200),
        (1600, Resolution::P2400),
        (2400, Resolution::P2400),
        (3200, Resolution::P3200),
        (4800, Resolution::P4800),
        (6400, Resolution::P6400),
    ] {
        assert_eq!(r(Source::Film, ppi), own, "{ppi}");
    }
    for (ppi, own) in [
        (100, Resolution::C133),
        (300, Resolution::C400),
        (600, Resolution::C600),
        (800, Resolution::C1200),
        (3200, Resolution::C3200),
    ] {
        assert_eq!(r(Source::Glass, ppi), own, "{ppi}");
    }
}

#[test]
fn at_one_of_the_scanners_resolutions_nothing_is_touched() {
    // Half a pixel off the grid: the closest pixel is read, without mixing neighbours.
    let p = request(Source::Glass, 600, (10.6 / 600.0 * MM, 20.4 / 600.0 * MM, 50.0 / 600.0 * MM, 40.0 / 600.0 * MM));
    let z = p.area().unwrap();
    assert_eq!((z.origin(), z.size()), ((11, 20), (50, 40)));
    let i = read(&z, |x, y, c| (x * 9e4 + y * 7e4) % 6e4 + c as f64);
    let data = i.data.clone();
    let out = p.deliver(i).unwrap();
    assert!(out.data == data && (out.width, out.height) == (50, 40));
}

#[test]
fn what_cannot_be_asked_for_is_said() {
    let bad = [
        request(Source::Glass, 4800, (0.0, 0.0, 10.0, 10.0)),
        request(Source::Film, 6401, (0.0, 0.0, 10.0, 10.0)),
        request(Source::Film, 49, (0.0, 0.0, 10.0, 10.0)),
        request(Source::Film, 600, (0.0, 0.0, 34.0, 10.0)),
        request(Source::Film, 600, (-0.1, 0.0, 10.0, 10.0)),
        request(Source::Film, 600, (0.0, 0.0, 0.0, 10.0)),
        request(Source::Film, 600, (0.0, f64::NAN, 10.0, 10.0)),
        request(Source::Glass, 600, (0.0, 0.0, 10.0, f64::INFINITY)),
    ];
    for p in bad {
        assert!(matches!(p.area(), Err(ScannerError::Unsupported(_))), "{p:?}");
    }
    // The whole glass at 2400 hung the scanner.
    let wide = request(Source::Glass, 2400, (0.0, 0.0, 215.9, 10.0));
    assert!(matches!(wide.area(), Err(ScannerError::TooWide(_))), "{wide:?}");
    assert!(request(Source::Glass, 600, (0.0, 0.0, 215.9, 297.18)).area().is_ok(), "the whole glass");
    assert!(request(Source::Film, 2400, (0.0, 0.0, 33.02, 244.0)).area().is_ok(), "the whole window");
}

#[test]
fn an_image_that_is_not_the_one_of_its_area_is_not_delivered() {
    let p = request(Source::Glass, 300, (10.0, 10.0, 10.0, 10.0));
    let mut i = read(&p.area().unwrap(), |_, _, _| 5.0);
    i.width -= 1;
    assert!(matches!(p.deliver(i), Err(ScannerError::Protocol(_))));
}

/// When reducing, a stripe one pixel wide is not spread over more than two, and a pattern as fine as the sensor comes out grey, without
/// waves.
#[test]
fn reducing_neither_blurs_nor_makes_moire() {
    let p = request(Source::Glass, 401, (20.0, 20.0, 10.0, 10.0));
    let z = p.area().unwrap();
    assert_eq!(z.resolution(), Resolution::C600);
    for stripe in 60..80 {
        let mut i = read(&z, |_, _, _| 0.0);
        for y in 0..i.height as usize {
            i.data[(y * i.width as usize + stripe) * 3] = 60_000;
        }
        let out = p.deliver(i).unwrap();
        let touches = out.data[..out.width as usize * 3].iter().step_by(3).filter(|&&v| v > 0).count();
        assert!((1..=2).contains(&touches), "stripe {stripe} touches {touches} pixels");
    }

    let p = request(Source::Glass, 50, (20.0, 20.0, 50.0, 50.0));
    let mut i = read(&p.area().unwrap(), |_, _, _| 0.0);
    let width = i.width as usize;
    for (n, v) in i.data.iter_mut().enumerate() {
        *v = if (n / 3 % width).is_multiple_of(2) { 60_000 } else { 0 };
    }
    let out = p.deliver(i).unwrap();
    for (n, &v) in out.data.iter().enumerate() {
        // Interpolated it is a triangle wave; averaged over the 5/3 of a pixel left over, a sixth at most remains. Without it, all.
        assert!((25_000..=35_000).contains(&v), "{v} at sample {n}: a pattern");
    }
}

/// The ppi along are the motor's steps: at 133, 18 per line, which is 133.33.
#[test]
fn the_exact_ppi_are_the_motors() {
    for r in [&Resolution::FOR_FILM[..], &Resolution::FOR_GLASS].concat() {
        let (lines, steps) = r.advance();
        let (x, y) = r.exact_ppi();
        assert!((y - 2400.0 * f64::from(lines) / f64::from(steps)).abs() < 1e-9, "{r:?} {y}");
        assert!((x - f64::from(r.ppi().0)).abs() < 0.5 && (r != Resolution::C133 || x == y), "{r:?} {x}");
    }
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(96))]

    /// Each pixel delivered is where it was asked for: with a slope as the original, it has the slope's value at its centre. And the size is
    /// the one asked for, the area fits in what was read and what is flat stays flat.
    #[test]
    fn each_pixel_is_in_its_place(
        glass in any::<bool>(),
        ppi in 50u32..=6400,
        (a, b) in (0.0f64..1.0, 0.0f64..1.0),
        (c, d) in (0.0f64..1.0, 0.0f64..1.0),
    ) {
        let (source, ppi, limit) = if glass {
            (Source::Glass, ppi.min(3200), (215.9, 297.18))
        } else {
            (Source::Film, ppi, (33.02, 244.28))
        };
        // From 20 to 90 pixels: enough to have an inside.
        let (w, h) = ((20.0 + 70.0 * c) / f64::from(ppi) * MM, (20.0 + 70.0 * d) / f64::from(ppi) * MM);
        let (w, h) = (w.min(limit.0 * 0.9), h.min(limit.1 * 0.9));
        let (x, y) = (a * (limit.0 - w), b * (limit.1 - h));
        let p = request(source, ppi, (x, y, w, h));
        let z = p.area().unwrap();
        let pixels = |mm: f64| (mm / MM * f64::from(ppi)).round() as u32;
        prop_assert_eq!(p.size(), (pixels(w), pixels(h)));

        // The slope, in pixels asked for from the corner of the area: up to 90 × 300 + 90 × 200, over 10,000.
        let at_ppi = |v: f64, from: f64| (v - from / MM) * f64::from(ppi);
        let slope = |u: f64, v: f64, c: usize| 10_000.0 + 300.0 * u + 200.0 * v + 1000.0 * c as f64;
        let i = p.deliver(read(&z, |u, v, c| slope(at_ppi(u, x), at_ppi(v, y), c).clamp(0.0, 65_535.0))).unwrap();
        prop_assert_eq!((i.width, i.height, i.data.len()), (pixels(w), pixels(h), (pixels(w) * pixels(h) * 3) as usize));
        // An axis at the scanner's resolution stays on its grid: half a pixel at most, and one and a half with the sensor's two rows.
        let (px, py) = z.resolution().ppi();
        let (ex, ey) = (if px == ppi { 1.51 } else { 0.02 }, if py == ppi { 0.51 } else { 0.02 });
        for v in 3..i.height as usize - 3 {
            for u in 3..i.width as usize - 3 {
                for c in 0..3 {
                    let got = f64::from(i.data[(v * i.width as usize + u) * 3 + c]);
                    let touches = slope(u as f64 + 0.5, v as f64 + 0.5, c);
                    prop_assert!((got - touches).abs() <= 300.0 * ex + 200.0 * ey, "({u}, {v}) {got} and {touches} was due, {:?}", z);
                }
            }
        }

        let flat = p.deliver(read(&z, |_, _, c| 65_535.0 - c as f64)).unwrap();
        prop_assert!(flat.data.iter().enumerate().all(|(n, &v)| v == 65_535 - (n % 3) as u16), "what is flat changes");
    }
}
