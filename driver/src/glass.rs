//! What is particular to scanning on the glass: the timing, which is fixed for each resolution. The scanner finds the
//! electrical level and the gains by itself (`1e 46`) on its white strip, and tells them (`1e 92`).

use crate::area::Resolution;
use crate::exposure::Sensor;

/// How long a line lasts: with the sensor at 533 columns per inch, the first multiple of its motor steps that reaches 3,360.
pub fn line(resolution: Resolution) -> u32 {
    match resolution.sensor() {
        Sensor::Sixth if resolution == Resolution::C133 => 3456,
        Sensor::Sixth => 3360,
        Sensor::Quarter => 3968,
        Sensor::Half => 9216,
        Sensor::Full => 14_592,
    }
}

/// The 26 bytes of `1e 21`: in the calibration reads, only the line; in the image, two more times.
pub fn timing(resolution: Resolution, image: bool) -> [u8; 26] {
    let mut b = [0u8; 26];
    let line = line(resolution);
    let mut put = |i: usize, v: u32| b[i..i + 3].copy_from_slice(&v.to_le_bytes()[..3]);
    put(0, line);
    if image {
        put(
            19,
            match resolution.sensor() {
                Sensor::Sixth => 5122,
                Sensor::Quarter => 7522,
                Sensor::Half => 14_720,
                Sensor::Full => 29_116,
            },
        );
        put(22, 2 * line);
        b[25] = 4;
    }
    b[12] = 0x2a;
    b
}
