use crate::{prepare, Error};
use sightparcel_core::{
    Cancellation, Error as CoreError, Operation, Pixels, Rect, Reservation, Session,
};
use std::io::{Cursor, Write};

const CHUNK: usize = 64 * 1024;
const CODEC: usize = 2 * 1024 * 1024;
const MAX_PNG: usize = 160 * 1024 * 1024;

/// The file permission is tied to this preparation. Bytes are borrowed for clipboard use.
pub struct EncodedPng {
    data: Vec<u8>,
    _storage: Reservation,
    pub(crate) op: Operation,
}

impl EncodedPng {
    pub fn bytes(&self) -> &[u8] {
        &self.data
    }
}

/// Encode just the immutable selection. No metadata is copied from a source file.
pub fn encode_png(
    session: &mut Session,
    op: &Operation,
    pixels: &Pixels,
) -> Result<EncodedPng, Error> {
    prepare(session, op, || {
        let (data, storage) = encode_pixels_checked(pixels, op.cancellation())?;
        Ok(EncodedPng {
            data,
            _storage: storage,
            op: op.clone(),
        })
    })
}

pub(crate) fn encode_pixels_checked(
    pixels: &Pixels,
    cancel: &Cancellation,
) -> Result<(Vec<u8>, Reservation), Error> {
    let (capacity, scratch) = limits(pixels.bounds())?;
    let storage = pixels.budget().reserve(capacity)?;
    let _work = pixels.budget().reserve(scratch)?;
    let mut data = Vec::new();
    data.try_reserve_exact(capacity)
        .map_err(|_| CoreError::AllocationFailed)?;
    data.resize(capacity, 0);
    let size = write_rows(&mut data, pixels, || cancel.check())?;
    data.truncate(size);
    validate_chunks(&data, pixels.bounds(), cancel)?;
    read_back(&data, pixels, cancel)?;
    Ok((data, storage))
}

#[cfg(feature = "directory")]
pub(crate) fn verify_png_resource(
    bytes: &[u8],
    budget: &sightparcel_core::Budget,
    cancel: &Cancellation,
    coverage: Option<&crate::composite::Coverage>,
    mask: bool,
) -> Result<(u32, u32), Error> {
    let bounds = parse_strict_chunks(bytes, cancel)?;
    let row_bytes = (bounds.width() as usize)
        .checked_mul(4)
        .ok_or(CoreError::Overflow)?;
    let scratch = row_bytes
        .checked_add(CODEC + CHUNK)
        .ok_or(CoreError::Overflow)?;
    let _work = budget.reserve(scratch)?;
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_limits(png::Limits { bytes: CODEC });
    let mut reader = decoder.read_info().map_err(|_| Error::InvalidPng)?;
    let info = reader.info();
    if info.width != bounds.width()
        || info.height != bounds.height()
        || info.color_type != png::ColorType::Rgba
        || info.bit_depth != png::BitDepth::Eight
        || info.interlaced
        || info.srgb != Some(png::SrgbRenderingIntent::Perceptual)
    {
        return Err(Error::InvalidPng);
    }
    for y in 0..bounds.height() {
        cancel.check()?;
        let row = reader
            .next_row()
            .map_err(|_| Error::InvalidPng)?
            .ok_or(Error::InvalidPng)?;
        if row.data().len() != row_bytes {
            return Err(Error::InvalidPng);
        }
        if let Some(coverage) = coverage {
            coverage.check(y, row.data())?;
        }
        for rgba in row.data().as_chunks::<4>().0 {
            if rgba[3] == 0 {
                if rgba[0] != 0 || rgba[1] != 0 || rgba[2] != 0 {
                    return Err(Error::InvalidPng);
                }
            } else if mask && (rgba[0] != 255 || rgba[1] != 255 || rgba[2] != 255) {
                return Err(Error::InvalidManifest(
                    "text mask pixels must have RGB 255 at nonzero alpha",
                ));
            }
        }
    }
    if reader.next_row().map_err(|_| Error::InvalidPng)?.is_some() {
        return Err(Error::InvalidPng);
    }
    reader.finish().map_err(|_| Error::InvalidPng)?;
    Ok((bounds.width(), bounds.height()))
}

