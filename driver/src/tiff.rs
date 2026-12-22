//! The image, saved in a TIFF, with a profile that says what the one of Epson's driver for the Mac says: gamma 1.8 and the
//! same colours.

use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::Path;

use crate::area::Bits;
use crate::image::Image;
use crate::{Result, ScannerError};

/// `tests/tiff.rs` makes them, with `WRITE_PROFILES=1`.
pub const RGB_PROFILE: &[u8] = include_bytes!("profiles/v100_rgb.icc");
pub const GRAY_PROFILE: &[u8] = include_bytes!("profiles/v100_gray.icc");

/// Readers go strip by strip.
const BYTES_PER_STRIP: usize = 1 << 20;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Format {
    pub color: bool,
    pub bits: Bits,
}

/// Writes the TIFF at `path`, which only appears when it is whole. A file already there is replaced. The image already has its
/// gamma (`Image::like_epson_on_mac`); of a grey one a single channel is saved, as the three are the same.
pub fn write(image: &Image, ppi: u32, format: Format, path: &Path) -> Result<()> {
    if image.bits != Bits::Sixteen {
        return Err(ScannerError::Unsupported("saving an 8-bit image: scans are 16-bit".into()));
    }
    let header = header(image, ppi, format)?;
    let mut partial = path.as_os_str().to_owned();
    partial.push(".partial");
    let saved = File::create(&partial).and_then(|f| {
        let mut f = BufWriter::new(f);
        f.write_all(&header)?;
        samples(image, format, &mut f)?;
        f.into_inner()?.sync_all()?;
        std::fs::rename(&partial, path)
    });
    saved.map_err(|e| {
        // If it was never created, there is nothing to remove.
        let _ = std::fs::remove_file(&partial);
        ScannerError::File(format!("{}: {e}", path.display()))
    })
}

fn samples(image: &Image, format: Format, f: &mut impl Write) -> std::io::Result<()> {
    let channels = if format.color { 3 } else { 1 };
    image.data.as_chunks::<3>().0.iter().flat_map(|p| &p[..channels]).try_for_each(|&v| match format.bits {
        // 65,535 / 255 = 257 exactly.
        Bits::Eight => f.write_all(&[((u32::from(v) + 128) / 257) as u8]),
        Bits::Sixteen => f.write_all(&v.to_le_bytes()),
    })
}

/// What goes before the samples: the header, the directory and what does not fit in it.
fn header(image: &Image, ppi: u32, format: Format) -> Result<Vec<u8>> {
    let channels = if format.color { 3 } else { 1 };
    let bits = 8 * format.bits.bytes() as u16;
    let per_line = image.width as usize * channels * format.bits.bytes() as usize;
    let lines = (BYTES_PER_STRIP / per_line.max(1)).max(1);
    let strips: Vec<usize> =
        (0..image.height as usize).step_by(lines).map(|y| lines.min(image.height as usize - y) * per_line).collect();
    let profile = if format.color { RGB_PROFILE } else { GRAY_PROFILE };

    let shorts = |v: &[u16]| (3u16, v.len(), v.iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>());
    let longs = |v: &[u32]| (4u16, v.len(), v.iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>());
    let to_u32 = |v: usize| u32::try_from(v).map_err(|_| ScannerError::Unsupported("a TIFF of more than 4 GB".into()));
    let byte_counts = strips.iter().map(|&t| to_u32(t)).collect::<Result<Vec<u32>>>()?;
    let resolution = || (5u16, 1, [ppi, 1].iter().flat_map(|v| v.to_le_bytes()).collect::<Vec<u8>>());
    let program = b"CedarScan V100\0".to_vec();
    let build = |at: &[u32]| {
        let tags = [
            (256u16, longs(&[image.width])),
            (257, longs(&[image.height])),
            (258, shorts(&vec![bits; channels])),
            (259, shorts(&[1])),
            (262, shorts(&[if format.color { 2 } else { 1 }])),
            (273, longs(at)),
            (274, shorts(&[1])),
            (277, shorts(&[channels as u16])),
            (278, longs(&[lines as u32])),
            (279, longs(&byte_counts)),
            (282, resolution()),
            (283, resolution()),
            (284, shorts(&[1])),
            (296, shorts(&[2])),
            (305, (2, program.len(), program.clone())),
            (34675, (7, profile.len(), profile.to_vec())),
        ];
        let mut b = b"II*\0\x08\0\0\0".to_vec();
        b.extend((tags.len() as u16).to_le_bytes());
        let mut aside = Vec::new();
        let base = b.len() + tags.len() * 12 + 4;
        for (tag, (kind, n, mut data)) in tags {
            b.extend(tag.to_le_bytes());
            b.extend(kind.to_le_bytes());
            b.extend((n as u32).to_le_bytes());
            if data.len() > 4 {
                b.extend(((base + aside.len()) as u32).to_le_bytes());
                aside.extend(data);
                aside.resize(aside.len().next_multiple_of(2), 0);
            } else {
                data.resize(4, 0);
                b.extend(data);
            }
        }
        b.extend([0; 4]);
        b.extend(aside);
        b
    };
    // Where each strip starts depends on the size of the header, which does not change with the numbers it holds.
    let mut at = build(&byte_counts).len();
    let positions = strips
        .iter()
        .map(|t| {
            let here = to_u32(at);
            at += t;
            here
        })
        .collect::<Result<Vec<u32>>>()?;
    to_u32(at)?;
    Ok(build(&positions))
}
