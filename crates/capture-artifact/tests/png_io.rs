#![forbid(unsafe_code)]

use sightparcel_artifact::{encode_png, Error};
use sightparcel_core::{Budget, Error as CoreError, Outcome, Phase, Pixels, Rect, Session};
use std::io::Cursor;

#[test]
fn only_cropped_normalized_pixels_survive_round_trip() {
    let budget = Budget::default();
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let frame = Pixels::from_rgba(
        &budget,
        Rect::new(-1, 0, 2, 2).unwrap(),
        9,
        &[10, 11, 12, 255, 77, 88, 99, 0, 42, 1, 2, 3, 4, 5, 6, 7, 128],
        cap.cancellation(),
    )
    .unwrap();
    session.acquired(&cap).unwrap();
    let pixels = frame
        .crop(Rect::new(0, 0, 1, 2).unwrap(), cap.cancellation())
        .unwrap();
    drop(frame);
    let op = session.prepare(&cap).unwrap();
    let encoded = encode_png(&mut session, &op, &pixels).unwrap();
    assert_eq!(session.phase(), Phase::Preparing);
    drop(pixels);
    assert!(budget.used() >= encoded.bytes().len());
    let mut reader = png::Decoder::new(Cursor::new(encoded.bytes()))
        .read_info()
        .unwrap();
    assert_eq!(
        reader.info().srgb,
        Some(png::SrgbRenderingIntent::Perceptual)
    );
    let mut output = [0; 8];
    let info = reader.next_frame(&mut output).unwrap();
    assert_eq!((info.width, info.height), (1, 2));
    assert_eq!(info.color_type, png::ColorType::Rgba);
    assert_eq!(info.bit_depth, png::BitDepth::Eight);
    assert_eq!(output, [0, 0, 0, 0, 5, 6, 7, 128]);
    drop(encoded);
    assert_eq!(budget.used(), 0);
}

#[test]
fn incompressible_rows_span_multiple_checked_chunks_without_metadata() {
    let mut seed = 12345u32;
    let data: Vec<_> = (0..256 * 256 * 4)
        .map(|_| {
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            (seed >> 24) as u8
        })
        .collect();
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let pixels = Pixels::from_rgba(
        &Budget::default(),
        Rect::new(0, 0, 256, 256).unwrap(),
        1024,
        &data,
        cap.cancellation(),
    )
    .unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let encoded = encode_png(&mut session, &op, &pixels).unwrap();
    let mut bytes = &encoded.bytes()[8..];
    let mut types = Vec::new();
    while !bytes.is_empty() {
        let n = u32::from_be_bytes(bytes[..4].try_into().unwrap()) as usize;
        types.push(&bytes[4..8]);
        assert_eq!(
            crc32fast::hash(&bytes[4..8 + n]).to_be_bytes(),
            bytes[8 + n..12 + n]
        );
        bytes = &bytes[12 + n..];
    }
    assert_eq!(types[0], b"IHDR");
    assert_eq!(types[1], b"sRGB");
    assert!(types.len() >= 5);
    assert!(types[2..types.len() - 1]
        .iter()
        .all(|kind| *kind == b"IDAT"));
    assert_eq!(types.last().unwrap(), b"IEND");
    let mut reader = png::Decoder::new(Cursor::new(encoded.bytes()))
        .read_info()
        .unwrap();
    let mut output = vec![0; data.len()];
    reader.next_frame(&mut output).unwrap();
    assert_eq!(output, pixels.bytes());
}

#[test]
fn codec_workspace_is_reserved_before_encoding_and_released_on_error() {
    let budget = Budget::new(8192).unwrap();
    let mut s = Session::default();
    let cap = s.acquire().unwrap();
    let pixels = Pixels::from_rgba(
        &budget,
        Rect::new(0, 0, 1, 1).unwrap(),
        4,
        &[0; 4],
        cap.cancellation(),
    )
    .unwrap();
    s.acquired(&cap).unwrap();
    let op = s.prepare(&cap).unwrap();
    assert!(matches!(
        encode_png(&mut s, &op, &pixels),
        Err(Error::Core(CoreError::BudgetExceeded))
    ));
    assert_eq!(budget.used(), 4);
    assert_eq!(s.phase(), Phase::Finished(Outcome::PreparationFailed));
    let retry = s.prepare(&cap).unwrap();
    retry.cancellation().cancel();
    assert!(matches!(
        encode_png(&mut s, &retry, &pixels),
        Err(Error::Core(CoreError::Cancelled))
    ));
    assert_eq!(budget.used(), 4);
}

#[test]
fn maximum_row_width_and_row_count_round_trip_within_a_small_budget() {
    for (width, height) in [(32768, 1), (1, 32768)] {
        let budget = Budget::new(3 * 1024 * 1024).unwrap();
        let mut session = Session::default();
        let cap = session.acquire().unwrap();
        let pixels = Pixels::from_rgba(
            &budget,
            Rect::new(0, 0, width, height).unwrap(),
            width as usize * 4,
            &vec![255; 32768 * 4],
            cap.cancellation(),
        )
        .unwrap();
        session.acquired(&cap).unwrap();
        let op = session.prepare(&cap).unwrap();
        let png = encode_png(&mut session, &op, &pixels).unwrap();
        assert!(budget.used() < 512 * 1024);
        drop((pixels, png));
        assert_eq!(budget.used(), 0);
    }
}