#[cfg(feature = "directory")]
pub(crate) fn decode_png_pixels(
    bytes: &[u8],
    origin: (i64, i64),
    budget: &sightparcel_core::Budget,
    cancel: &Cancellation,
) -> Result<Pixels, Error> {
    let (width, height) = verify_png_resource(bytes, budget, cancel, None, false)?;
    let bounds = Rect::new(origin.0, origin.1, width, height)?;
    let total = bounds.rgba_len()?;
    let row_bytes = (width as usize).checked_mul(4).ok_or(CoreError::Overflow)?;
    let raw = {
        let scratch = row_bytes
            .checked_add(CODEC + CHUNK)
            .ok_or(CoreError::Overflow)?;
        let _work = budget.reserve(scratch)?;
        let _staging = budget.reserve(total)?;
        let mut raw = Vec::new();
        raw.try_reserve_exact(total)
            .map_err(|_| CoreError::AllocationFailed)?;
        let mut decoder = png::Decoder::new(Cursor::new(bytes));
        decoder.set_limits(png::Limits { bytes: CODEC });
        let mut reader = decoder.read_info().map_err(|_| Error::InvalidPng)?;
        for _ in 0..height {
            cancel.check()?;
            let row = reader
                .next_row()
                .map_err(|_| Error::InvalidPng)?
                .ok_or(Error::InvalidPng)?;
            if row.data().len() != row_bytes {
                return Err(Error::InvalidPng);
            }
            raw.extend_from_slice(row.data());
        }
        reader.finish().map_err(|_| Error::InvalidPng)?;
        raw
    };
    Ok(Pixels::from_rgba(budget, bounds, row_bytes, &raw, cancel)?)
}

#[cfg(feature = "directory")]
fn parse_strict_chunks(bytes: &[u8], cancel: &Cancellation) -> Result<Rect, Error> {
    if bytes.is_empty() || bytes.len() > MAX_PNG {
        return Err(Error::InvalidPng);
    }
    let mut rest = bytes
        .strip_prefix(b"\x89PNG\r\n\x1a\n")
        .ok_or(Error::InvalidPng)?;
    let mut index = 0usize;
    let mut bounds: Option<Rect> = None;
    loop {
        cancel.check()?;
        let (size, tail) = rest.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        let len = u32::from_be_bytes(*size) as usize;
        if len > CHUNK {
            return Err(Error::InvalidPng);
        }
        let (body, tail) = tail.split_at_checked(4 + len).ok_or(Error::InvalidPng)?;
        let (crc, tail) = tail.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        if crc32fast::hash(body) != u32::from_be_bytes(*crc) {
            return Err(Error::InvalidPng);
        }
        let (kind, data) = body.split_at(4);
        match (index, kind) {
            (0, b"IHDR") if len == 13 && data[8..] == [8, 6, 0, 0, 0] => {
                let width =
                    u32::from_be_bytes(data[0..4].try_into().map_err(|_| Error::InvalidPng)?);
                let height =
                    u32::from_be_bytes(data[4..8].try_into().map_err(|_| Error::InvalidPng)?);
                let rect = Rect::new(0, 0, width, height).map_err(|_| Error::InvalidPng)?;
                rect.rgba_len().map_err(|_| Error::InvalidPng)?;
                bounds = Some(rect);
            }
            (1, b"sRGB") if data == [0] => {}
            (2.., b"IDAT") if len > 0 => {}
            (3.., b"IEND") if len == 0 && tail.is_empty() => {
                return bounds.ok_or(Error::InvalidPng);
            }
            _ => return Err(Error::InvalidPng),
        }
        rest = tail;
        index += 1;
    }
}

fn limits(bounds: Rect) -> Result<(usize, usize), CoreError> {
    let raw = bounds
        .rgba_len()?
        .checked_add(bounds.height() as usize)
        .ok_or(CoreError::Overflow)?;
    // One filter byte per row, 12.5% expansion allowance and fixed overhead.
    // The slice writer enforces this bound even if a codec changes behavior.
    let capacity = raw
        .checked_add(raw.div_ceil(8))
        .and_then(|n| n.checked_add(4096))
        .filter(|&n| n <= MAX_PNG)
        .ok_or(CoreError::BudgetExceeded)?;
    let scratch = (bounds.width() as usize)
        .checked_mul(4 * 3)
        .and_then(|n| n.checked_add(CODEC + CHUNK))
        .ok_or(CoreError::Overflow)?;
    Ok((capacity, scratch))
}

fn write_rows(
    out: &mut [u8],
    pixels: &Pixels,
    mut check: impl FnMut() -> Result<(), CoreError>,
) -> Result<usize, Error> {
    let bounds = pixels.bounds();
    let mut cursor = Cursor::new(out);
    let mut encoder = png::Encoder::new(&mut cursor, bounds.width(), bounds.height());
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
    encoder.set_deflate_compression(png::DeflateCompression::Level(1));
    encoder.set_filter(png::Filter::NoFilter);
    let mut writer = encoder.write_header()?;
    let mut stream = writer.stream_writer_with_size(CHUNK)?;
    for row in pixels.bytes().chunks_exact(pixels.stride()) {
        check()?;
        stream.write_all(row)?;
    }
    stream.finish()?;
    writer.finish()?;
    usize::try_from(cursor.position()).map_err(|_| CoreError::Overflow.into())
}

