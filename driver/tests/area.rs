//! The area and the motor. That the blocks are the ones Epson's driver sends, byte by byte, is checked against 28 captures of it, which are
//! not public.

use cedar_v100::ScannerError;
use cedar_v100::exposure::Sensor;
use cedar_v100::area::{Bits, Source, Move, Resolution, Area};
use proptest::prelude::*;

/// The ramps of a `1e 01`, and its speed.
fn ramps_of(m: Move) -> ([u8; 2], u8) {
    let b = m.bytes();
    assert_eq!((b[7], b[9], b[11]), (0, 0, 0));
    ([b[6], b[8]], b[10])
}

/// The steps it travels, with those of starting and stopping.
fn travels(m: Move) -> u32 {
    m.steps + ramps_of(m).0.iter().map(|&r| u32::from(r) + 1).sum::<u32>()
}

/// Which table the motor starts with in each move: the slow one is for the short ones, and only the glass has them.
#[test]
fn each_move_has_its_table() {
    let approach = |r, y| Area::new(r, (0, y), (64, 64), Bits::Eight).unwrap().to_the_area(3360);
    for (r, y, fast) in [
        (Resolution::P400, 0, true),
        (Resolution::C400, 0, false),
        // The shortest fast one in the captures, and one step less.
        (Resolution::C400, 399, false),
        (Resolution::C400, 400, true),
    ] {
        let m = approach(r, y);
        let t = m.table();
        if fast {
            assert_eq!((ramps_of(m), t.len(), t[0], t[255]), (([255; 2], 16), 256, 2500, 191), "{r:?} {y}");
        } else {
            assert_eq!((ramps_of(m), t.len(), t[0], t[1023]), (([63; 2], 24), 1024, 156, 20), "{r:?} {y}");
        }
        assert!(t.is_sorted_by(|a, b| a >= b));
    }
    // The whole travel is the same with both: what is counted, what it takes to start and what it takes to stop.
    assert_eq!(travels(approach(Resolution::C400, 400)) - travels(approach(Resolution::C400, 399)), 6);

    let z = Area::new(Resolution::C133, (0, 0), (64, 64), Bits::Eight).unwrap();
    let t = z.startup(3456).unwrap();
    assert_eq!((t.len(), t[0], t[255], t[256], t[383]), (384, 2500, 192, 2500, 192));
}

#[test]
fn an_area_outside_the_film_window_is_not_asked_for() {
    let z = |x, y, width, height| Area::new(Resolution::P1200, (x, y), (width, height), Bits::Sixteen);
    assert!(z(0, 0, 1560, 11541).is_ok(), "the whole window");
    for (x, y, width, height) in
        [(1, 0, 1560, 100), (0, 1, 100, 11541), (0, 0, 0, 10), (0, 0, 10, 0), (u32::MAX, 0, 2, 2), (0, 0, 2, u32::MAX)]
    {
        assert!(matches!(z(x, y, width, height), Err(ScannerError::Unsupported(_))), "{width}×{height} at ({x}, {y})");
    }
}

/// The sensor's two rows: no capture of film starts at an even pixel at 3200, nor any of the glass at an odd one, and this driver does not
/// send what it has not seen.
#[test]
fn at_3200_the_area_starts_at_an_odd_pixel_and_on_the_glass_at_an_even_one() {
    for r in [&Resolution::FOR_FILM[..], &Resolution::FOR_GLASS].concat() {
        let z = |x| Area::new(r, (x, 0), (32, 32), Bits::Sixteen);
        let (right, wrong) = if r.source() == Source::Glass { (50, 51) } else { (51, 50) };
        assert!(z(right).is_ok(), "{r:?}");
        match r.sensor() {
            Sensor::Full => assert!(matches!(z(wrong), Err(ScannerError::Unsupported(_))), "{r:?}"),
            _ => assert!(z(wrong).is_ok(), "{r:?}"),
        }
    }
}

/// 17,040 is what this driver once sent the V100 at 800 ppi: 532.5 when reading the white, and the scanner hung. The others are Epson's.
#[test]
fn a_line_that_gives_the_motor_no_whole_period_is_not_sent() {
    let area = |r| Area::new(r, (51, 0), (32, 32), Bits::Sixteen).unwrap();
    assert!(area(Resolution::P800).in_step(17_040).is_err());
    assert!(area(Resolution::P800).in_step(17_056).is_err(), "whole for the white and not for the image");
    for (r, line) in [
        (Resolution::P800, 18_432),
        (Resolution::P1200, 18_208),
        (Resolution::P3200, 18_240),
        (Resolution::P100, 7_200),
    ] {
        area(r).in_step(line).unwrap();
    }
    for r in Resolution::FOR_GLASS {
        Area::new(r, (50, 0), (32, 32), Bits::Sixteen).unwrap().in_step(cedar_v100::glass::line(r)).unwrap();
    }
}

