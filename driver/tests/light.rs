//! The light: the electrical level, the exposure and the correction of each column, on made-up readings. That they take the same steps
//! and give the same tables as Epson's driver is checked against 25 recordings of it, which are not public.

use cedar_v100::ScannerError;
use cedar_v100::calibration::{BLACK_LINES, Calibration, WHITE_LINES, compute};
use cedar_v100::electrical::LevelSearch;
use cedar_v100::exposure::{Exposure, LINES, Sensor};
use proptest::prelude::*;

/// A reading with those maxima by colour and line, each at another pixel, and the rest darker.
fn lines(sensor: Sensor, maxima: [[u8; LINES]; 3]) -> Vec<u8> {
    let width = sensor.pixels() * 3;
    let mut v = vec![0u8; width * LINES];
    for (c, lines) in maxima.iter().enumerate() {
        for (l, &m) in lines.iter().enumerate() {
            for p in 0..sensor.pixels() {
                v[l * width + p * 3 + c] = m - m / 8;
            }
            v[l * width + (100 * (c + 1) + 37 * l) * 3 + c] = m;
        }
    }
    v
}

/// A reading of `n` values by colour with those sums.
fn level(sums: [u32; 3], n: u32) -> Vec<u16> {
    let mut v = vec![0u16; (n * 3) as usize];
    for (color, &s) in sums.iter().enumerate() {
        for i in 0..n {
            v[(i * 3) as usize + color] = (s / n + u32::from(i < s % n)) as u16;
        }
    }
    v
}

#[test]
fn without_light_or_with_half_a_reading_it_is_an_error_that_says_so() {
    let mut e = Exposure::new(Sensor::Half, 2).unwrap();
    let before = e.timing();
    for wrong in [vec![], vec![0u8; 2080 * 3 * LINES - 1], vec![0u8; 1040 * 3 * LINES]] {
        assert!(matches!(e.measure(&wrong), Err(ScannerError::Protocol(_))));
    }
    assert_eq!(e.timing(), before, "an error moves nothing");
    let Err(ScannerError::Protocol(what)) = e.measure(&vec![0u8; 2080 * 3 * LINES]) else {
        panic!("in the dark it does not fail")
    };
    assert!(what.contains("no light arrives"), "{what}");
    assert!(Exposure::new(Sensor::Half, 0).is_err());
}

/// A white that cannot be corrected is said, rather than scanning burnt out or going round for ever.
#[test]
fn a_white_that_cannot_be_corrected_is_an_error() {
    let fails = |before: &[u8], red: u8, green: u8| {
        let mut e = Exposure::new(Sensor::Half, 2).unwrap();
        for &v in before {
            e.measure(&lines(Sensor::Half, [[v; LINES]; 3])).unwrap();
        }
        let maxima = [[red; LINES], [green; LINES], [228; LINES]];
        let r = (0..40).find_map(|_| e.measure(&lines(Sensor::Half, maxima)).err());
        assert!(!e.finished());
        match r {
            Some(ScannerError::Protocol(what)) => what,
            other => panic!("red at {red} and green at {green}: {other:?}"),
        }
    };
    for red in [255, 150] {
        let what = fails(&[230], red, 228);
        assert!(what.contains(&format!("red stays at {red}")), "{what}");
    }
    let what = fails(&[], 228, 240);
    assert!(what.contains("does not settle"), "{what}");
}

#[test]
fn a_level_reading_that_is_not_rgb_or_comes_after_the_end_is_an_error() {
    let mut b = LevelSearch::default();
    for wrong in [vec![], vec![1u16; 4]] {
        assert!(matches!(b.measure(&wrong), Err(ScannerError::Protocol(_))));
    }
    assert_eq!(b, LevelSearch::default(), "an error does not move the search");
    b.measure(&level([1200 * 64; 3], 64)).unwrap();
    assert!(b.finished());
    assert!(matches!(b.measure(&level([1200 * 64; 3], 64)), Err(ScannerError::Protocol(_))));
}

/// Right at the edge: 255 fits with step 1; 256 does not, and with step 1 it would wrap to 0 in the byte.
#[test]
fn the_step_changes_right_after_255() {
    for (above, step, byte) in [(255u16, 0u8, 255u8), (256, 1, 128)] {
        let line = [1000, 1000, 1000, 1000 + above, 1000, 1000];
        let r = compute(&line.repeat(WHITE_LINES), &line.repeat(BLACK_LINES), 2, 2, false).unwrap();
        assert_eq!((r.gain_step, r.black_step), (step, step), "{above} above the level");
        assert_eq!(r.table[6..8], [byte, byte], "{above} above the level");
    }
}

