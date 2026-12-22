//! The TIFF that is saved, read with another library.

use std::fs::{self, File};
use std::path::PathBuf;

use cedar_v100::ScannerError;
use cedar_v100::tiff::{Format, GRAY_PROFILE, RGB_PROFILE, write};
use cedar_v100::image::Image;
use cedar_v100::area::{Bits, Source};
use proptest::prelude::*;
use tiff::decoder::{Decoder, DecodingResult};
use tiff::tags::Tag;

fn folder(name: &str) -> PathBuf {
    let c = std::env::temp_dir().join(format!("cedar_v100_{}_{name}", std::process::id()));
    fs::create_dir_all(&c).unwrap();
    c
}

fn image(width: u32, data: Vec<u16>) -> Image {
    let height = data.len() as u32 / 3 / width;
    Image { width, height, bits: Bits::Sixteen, source: Source::Film, data }
}

struct Saved {
    size: (u32, u32),
    data: Vec<u16>,
    profile: Vec<u8>,
    ppi: Vec<u32>,
}

fn save_and_read(i: &Image, ppi: u32, format: Format, name: &str) -> Saved {
    let c = folder(name);
    let path = c.join("a.tif");
    write(i, ppi, format, &path).unwrap();
    let mut d = Decoder::new(File::open(&path).unwrap()).unwrap();
    // The strips, one after another to the end of the file: some readers do not forgive an extra one.
    let [positions, longs] = [Tag::StripOffsets, Tag::StripByteCounts].map(|t| d.get_tag_u64_vec(t).unwrap());
    let ends: Vec<u64> = positions.iter().zip(&longs).map(|(s, l)| s + l).collect();
    assert_eq!(positions[1..], ends[..ends.len() - 1]);
    assert_eq!(ends.last(), Some(&fs::metadata(&path).unwrap().len()));
    let saved = Saved {
        size: d.dimensions().unwrap(),
        profile: d.get_tag_u8_vec(Tag::IccProfile).unwrap(),
        ppi: [Tag::XResolution, Tag::YResolution].iter().flat_map(|&t| d.get_tag_u32_vec(t).unwrap()).collect(),
        data: match d.read_image().unwrap() {
            DecodingResult::U8(v) => v.into_iter().map(u16::from).collect(),
            DecodingResult::U16(v) => v,
            _ => panic!("neither 8 nor 16 bits"),
        },
    };
    let inside: Vec<_> = fs::read_dir(&c).unwrap().map(|f| f.unwrap().file_name()).collect();
    assert_eq!(inside, ["a.tif"], "nothing half done is left");
    fs::remove_dir_all(&c).unwrap();
    saved
}

const FORMATS: [Format; 4] = [
    Format { color: true, bits: Bits::Sixteen },
    Format { color: true, bits: Bits::Eight },
    Format { color: false, bits: Bits::Sixteen },
    Format { color: false, bits: Bits::Eight },
];

#[test]
fn each_format_has_its_profile_and_ppi() {
    let i = image(3, [0u16, 32768, 65535].into_iter().flat_map(|v| [v; 3]).collect());
    for f in FORMATS {
        let l = save_and_read(&i, 300, f, "grays");
        let channels = if f.color { 3 } else { 1 };
        let due = if f.bits == Bits::Eight { [0, 128, 255] } else { [0, 32768, 65_535] };
        let due: Vec<u16> = due.into_iter().flat_map(|v| vec![v; channels]).collect();
        assert_eq!(l.data, due, "{f:?}");
        assert!(l.profile == if f.color { RGB_PROFILE } else { GRAY_PROFILE });
        assert_eq!(l.ppi, [300, 1, 300, 1]);
    }
}

#[test]
fn if_it_cannot_be_written_it_says_so_and_leaves_nothing() {
    let i = image(1, vec![1, 2, 3]);
    let c = folder("taken");
    fs::create_dir(c.join("a.tif")).unwrap();
    fs::write(c.join("a.tif/inside"), "x").unwrap();
    for path in [c.join("a.tif"), c.join("none/such.tif")] {
        assert!(matches!(write(&i, 300, FORMATS[0], &path), Err(ScannerError::File(_))), "{path:?}");
    }
    assert_eq!(fs::read_dir(&c).unwrap().count(), 1);
    fs::remove_dir_all(&c).unwrap();
}

#[test]
fn an_8_bit_image_is_not_saved() {
    // Scanning and developing are 16-bit: none gets here with 8.
    let i = Image { bits: Bits::Eight, ..image(1, vec![1, 2, 3]) };
    assert!(matches!(
        write(&i, 300, FORMATS[1], &folder("eight").join("a.tif")),
        Err(ScannerError::Unsupported(_))
    ));
}

proptest! {
    #![proptest_config(ProptestConfig::with_cases(48))]

    /// What is saved is what the image has: the same with 16 bits; the closest with 8.
    #[test]
    fn the_image_comes_back_from_the_file(width in 1u32..700, height in 1u32..400, seed in any::<u32>(), which in 0usize..4, ppi in 50u32..12_800) {
        let mut x = seed | 1;
        let mut random = || { x ^= x << 13; x ^= x >> 17; x ^= x << 5; (x >> 16) as u16 };
        let i = image(width, (0..width * height * 3).map(|_| random()).collect());
        let f = FORMATS[which];
        let l = save_and_read(&i, ppi, f, "random");
        prop_assert_eq!((l.size, &l.ppi), ((width, height), &vec![ppi, 1, ppi, 1]));
        let due = i.data.iter().step_by(if f.color { 1 } else { 3 }).map(|&v| match f.bits {
            Bits::Eight => (f64::from(v) / 257.0).round() as u16,
            Bits::Sixteen => v,
        });
        prop_assert!(l.data.iter().copied().eq(due));
    }
}