#[test]
fn an_area_outside_the_glass_is_not_asked_for() {
    let z = |x, y, width, height| Area::new(Resolution::C400, (x, y), (width, height), Bits::Eight);
    assert!(z(0, 0, 3400, 4680).is_ok(), "the whole glass");
    for (x, y, width, height) in [(1, 0, 3400, 100), (0, 1, 100, 4680), (0, 0, 3401, 1), (0, 0, 1, 4681)] {
        assert!(matches!(z(x, y, width, height), Err(ScannerError::Unsupported(_))), "{width}×{height} at ({x}, {y})");
    }
}

/// The correction table has six bytes per column. With 9,600 columns the scanner takes it; with 27,200 it stopped answering and had to be
/// switched off: what is in between has not been tested, and is not sent.
#[test]
fn a_table_larger_than_the_tested_ones_is_not_sent() {
    let z = |r, width, bits| Area::new(r, (0, 0), (width, 100), bits);
    for bits in [Bits::Eight, Bits::Sixteen] {
        // The pixels that fit and their columns: at 1200 there are four for every three pixels, 512 by 512.
        for (r, fits, columns, too_wide) in [
            (Resolution::C2400, 9600, 9600, 9601),
            (Resolution::C3200, 9600, 9600, 27_200),
            (Resolution::C1200, 6912, 9216, 6913),
        ] {
            assert_eq!(z(r, fits, bits).unwrap().columns().len(), columns, "{r:?}");
            let Err(ScannerError::Unsupported(what)) = z(r, too_wide, bits) else { panic!("{r:?} with {too_wide}") };
            assert!(what.contains("columns"), "{what}");
        }
        assert!(z(Resolution::C600, 5100, bits).is_ok(), "at 600 the whole glass fits");
    }
}

proptest! {
    /// Any area of the window, or of the glass, fits in the sensor, brings the pixels asked for, reaches the last colour and travels whole steps
    /// without going beyond the end of the window.
    #[test]
    fn any_area_is_read_whole(
        r in prop::sample::select([&Resolution::FOR_FILM[..], &Resolution::FOR_GLASS].concat()),
        (a, b) in (0.0f64..1.0, 0.0f64..1.0),
        (c, d) in (0.001f64..1.0, 0.001f64..1.0),
        eight in any::<bool>(),
    ) {
        let (px, py) = r.ppi();
        let glass = r.source() == Source::Glass;
        let (home, wide, long) = if glass { (924, 3400, 4680) } else { (3190, 520, 3847) };
        let (max_x, max_y) = (wide * px / 400, long * py / 400);
        let (mut x, y) = ((a * f64::from(max_x - 1)) as u32, (b * f64::from(max_y - 1)) as u32);
        // At 3200, only from an odd pixel with film and an even one on the glass.
        if matches!(r.sensor(), Sensor::Full) {
            x = if glass { x & !1 } else { x | 1 };
        }
        // From 1200 on, the whole glass does not fit in the correction table.
        let width = ((c * f64::from(max_x - x)) as u32).clamp(1, if px == 1200 { 6912 } else { 9600 });
        let height = ((d * f64::from(max_y - y)) as u32).max(1);
        let z = Area::new(r, (x, y), (width, height), if eight { Bits::Eight } else { Bits::Sixteen }).unwrap();
        prop_assert!(z.pixels_read() >= width, "{} pixels for {width}", z.pixels_read());
        // The sensor reaches the right side of the glass, at 8.5 inches; with film, that of its window.
        let per_inch = match r.sensor() { Sensor::Sixth => 534, Sensor::Quarter => 800, Sensor::Half => 1600, Sensor::Full => 3200 };
        let origin = if glass { 676 } else { 2170 };
        prop_assert!(z.columns().end <= origin + wide * per_inch / 400 + 512, "{:?}", z.columns());
        let (colors, stagger) = r.separation();
        prop_assert!(z.lines_read() >= height + 2 * colors + stagger);
        let (lines, bytes) = (z.lines_per_read(), z.bytes_per_line());
        prop_assert!(lines > 0 && lines * bytes <= 65_536, "{lines} lines of {bytes}");
        let (lines, steps) = r.advance();
        prop_assert_eq!(z.lines_read() * u32::from(steps) % u32::from(lines), 0, "half a motor step");
        let (approach, sweep) = (z.to_the_area(18_000), z.sweep(18_000));
        prop_assert!(travels(approach) + sweep.steps <= home + long * 6 + 108 + 90, "{approach:?} {sweep:?}");
    }
}