#[test]
fn readings_that_do_not_add_up_are_said() {
    let (white, black) = (vec![9000u16; WHITE_LINES * 6], vec![100u16; BLACK_LINES * 6]);
    assert!(compute(&white, &black, 2, 2, false).is_ok());
    assert!(matches!(compute(&white[1..], &black, 2, 2, false), Err(ScannerError::Protocol(_))));
    for useful in [0, 3] {
        assert!(compute(&white, &black, 2, useful, false).is_err());
    }
}

fn reading(lines: usize, columns: usize) -> impl Strategy<Value = Vec<u16>> {
    prop::collection::vec(0..=u16::MAX, lines * columns * 3)
}

proptest! {
    /// With a sensor that answers in proportion to the exposure, and the gain curve as measured, it always ends and leaves the three
    /// whites close to the target without burning any.
    #[test]
    fn it_leaves_the_three_whites_in_place(
        light in 0.4f64..2.0,
        red in 0.85f64..1.15,
        blue in 0.95f64..1.3,
        sensor in prop::sample::select(vec![Sensor::Quarter, Sensor::Half, Sensor::Full]),
        steps in 1u8..=18,
    ) {
        let mut e = Exposure::new(sensor, steps).unwrap();
        let start = e.gains();
        let white = |e: &Exposure| -> [u8; 3] {
            let t = e.timing();
            std::array::from_fn(|c| {
                let exposed = f64::from(t.line - t.wait[c]) / 18000.0;
                let g = f64::from(73 - start[c]) / f64::from(73 - e.gains()[c]);
                (230.0 * light * [red, 1.0, blue][c] * exposed * g).min(255.0) as u8
            })
        };
        while !e.finished() {
            let b = white(&e);
            e.measure(&lines(sensor, b.map(|x| [x; LINES]))).unwrap();
        }
        for b in white(&e) {
            prop_assert!((212..=231).contains(&b), "{b} with {e:?}");
        }
        // Motor and line in step: when reading the white (two steps per line) and in the image. Otherwise the scanner delivers no line and
        // waits for ever.
        let line = e.timing().line;
        prop_assert_eq!((line % 32, line % (16 * u32::from(steps))), (0, 0), "{} with {} steps", line, steps);
    }

    /// With a sensor that answers in a straight line, like the one in the recordings (~125 levels per unit), it ends in eight readings at
    /// most and leaves each colour in the band.
    #[test]
    fn it_leaves_the_three_levels_in_the_band(zero in prop::array::uniform3(10.0f64..200.0), k in prop::array::uniform3(80.0f64..240.0)) {
        let mut b = LevelSearch::default();
        let average = |b: &LevelSearch| std::array::from_fn::<f64, 3, _>(|c| ((f64::from(b.values()[c]) - zero[c]) * k[c]).clamp(0.0, 65535.0));
        let mut reads = 0;
        while !b.finished() {
            let m = average(&b);
            b.measure(&level(m.map(|x| (x * 64.0) as u32), 64)).unwrap();
            reads += 1;
        }
        prop_assert!(reads <= 8);
        for m in average(&b) {
            prop_assert!((1020.0..=1540.0).contains(&m), "{m} with {b:?}");
        }
    }

    /// With any reading: nothing overflows its byte, the maximum makes use of the step (a finer one would not fit) and some byte is 0, that
    /// of the column that sets the level.
    #[test]
    fn the_step_is_the_finest_that_fits(white in reading(WHITE_LINES, 6), black in reading(BLACK_LINES, 6), two in any::<bool>()) {
        let Calibration { table, gain_step, black_step, .. } = compute(&white, &black, 6, 6, two).unwrap();
        for (i, step) in [(1, gain_step), (0, black_step)] {
            let v: Vec<u8> = table.iter().skip(i).step_by(2).copied().collect();
            prop_assert!(v.contains(&0));
            prop_assert!(step == 0 || v.iter().any(|&b| b >= 128), "step {} with maximum {:?}", step, v.iter().max());
        }
    }
}
