use crate::{
    directory::{is_link, open_os_nofollow, read_bounded},
    json::MAX_MANIFEST_BYTES,
    manifest::{ArtifactKind, ConversionConfidence, Manifest, MAX_RESOURCE_BYTES},
    png_io::decode_png_pixels,
    read_resource_pixels, Error,
};
use same_file::Handle;
use sightparcel_core::{Budget, Cancellation, Error as CoreError, Pixels, Rect};
use std::{
    fs,
    io::Cursor,
    path::{self, Path},
};

const CODEC: usize = 2 * 1024 * 1024;
const CHUNK: usize = 64 * 1024;
const SRGB_GAMA: u32 = 45_455;

pub struct ImportedPng {
    pub pixels: Pixels,
    pub conversion_confidence: ConversionConfidence,
}

/// Import an external 8-bit SDR RGB or RGBA PNG file without following symlinks or
/// reparse points, stripping all ancillary metadata chunks, clearing RGB at zero alpha,
/// and rejecting HDR or wide-gamut color profiles.
pub fn import_png_file(
    source: &Path,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<ImportedPng, Error> {
    cancel.check()?;
    validate_png_name(source)?;
    let abs = path::absolute(source)?;
    let meta = fs::symlink_metadata(&abs)?;
    if is_link(&meta) {
        return Err(Error::LinkNotAllowed);
    }
    if !meta.is_file() {
        return Err(Error::InvalidDestination);
    }
    let file = open_os_nofollow(&abs)?;
    let handle = Handle::from_file(file.try_clone()?)?;
    let file_meta = file.metadata()?;
    if !file_meta.is_file() || Handle::from_path(&abs)? != handle {
        return Err(Error::StageChanged);
    }
    let len = file_meta.len();
    if len == 0 || len > MAX_RESOURCE_BYTES {
        return Err(Error::InvalidPng);
    }
    let cap = usize::try_from(len).map_err(|_| CoreError::Overflow)?;
    let _encoded_storage = budget.reserve(cap)?;
    let buf = read_bounded(file, cap, cancel)?;
    if buf.len() as u64 != len {
        return Err(Error::InvalidPng);
    }

    let info = inspect_external_png_chunks(&buf, cancel)?;
    let bounds = Rect::new(0, 0, info.width, info.height)?;
    let rgba_len = bounds.rgba_len()?;
    let rgba_row = (info.width as usize)
        .checked_mul(4)
        .ok_or(CoreError::Overflow)?;

    let raw = {
        let scratch = rgba_row
            .checked_add(CODEC + CHUNK)
            .ok_or(CoreError::Overflow)?;
        let _work = budget.reserve(scratch)?;
        let _staging = budget.reserve(rgba_len)?;
        let mut raw = Vec::new();
        raw.try_reserve_exact(rgba_len)
            .map_err(|_| CoreError::AllocationFailed)?;

        let mut decoder = png::Decoder::new(Cursor::new(&buf));
        decoder.set_limits(png::Limits { bytes: CODEC });
        let mut reader = decoder.read_info().map_err(|_| Error::InvalidPng)?;
        let dec_info = reader.info();
        if dec_info.width != info.width
            || dec_info.height != info.height
            || dec_info.bit_depth != png::BitDepth::Eight
            || dec_info.interlaced
        {
            return Err(Error::UnsupportedPngFormat);
        }
        let expected_color = if info.has_alpha {
            png::ColorType::Rgba
        } else {
            png::ColorType::Rgb
        };
        if dec_info.color_type != expected_color {
            return Err(Error::UnsupportedPngFormat);
        }
        let src_row = (info.width as usize)
            .checked_mul(if info.has_alpha { 4 } else { 3 })
            .ok_or(CoreError::Overflow)?;

        for _ in 0..info.height {
            cancel.check()?;
            let row = reader
                .next_row()
                .map_err(|_| Error::InvalidPng)?
                .ok_or(Error::InvalidPng)?;
            if row.data().len() != src_row {
                return Err(Error::InvalidPng);
            }
            if info.has_alpha {
                raw.extend_from_slice(row.data());
            } else {
                for rgb in row.data().as_chunks::<3>().0 {
                    raw.extend_from_slice(&[rgb[0], rgb[1], rgb[2], 255]);
                }
            }
        }
        if reader.next_row().map_err(|_| Error::InvalidPng)?.is_some() {
            return Err(Error::InvalidPng);
        }
        reader.finish().map_err(|_| Error::InvalidPng)?;
        raw
    };

    drop(_encoded_storage);
    drop(buf);
    let pixels = Pixels::from_rgba(budget, bounds, rgba_row, &raw, cancel)?;
    Ok(ImportedPng {
        pixels,
        conversion_confidence: info.conversion_confidence,
    })
}

/// Independently inspect a published share PNG on disk for strict SightParcel chunks,
/// pixel-exact match, zero-alpha RGB clearing, and absence of forbidden tokens.
pub fn verify_share_png(
    target: &Path,
    expected: &Pixels,
    forbidden_substrings: &[&str],
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(), Error> {
    cancel.check()?;
    validate_png_name(target)?;
    let abs = path::absolute(target)?;
    let meta = fs::symlink_metadata(&abs)?;
    if is_link(&meta) {
        return Err(Error::LinkNotAllowed);
    }
    let file = open_os_nofollow(&abs)?;
    let len = file.metadata()?.len();
    if len == 0 || len > MAX_RESOURCE_BYTES {
        return Err(Error::ShareLeakage("unexpected share PNG size"));
    }
    let cap = usize::try_from(len).map_err(|_| CoreError::Overflow)?;
    let _storage = budget.reserve(cap)?;
    let buf = read_bounded(file, cap, cancel)?;
    check_no_forbidden_bytes(&buf, forbidden_substrings, "forbidden token in PNG bytes")?;
    let decoded = decode_png_pixels(&buf, (0, 0), budget, cancel)?;
    if decoded.bounds().width() != expected.bounds().width()
        || decoded.bounds().height() != expected.bounds().height()
        || decoded.bytes() != expected.bytes()
    {
        return Err(Error::ShareLeakage("decoded share PNG pixels mismatch"));
    }
    Ok(())
}

/// Independently inspect a published flattened-share `.capart` directory on disk for
/// flattened-share invariants, pixel-exact match, and absence of forbidden metadata tokens.
pub fn verify_share_directory(
    target: &Path,
    expected: &Pixels,
    forbidden_substrings: &[&str],
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<Manifest, Error> {
    cancel.check()?;
    let validated = crate::validate_directory(target, budget, cancel)?;
    if validated.kind != ArtifactKind::FlattenedShare
        || validated.source.is_some()
        || !validated.annotations.is_empty()
        || validated.resources.len() != 1
        || validated.resources[0].derivation.is_some()
    {
        return Err(Error::ShareLeakage(
            "share manifest retained non-share fields",
        ));
    }
    let expected_crop = Rect::new(0, 0, expected.bounds().width(), expected.bounds().height())?;
    if validated.crop != expected_crop {
        return Err(Error::ShareLeakage(
            "share manifest crop does not match flattened dimensions at origin (0,0)",
        ));
    }

    let abs = path::absolute(target)?;
    let manifest_file = open_os_nofollow(&abs.join("manifest.json"))?;
    let mlen = manifest_file.metadata()?.len();
    let mcap =
        usize::try_from(mlen.min(MAX_MANIFEST_BYTES as u64)).map_err(|_| CoreError::Overflow)?;
    let _mstorage = budget.reserve(mcap)?;
    let manifest_bytes = read_bounded(manifest_file, MAX_MANIFEST_BYTES, cancel)?;
    check_no_forbidden_bytes(
        &manifest_bytes,
        forbidden_substrings,
        "forbidden token in share manifest",
    )?;
    drop(_mstorage);
    drop(manifest_bytes);

    let res_id = validated.resources[0].id.clone();
    let (manifest, decoded) = read_resource_pixels(target, &res_id, budget, cancel)?;
    if manifest != validated
        || decoded.bounds() != expected_crop
        || decoded.bytes() != expected.bytes()
    {
        return Err(Error::ShareLeakage(
            "decoded share directory pixels mismatch",
        ));
    }
    Ok(manifest)
}

fn check_no_forbidden_bytes(
    haystack: &[u8],
    forbidden: &[&str],
    reason: &'static str,
) -> Result<(), Error> {
    for &token in forbidden {
        if token.is_empty() {
            continue;
        }
        let needle = token.as_bytes();
        if needle.len() <= haystack.len() && haystack.windows(needle.len()).any(|w| w == needle) {
            return Err(Error::ShareLeakage(reason));
        }
    }
    Ok(())
}

fn validate_png_name(path: &Path) -> Result<(), Error> {
    let name = path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or(Error::InvalidDestination)?;
    let lower = name.to_ascii_lowercase();
    let stem = lower
        .strip_suffix(".png")
        .ok_or(Error::InvalidDestination)?;
    if stem.is_empty() || name.contains(':') || name.contains('/') || name.contains('\\') {
        return Err(Error::InvalidDestination);
    }
    Ok(())
}

struct ExternalPngInfo {
    width: u32,
    height: u32,
    has_alpha: bool,
    conversion_confidence: ConversionConfidence,
}

fn inspect_external_png_chunks(
    bytes: &[u8],
    cancel: &Cancellation,
) -> Result<ExternalPngInfo, Error> {
    let mut rest = bytes
        .strip_prefix(b"\x89PNG\r\n\x1a\n")
        .ok_or(Error::InvalidPng)?;
    let mut index = 0usize;
    let mut dims: Option<(u32, u32, bool)> = None;
    let mut saw_idat = false;
    let mut has_srgb = false;
    let mut has_non_srgb_gama = false;
    let mut has_chrm = false;

    loop {
        cancel.check()?;
        let (size, tail) = rest.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        let len = u32::from_be_bytes(*size) as usize;
        if len > MAX_RESOURCE_BYTES as usize {
            return Err(Error::InvalidPng);
        }
        let (body, tail) = tail.split_at_checked(4 + len).ok_or(Error::InvalidPng)?;
        let (crc, tail) = tail.split_first_chunk::<4>().ok_or(Error::InvalidPng)?;
        if crc32fast::hash(body) != u32::from_be_bytes(*crc) {
            return Err(Error::InvalidPng);
        }
        let (kind, data) = body.split_at(4);
        match (index, kind) {
            (0, b"IHDR") => {
                if len != 13 {
                    return Err(Error::InvalidPng);
                }
                let width =
                    u32::from_be_bytes(data[0..4].try_into().map_err(|_| Error::InvalidPng)?);
                let height =
                    u32::from_be_bytes(data[4..8].try_into().map_err(|_| Error::InvalidPng)?);
                let bit_depth = data[8];
                let color_type = data[9];
                let compression = data[10];
                let filter = data[11];
                let interlace = data[12];
                if bit_depth != 8
                    || !matches!(color_type, 2 | 6)
                    || compression != 0
                    || filter != 0
                    || interlace != 0
                {
                    return Err(Error::UnsupportedPngFormat);
                }
                let rect = Rect::new(0, 0, width, height).map_err(|_| Error::InvalidPng)?;
                rect.rgba_len().map_err(|_| Error::InvalidPng)?;
                dims = Some((width, height, color_type == 6));
            }
            (0, _) => return Err(Error::InvalidPng),
            (_, b"acTL" | b"fcTL" | b"fdAT") => return Err(Error::UnsupportedPngFormat),
            (_, b"IHDR") => return Err(Error::InvalidPng),
            (_, b"iCCP" | b"cICP" | b"mDCV" | b"cLLI") => {
                return Err(Error::UnsupportedColorSpace);
            }
            (_, b"sRGB") => {
                if len != 1 || data[0] > 3 {
                    return Err(Error::InvalidPng);
                }
                has_srgb = true;
            }
            (_, b"gAMA") => {
                if len != 4 {
                    return Err(Error::InvalidPng);
                }
                let gama = u32::from_be_bytes(data.try_into().map_err(|_| Error::InvalidPng)?);
                if gama != SRGB_GAMA {
                    has_non_srgb_gama = true;
                }
            }
            (_, b"cHRM") => {
                has_chrm = true;
            }
            (_, b"IDAT") => {
                if len > 0 {
                    saw_idat = true;
                }
            }
            (_, b"IEND") => {
                if len != 0 || !tail.is_empty() || !saw_idat {
                    return Err(Error::InvalidPng);
                }
                if !has_srgb && (has_non_srgb_gama || has_chrm) {
                    return Err(Error::UnsupportedColorSpace);
                }
                let (width, height, has_alpha) = dims.ok_or(Error::InvalidPng)?;
                let conversion_confidence = if has_srgb {
                    ConversionConfidence::Verified
                } else {
                    ConversionConfidence::AssumedSrgb
                };
                return Ok(ExternalPngInfo {
                    width,
                    height,
                    has_alpha,
                    conversion_confidence,
                });
            }
            _ => {
                // Other ancillary metadata chunks (tEXt, iTXt, zTXt, eXIf, tIME, pHYs, etc.)
                // are verified for CRC integrity above and intentionally ignored.
            }
        }
        rest = tail;
        index += 1;
    }
}