// Private postcondition for our own output. Never accepts arbitrary imports.
fn validate_chunks(bytes: &[u8], bounds: Rect, cancel: &Cancellation) -> Result<(), Error> {
    let mut rest = bytes
        .strip_prefix(b"\x89PNG\r\n\x1a\n")
        .ok_or(Error::InvalidPng)?;
    let mut index = 0;
    loop {
        cancel.check()?;
        let (size, tail) = rest.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        let len = u32::from_be_bytes(*size) as usize;
        if len > CHUNK {
            return Err(Error::InvalidPng);
        }
        let (body, tail) = tail.split_at_checked(4 + len).ok_or(Error::InvalidPng)?;
        let (crc, tail) = tail.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        if crc32fast::hash(body) != u32::from_be_bytes(*crc) {
            return Err(Error::InvalidPng);
        }
        let (kind, data) = body.split_at(4);
        match (index, kind) {
            (0, b"IHDR")
                if len == 13
                    && data[..4] == bounds.width().to_be_bytes()
                    && data[4..8] == bounds.height().to_be_bytes()
                    && data[8..] == [8, 6, 0, 0, 0] => {}
            (1, b"sRGB") if data == [0] => {}
            (2.., b"IDAT") if len > 0 => {}
            (3.., b"IEND") if len == 0 && tail.is_empty() => return Ok(()),
            _ => return Err(Error::InvalidPng),
        }
        rest = tail;
        index += 1;
    }
}

fn read_back(bytes: &[u8], pixels: &Pixels, cancel: &Cancellation) -> Result<(), Error> {
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_limits(png::Limits { bytes: CODEC });
    let mut reader = decoder.read_info().map_err(|_| Error::InvalidPng)?;
    for expected in pixels.bytes().chunks_exact(pixels.stride()) {
        cancel.check()?;
        let row = reader
            .next_row()
            .map_err(|_| Error::InvalidPng)?
            .ok_or(Error::InvalidPng)?;
        if row.data() != expected {
            return Err(Error::InvalidPng);
        }
    }
    reader.finish().map_err(|_| Error::InvalidPng)
}

#[cfg(test)]
mod tests {
    use super::*;
    use sightparcel_core::Budget;

    #[test]
    fn cancellation_between_rows_stops_encoding() {
        let cancel = Cancellation::default();
        let pixels = Pixels::from_rgba(
            &Budget::default(),
            Rect::new(0, 0, 1, 3).unwrap(),
            4,
            &[0; 12],
            &cancel,
        )
        .unwrap();
        let mut rows = 0;
        let result = write_rows(&mut [0; 8192], &pixels, || {
            rows += 1;
            if rows == 2 {
                cancel.cancel();
            }
            cancel.check()
        });
        assert!(matches!(result, Err(Error::Core(CoreError::Cancelled))));
        assert_eq!(rows, 2);
    }

    #[test]
    fn reject_length_crc_order_extra_chunks_and_trailing_bytes() {
        let bounds = Rect::new(0, 0, 1, 1).unwrap();
        let cancel = Cancellation::default();
        let pixels = Pixels::from_rgba(&Budget::default(), bounds, 4, &[255; 4], &cancel).unwrap();
        let mut data = vec![0; 8192];
        let len = write_rows(&mut data, &pixels, || Ok(())).unwrap();
        data.truncate(len);
        let valid = |bytes: &[u8]| validate_chunks(bytes, bounds, &cancel).is_ok();
        assert!(valid(&data));
        for end in 0..data.len() {
            assert!(!valid(&data[..end]));
        }
        for offset in [0, 8, 29, 45, len - 1] {
            let mut corrupt = data.clone();
            corrupt[offset] ^= 0xff;
            assert!(!valid(&corrupt));
        }
        // Both chunks retain valid CRCs during reordering and duplication.
        let (header, srgb, rest) = (&data[8..33], &data[33..46], &data[46..]);
        assert!(!valid(&[&data[..8], srgb, header, rest].concat()));
        assert!(!valid(&[&data[..46], srgb, rest].concat()));
        assert!(!valid(&[&data[..33], rest].concat()));
        data.push(0);
        assert!(!valid(&data));
    }
}
