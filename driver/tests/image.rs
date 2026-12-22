//! From the reads to the image. That it is the one Epson's driver delivers, pixel by pixel, is checked against captures of it, which are
//! not public.

use cedar_v100::ScannerError;
use cedar_v100::image::{STATUS, Image, Lines};
use cedar_v100::area::{Bits, Source, Resolution, Area};
use proptest::prelude::*;

/// The value the scanner sends for a line, a pixel and a colour: it tells the place of the original it comes from.
fn value(base: usize, x: usize, c: usize) -> u16 {
    (base * 37 + x * 5 + c) as u16
}

/// What the scanner would send if the original were `value`: each colour lags, and so do the sensor's even pixels, which in the image are
/// the odd columns if the area starts at an odd pixel (film) and the even ones if it starts at an even one (glass).
fn emit(z: Area) -> Vec<Vec<u8>> {
    let (colors, stagger) = z.resolution().separation();
    let first_even = usize::from(z.resolution().source() == Source::Glass);
    let mut reads = Vec::new();
    let mut line = 0usize;
    while line < z.lines_read() as usize {
        let n = z.lines_per_read().min(z.lines_read() - line as u32) as usize;
        let mut b = Vec::new();
        for l in line..line + n {
            for x in 0..z.pixels_read() as usize {
                for c in 0..3 {
                    let base = (l + 10_000) - c * colors as usize - ((x + first_even) % 2) * stagger as usize;
                    let v = value(base, x, c);
                    match z.bits() {
                        Bits::Eight => b.push(v as u8),
                        Bits::Sixteen => b.extend(v.to_le_bytes()),
                    }
                }
            }
        }
        let size = (b.len() as u32).to_le_bytes();
        b.extend([2, size[0], size[1], size[2], size[3], 0, 0x80, 0]);
        reads.push(b);
        line += n;
    }
    reads
}

proptest! {
    /// In any area, each pixel of the image has the three colours of the same place of the original.
    #[test]
    fn the_three_colours_come_from_the_same_place(
        r in prop::sample::select([&Resolution::FOR_FILM[..], &Resolution::FOR_GLASS].concat()),
        width in 1u32..100,
        height in 1u32..60,
        eight in any::<bool>(),
    ) {
        let bits = if eight { Bits::Eight } else { Bits::Sixteen };
        let z = Area::new(r, (3 + r.source() as u32 % 2, 5), (width, height), bits).unwrap();
        let mut l = Lines::new(z);
        for b in emit(z) {
            prop_assert_eq!(l.next_read(), b.len());
            l.take_in(&b).unwrap();
        }
        prop_assert_eq!(l.next_read(), 0);
        let i = l.image().unwrap();
        prop_assert_eq!((i.width, i.height, i.data.len()), (width, height, (width * height * 3) as usize));
        prop_assert_eq!(i.source, r.source());
        for (n, &v) in i.data.iter().enumerate() {
            let (y, x, c) = (n / 3 / width as usize, n / 3 % width as usize, n % 3);
            let right = value(y + 10_000, x, c);
            prop_assert_eq!(v, if eight { right & 0xff } else { right }, "({}, {}) color {}", x, y, c);
        }
    }
}

#[test]
fn an_incomplete_read_or_one_with_another_status_is_an_error() {
    let z = Area::new(Resolution::P1200, (0, 0), (64, 100), Bits::Sixteen).unwrap();
    let right = emit(z);
    assert!(right.len() > 1);
    let mut l = Lines::new(z);
    let mut short = right[0].clone();
    short.pop();
    let mut status = right[0].clone();
    *status.last_mut().unwrap() = 1;
    let mut size = right[0].clone();
    let i = size.len() - STATUS + 1;
    size[i] ^= 1;
    for wrong in [short, status, size, vec![2; 4]] {
        assert!(matches!(l.take_in(&wrong), Err(ScannerError::Protocol(_))));
    }
    assert_eq!(l.next_read(), right[0].len(), "a wrong read does not count");
    l.take_in(&right[0]).unwrap();
    let Err(ScannerError::Protocol(what)) = l.image() else { panic!("half an image is not an error") };
    assert!(what.contains("missing"), "{what}");
    let mut l = Lines::new(z);
    right.iter().for_each(|b| l.take_in(b).unwrap());
    assert!(l.take_in(&right[0]).is_err(), "one too many");
}

#[test]
fn epsons_colour_stays_in_range() {
    for source in [Source::Film, Source::Glass] {
        let try_it = |bits, data: [u16; 3]| {
            Image { width: 1, height: 1, bits, source, data: data.to_vec() }.with_epson_windows_color().data
        };
        assert_eq!(try_it(Bits::Sixteen, [65535; 3]), [65535, 65535, 65535]);
        assert_eq!(try_it(Bits::Sixteen, [0, 65535, 0]), [0, 65535, 0]);
        assert_eq!(try_it(Bits::Eight, [255, 0, 0]), [255, 0, 0]);
        assert_eq!(try_it(Bits::Eight, [100, 100, 100]), [100, 100, 100]);
    }
}

fn develop(source: Source, light: &[u16]) -> Vec<u16> {
    let width = light.len() as u32 / 3;
    Image { width, height: 1, bits: Bits::Sixteen, source, data: light.to_vec() }.like_epson_on_mac().unwrap().data
}

#[test]
fn the_mac_colour_keeps_black_and_order() {
    for source in [Source::Film, Source::Glass] {
        let out = develop(source, &[0, 0, 0, 65535, 65535, 65535]);
        assert_eq!(out[..3], [0; 3], "{source:?}");
        // With film green stays within 1 %: its gain is 0.989, and Epson's does not get there either (65,390 at most).
        let white = if source == Source::Glass { 65535 } else { 64_900 };
        assert!(out[3..].iter().all(|&v| v >= white), "{source:?}: {out:?}");
        let grays: Vec<u16> = (0..=u16::MAX).step_by(5).flat_map(|v| [v; 3]).collect();
        let out = develop(source, &grays);
        for c in 0..3 {
            let channel: Vec<u16> = out.iter().skip(c).step_by(3).copied().collect();
            // The matrix truncates: a grey may drop a count between two neighbours.
            assert!(channel.windows(2).all(|p| p[1].saturating_add(2) >= p[0]), "{source:?}, channel {c}");
        }
    }
    let eight = Image { width: 1, height: 1, bits: Bits::Eight, source: Source::Glass, data: vec![1, 2, 3] };
    assert!(
        matches!(eight.like_epson_on_mac(), Err(ScannerError::Unsupported(_))),
        "with 8-bit light there would be steps"
    );
}
