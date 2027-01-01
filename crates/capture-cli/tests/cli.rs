#![forbid(unsafe_code)]

use sightparcel_artifact::{
    commit_directory, prepare_directory, read_resource_pixels, validate_directory, Annotation,
    AnnotationGeometry, ArtifactKind, ArtifactSpec, ConversionConfidence, DerivedResourceSpec,
    ResourceRole, SubPixelRect, UuidV4,
};
use sightparcel_cli::{EXIT_ERROR, EXIT_OK, EXIT_UNSUPPORTED, EXIT_USAGE};
use sightparcel_core::{Budget, Cancellation, Pixels, Rect, Session};
use std::{
    ffi::OsString,
    fs,
    hash::{BuildHasher, RandomState},
    path::{Path, PathBuf},
    process::Command,
};

struct TempDir(PathBuf);

impl TempDir {
    fn new(label: &str) -> Self {
        let suffix = RandomState::new().hash_one((std::process::id(), label));
        let path = std::env::temp_dir().join(format!("sightparcel-cli-{label}-{suffix:016x}"));
        fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempDir {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn run_cli(args: &[&str]) -> (u8, String, String) {
    let mut all = vec![OsString::from("sightparcel-cli")];
    all.extend(args.iter().map(OsString::from));
    let mut out = Vec::new();
    let mut err = Vec::new();
    let code = sightparcel_cli::run(all, &mut out, &mut err);
    (
        code,
        String::from_utf8(out).unwrap(),
        String::from_utf8(err).unwrap(),
    )
}

fn build_png(
    width: u32,
    height: u32,
    color_type: png::ColorType,
    bit_depth: png::BitDepth,
    srgb: bool,
    pixels: &[u8],
    extra_chunks: &[(&[u8; 4], &[u8])],
) -> Vec<u8> {
    let mut encoded = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut encoded, width, height);
        enc.set_color(color_type);
        enc.set_depth(bit_depth);
        if srgb {
            enc.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
        }
        let mut writer = enc.write_header().unwrap();
        writer.write_image_data(pixels).unwrap();
    }
    if extra_chunks.is_empty() {
        return encoded;
    }
    // Insert extra chunks immediately after IHDR (byte 8 + 4 + 4 + 13 + 4 = 33).
    let mut out = Vec::with_capacity(encoded.len() + 64);
    out.extend_from_slice(&encoded[..33]);
    for &(kind, data) in extra_chunks {
        out.extend_from_slice(&(data.len() as u32).to_be_bytes());
        let mut body = Vec::with_capacity(4 + data.len());
        body.extend_from_slice(kind);
        body.extend_from_slice(data);
        out.extend_from_slice(&body);
        let crc = crc32(&body);
        out.extend_from_slice(&crc.to_be_bytes());
    }
    out.extend_from_slice(&encoded[33..]);
    out
}

fn crc32(bytes: &[u8]) -> u32 {
    let mut crc = 0xffff_ffffu32;
    for &b in bytes {
        crc ^= u32::from(b);
        for _ in 0..8 {
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (0xedb8_8320 & mask);
        }
    }
    !crc
}

#[test]
fn subprocess_help_usage_and_url_rejection() {
    let bin = env!("CARGO_BIN_EXE_sightparcel-cli");

    let help = Command::new(bin).arg("--help").output().unwrap();
    assert_eq!(help.status.code(), Some(i32::from(EXIT_OK)));
    assert!(String::from_utf8_lossy(&help.stdout).contains("sightparcel-cli share"));

    let empty = Command::new(bin).output().unwrap();
    assert_eq!(empty.status.code(), Some(i32::from(EXIT_USAGE)));

    let unknown = Command::new(bin).arg("capture").output().unwrap();
    assert_eq!(unknown.status.code(), Some(i32::from(EXIT_USAGE)));

    let url = Command::new(bin)
        .args(["import", "https://example.com/a.png", "out.capart"])
        .output()
        .unwrap();
    assert_eq!(url.status.code(), Some(i32::from(EXIT_USAGE)));
}

#[test]
fn import_strips_metadata_clears_zero_alpha_handles_rgb_and_rejects_hdr_or_icc() {
    let tmp = TempDir::new("import");
    let budget = Budget::default();

    // 1. 4x4 RGBA PNG with sRGB, injected tEXt metadata, and non-zero RGB under alpha==0.
    let mut rgba = vec![0u8; 4 * 4 * 4];
    for (i, px) in rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        px.copy_from_slice(&[(i * 10 + 1) as u8, 50, 100, if i == 0 { 0 } else { 255 }]);
    }
    rgba[0] = 222;
    rgba[1] = 111;
    rgba[2] = 77;
    rgba[3] = 0;
    let src_png = tmp.path().join("private_source_capture.png");
    let png_bytes = build_png(
        4,
        4,
        png::ColorType::Rgba,
        png::BitDepth::Eight,
        true,
        &rgba,
        &[
            (b"tEXt", b"Author\0SecretUserName"),
            (b"eXIf", b"II*\0PrivateThumbnail"),
        ],
    );
    fs::write(&src_png, &png_bytes).unwrap();

    let edit_capart = tmp.path().join("imported_editable.capart");
    let (code, stdout, stderr) = run_cli(&[
        "import",
        src_png.to_str().unwrap(),
        edit_capart.to_str().unwrap(),
        "--crop",
        "1,1,2,2",
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"kind\":\"editable\""));

    let manifest = validate_directory(&edit_capart, &budget, &Cancellation::default()).unwrap();
    assert_eq!(
        manifest.source.as_ref().unwrap().conversion_confidence,
        ConversionConfidence::Verified
    );
    assert_eq!(manifest.crop, Rect::new(1, 1, 2, 2).unwrap());

    // Stored PNG must have zero tEXt metadata and cleared RGB at alpha == 0.
    let stored_src_bytes = fs::read(edit_capart.join(&manifest.resources[0].path)).unwrap();
    assert!(!stored_src_bytes
        .windows(b"SecretUserName".len())
        .any(|w| w == b"SecretUserName"));
    assert!(!stored_src_bytes
        .windows(16)
        .any(|w| w == b"PrivateThumbnail"));
    let (_, decoded_src) =
        read_resource_pixels(&edit_capart, "src", &budget, &Cancellation::default()).unwrap();
    assert_eq!(decoded_src.sample(0, 0).unwrap(), [0, 0, 0, 0]);

    // 2. Untagged 8-bit 3-channel RGB PNG -> AssumedSrgb with alpha 255.
    let rgb_png = tmp.path().join("rgb_untagged.png");
    let rgb_bytes = build_png(
        2,
        2,
        png::ColorType::Rgb,
        png::BitDepth::Eight,
        false,
        &[10, 20, 30, 40, 50, 60, 70, 80, 90, 100, 110, 120],
        &[],
    );
    fs::write(&rgb_png, &rgb_bytes).unwrap();
    let rgb_capart = tmp.path().join("rgb_editable.capart");
    let (code, _, stderr) = run_cli(&[
        "import",
        rgb_png.to_str().unwrap(),
        rgb_capart.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    let rgb_manifest = validate_directory(&rgb_capart, &budget, &Cancellation::default()).unwrap();
    assert_eq!(
        rgb_manifest.source.as_ref().unwrap().conversion_confidence,
        ConversionConfidence::AssumedSrgb
    );
    let (_, rgb_px) =
        read_resource_pixels(&rgb_capart, "src", &budget, &Cancellation::default()).unwrap();
    assert_eq!(rgb_px.sample(0, 0).unwrap(), [10, 20, 30, 255]);

    // 3. Flattened share import keeps only cropped pixels and no source.
    let flat_capart = tmp.path().join("imported_flat.capart");
    let (code, stdout, stderr) = run_cli(&[
        "import",
        src_png.to_str().unwrap(),
        flat_capart.to_str().unwrap(),
        "--crop",
        "1,1,2,2",
        "--flattened-share",
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"kind\":\"flattened_share\""));
    let flat_m = validate_directory(&flat_capart, &budget, &Cancellation::default()).unwrap();
    assert_eq!(flat_m.kind, ArtifactKind::FlattenedShare);
    assert!(flat_m.source.is_none());

    // 4. Reject iCCP, cICP (HDR), non-sRGB gAMA, and 16-bit PNG with EXIT_UNSUPPORTED_INPUT (3).
    for (name, bytes) in [
        (
            "iccp.png",
            build_png(
                1,
                1,
                png::ColorType::Rgba,
                png::BitDepth::Eight,
                false,
                &[1, 2, 3, 255],
                &[(b"iCCP", b"P3\0\0\x78\x9c\x03\x00\x00\x00\x00\x01")],
            ),
        ),
        (
            "cicp.png",
            build_png(
                1,
                1,
                png::ColorType::Rgba,
                png::BitDepth::Eight,
                false,
                &[1, 2, 3, 255],
                &[(b"cICP", &[9, 16, 0, 1])],
            ),
        ),
        (
            "gama.png",
            build_png(
                1,
                1,
                png::ColorType::Rgba,
                png::BitDepth::Eight,
                false,
                &[1, 2, 3, 255],
                &[(b"gAMA", &100_000u32.to_be_bytes())],
            ),
        ),
        (
            "depth16.png",
            build_png(
                1,
                1,
                png::ColorType::Rgba,
                png::BitDepth::Sixteen,
                true,
                &[0, 1, 0, 2, 0, 3, 255, 255],
                &[],
            ),
        ),
    ] {
        let p = tmp.path().join(name);
        let out = tmp.path().join(format!("{name}.capart"));
        fs::write(&p, &bytes).unwrap();
        let (code, _, _) = run_cli(&["import", p.to_str().unwrap(), out.to_str().unwrap()]);
        assert_eq!(code, 3, "case {name}");
        assert!(!out.exists(), "must leave no output for {name}");
    }
}

#[test]
fn validate_export_and_verified_share_prevent_leakage_and_overwrite() {
    let tmp = TempDir::new("share");
    let budget = Budget::default();

    // Create an editable .capart at negative desktop origin (-160, -48) with hidden annotation.
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let src_bounds = Rect::new(-160, -48, 4, 4).unwrap();
    let mut rgba = vec![0u8; 4 * 4 * 4];
    for (i, px) in rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        px.copy_from_slice(&[(i * 12) as u8, 40, 80, 255]);
    }
    let src_px = Pixels::from_rgba(&budget, src_bounds, 16, &rgba, cap.cancellation()).unwrap();
    let crop = Rect::new(-159, -47, 2, 2).unwrap();
    let cropped = src_px.crop(crop, cap.cancellation()).unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let hidden_ann = Annotation {
        id: "secret-hidden-note".into(),
        order: 0,
        visible: false,
        fill: None,
        cap: sightparcel_core::Cap::Round,
        join: sightparcel_core::Join::Round,
        stroke_width_16: 16,
        color: [255, 0, 0, 255],
        geometry: AnnotationGeometry::Rect(SubPixelRect {
            x_16: -160 * 16,
            y_16: -48 * 16,
            width_16: 32,
            height_16: 32,
        }),
    };
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x10; 16]),
            revision_id: UuidV4::from_random_bytes([0x20; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src_px,
            conversion_confidence: ConversionConfidence::AssumedSrgb,
            crop,
            annotations: vec![hidden_ann],
            masks: vec![],
            derived: vec![DerivedResourceSpec {
                id: "rendered".into(),
                role: ResourceRole::Rendered,
                pixels: &cropped,
                inputs: vec!["src".into()],
                recipe: "crop".into(),
            }],
        },
    )
    .unwrap();
    let input_manifest = prepared.manifest().clone();
    let input_dir = tmp.path().join("private_desktop_capture.capart");
    commit_directory(&mut session, &prepared, &input_dir).unwrap();

    // 1. validate succeeds with EXIT_OK.
    let (code, stdout, stderr) = run_cli(&["validate", input_dir.to_str().unwrap()]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"status\":\"ok\""));

    // 2. export-png exports rendered by default and src via --resource, refusing overwrite.
    let exp_png = tmp.path().join("exported.png");
    let (code, _, stderr) = run_cli(&[
        "export-png",
        input_dir.to_str().unwrap(),
        exp_png.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    let (code_dup, _, _) = run_cli(&[
        "export-png",
        input_dir.to_str().unwrap(),
        exp_png.to_str().unwrap(),
    ]);
    assert_eq!(code_dup, EXIT_ERROR);

    let exp_src = tmp.path().join("exported_src.png");
    let (code, _, stderr) = run_cli(&[
        "export-png",
        input_dir.to_str().unwrap(),
        exp_src.to_str().unwrap(),
        "--resource",
        "src",
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");

    // 3. share to PNG and share to .capart strip source, negative origin, hidden annotation & paths.
    let shared_png = tmp.path().join("shared.png");
    let (code, stdout, stderr) = run_cli(&[
        "share",
        input_dir.to_str().unwrap(),
        shared_png.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"format\":\"png\""));

    let shared_capart = tmp.path().join("shared.capart");
    let (code, stdout, stderr) = run_cli(&[
        "share",
        input_dir.to_str().unwrap(),
        shared_capart.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"kind\":\"flattened_share\""));

    let shared_m = validate_directory(&shared_capart, &budget, &Cancellation::default()).unwrap();
    assert_ne!(shared_m.artifact_id, input_manifest.artifact_id);
    assert_eq!(shared_m.crop, Rect::new(0, 0, 2, 2).unwrap());
    assert!(shared_m.source.is_none());
    assert!(shared_m.annotations.is_empty());
    let shared_manifest_raw = fs::read_to_string(shared_capart.join("manifest.json")).unwrap();
    assert!(!shared_manifest_raw.contains("secret-hidden-note"));
    assert!(!shared_manifest_raw.contains(&input_manifest.resources[0].sha256));
    assert!(!shared_manifest_raw.contains("private_desktop_capture"));

    // Visible layers must win over stale preview pixels, even when a
    // producer calls its obsolete recipe "flatten".
    let mut visible_m = input_manifest.clone();
    visible_m.annotations[0].visible = true;
    visible_m.annotations[0].fill = Some([255, 0, 0, 255]);
    visible_m.resources[1].derivation.as_mut().unwrap().recipe = "flatten".into();
    let write = |m: &sightparcel_artifact::Manifest| {
        fs::write(input_dir.join("manifest.json"), m.to_json_bytes().unwrap()).unwrap();
    };
    write(&visible_m);
    let visible = tmp.path().join("visible.png");
    let exported = tmp.path().join("visible-export.png");
    for (command, out) in [("share", &visible), ("export-image", &exported)] {
        let (code, _, stderr) =
            run_cli(&[command, input_dir.to_str().unwrap(), out.to_str().unwrap()]);
        assert_eq!(code, EXIT_OK, "{stderr}");
    }
    assert_eq!(fs::read(&visible).unwrap(), fs::read(&exported).unwrap());
    let png =
        sightparcel_artifact::import_png_file(&visible, &budget, &Cancellation::default()).unwrap();
    assert_eq!(png.pixels.bounds(), Rect::new(0, 0, 2, 2).unwrap());
    assert_eq!(png.pixels.sample(0, 0).unwrap(), [255, 0, 0, 255]);
    let flat = tmp.path().join("visible.capart");
    assert_eq!(
        run_cli(&["share", input_dir.to_str().unwrap(), flat.to_str().unwrap()]).0,
        0
    );
    let (doc, result) =
        read_resource_pixels(&flat, "rendered", &budget, &Cancellation::default()).unwrap();
    assert!(doc.annotations.is_empty() && doc.source.is_none() && doc.required_features.is_empty());
    assert_eq!(doc.resources.len(), 1);
    assert_eq!(result.bytes(), png.pixels.bytes());
    assert_ne!(doc.resources[0].sha256, input_manifest.resources[0].sha256);

    let refused = tmp.path().join("refused.png");
    for w in 1..16 {
        visible_m.annotations[0].stroke_width_16 = w;
        write(&visible_m);
        let (code, _, _) = run_cli(&[
            "share",
            input_dir.to_str().unwrap(),
            refused.to_str().unwrap(),
        ]);
        assert_eq!(code, 8);
        assert!(!refused.exists());
    }
    visible_m.annotations[0].stroke_width_16 = 16;
    visible_m.annotations[0].geometry = AnnotationGeometry::Redact(SubPixelRect {
        x_16: -160 * 16,
        y_16: -48 * 16,
        width_16: 16,
        height_16: 16,
    });
    visible_m.annotations[0].fill = None;
    write(&visible_m);
    assert_eq!(
        run_cli(&[
            "share",
            input_dir.to_str().unwrap(),
            refused.to_str().unwrap()
        ])
        .0,
        8
    );
    assert!(!refused.exists());

    // 5. Unknown required_features -> EXIT_UNSUPPORTED (8) when valid, EXIT_ERROR (1) when corrupted.
    let mut future_m = shared_m.clone();
    future_m.required_features = vec!["future-feature-v2".into()];
    fs::write(
        shared_capart.join("manifest.json"),
        future_m.to_json_bytes().unwrap(),
    )
    .unwrap();
    let (code, _, _) = run_cli(&["validate", shared_capart.to_str().unwrap()]);
    assert_eq!(code, EXIT_UNSUPPORTED);

    fs::remove_file(shared_capart.join("COMMITTED")).unwrap();
    let (code, _, _) = run_cli(&["validate", shared_capart.to_str().unwrap()]);
    assert_eq!(code, EXIT_ERROR);
}

#[cfg(unix)]
#[test]
fn cli_refuses_symlinks_on_import_validate_and_export() {
    use std::os::unix::fs::symlink;

    let tmp = TempDir::new("symlinks");
    let real_png = tmp.path().join("real.png");
    fs::write(
        &real_png,
        build_png(
            1,
            1,
            png::ColorType::Rgba,
            png::BitDepth::Eight,
            true,
            &[10, 20, 30, 255],
            &[],
        ),
    )
    .unwrap();
    let link_png = tmp.path().join("link.png");
    symlink(&real_png, &link_png).unwrap();
    let out_capart = tmp.path().join("from_link.capart");
    let (code, _, _) = run_cli(&[
        "import",
        link_png.to_str().unwrap(),
        out_capart.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_ERROR);
    assert!(!out_capart.exists());

    // Import real PNG, then symlink the resulting .capart and verify validate refuses it.
    let real_capart = tmp.path().join("real.capart");
    let (code, _, stderr) = run_cli(&[
        "import",
        real_png.to_str().unwrap(),
        real_capart.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    let link_capart = tmp.path().join("link.capart");
    symlink(&real_capart, &link_capart).unwrap();
    let (code, _, _) = run_cli(&["validate", link_capart.to_str().unwrap()]);
    assert_eq!(code, EXIT_ERROR);
}

#[test]
fn animated_input_and_excessive_render_work_publish_nothing() {
    let tmp = TempDir::new("budget");
    let input = tmp.path().join("input.png");
    let dir = tmp.path().join("input.capart");
    let out = tmp.path().join("share.png");
    let import = || run_cli(&["import", input.to_str().unwrap(), dir.to_str().unwrap()]).0;
    let png = build_png(
        1,
        1,
        png::ColorType::Rgba,
        png::BitDepth::Eight,
        true,
        &[0; 4],
        &[(b"acTL", &[0, 0, 0, 1, 0, 0, 0, 0])],
    );
    fs::write(&input, png).unwrap();
    assert_eq!(import(), 3);
    assert!(!dir.exists());
    let png = build_png(
        256,
        256,
        png::ColorType::Rgba,
        png::BitDepth::Eight,
        true,
        &vec![0; 256 * 256 * 4],
        &[],
    );
    fs::write(&input, png).unwrap();
    assert_eq!(import(), 0);
    let mut m = validate_directory(&dir, &Budget::default(), &Cancellation::default()).unwrap();
    m.required_features.push("annotations-1".into());
    m.annotations = (0..4096)
        .map(|order| Annotation {
            id: format!("a{order}"),
            order,
            visible: true,
            stroke_width_16: 16,
            color: [0, 20, 30, 60],
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            fill: Some([0, 20, 30, 60]),
            geometry: AnnotationGeometry::Rect(SubPixelRect {
                x_16: 0,
                y_16: 0,
                width_16: 4096,
                height_16: 4096,
            }),
        })
        .collect();
    fs::write(dir.join("manifest.json"), m.to_json_bytes().unwrap()).unwrap();
    let (code, _, stderr) = run_cli(&["share", dir.to_str().unwrap(), out.to_str().unwrap()]);
    assert_eq!(code, 4, "{stderr}");
    assert!(!out.exists());
}

#[test]
fn composite_export_preserves_pixels_but_share_strips_the_map() {
    use sightparcel_core::display::{Color, Display, Frame, Plan, Resampling, Rotation, Scale};
    use sightparcel_core::frame_timing::{FrameTime, Policy, Update};
    let tmp = TempDir::new("composite");
    let dir = tmp.path().join("source.capart");
    let output = tmp.path().join("output.png");
    let share = tmp.path().join("share.capart");
    let budget = Budget::default();
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let display = |x| Display {
        logical: Rect::new(x, -2, 1, 1).unwrap(),
        scale: Scale::new(1, 1).unwrap(),
        rotation: Rotation::R0,
    };
    let plan = Plan::new(
        &cap,
        &[display(-1), display(0)],
        Rect::new(-1, -2, 2, 1).unwrap(),
        Resampling::None,
    )
    .unwrap();
    let frames = plan
        .required_inputs()
        .iter()
        .map(|&(index, bounds)| Frame {
            capture: cap.clone(),
            index,
            color: Color::VerifiedSrgb,
            pixels: Pixels::from_rgba(
                &budget,
                bounds,
                4,
                &[index as u8, 20, 30, 255],
                cap.cancellation(),
            )
            .unwrap(),
            time: FrameTime {
                start: 0,
                end: 1,
                stamp: None,
                update: Update::Static,
            },
        })
        .collect();
    let selection = plan.compose(&session, frames, Policy::StaticOnly).unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Composite {
            artifact_id: UuidV4::from_random_bytes([1; 16]),
            revision_id: UuidV4::from_random_bytes([2; 16]),
            selection: &selection,
        },
    )
    .unwrap();
    commit_directory(&mut session, &prepared, &dir).unwrap();
    let input = dir.to_str().unwrap();
    assert_eq!(run_cli(&["validate", input]).0, EXIT_OK);
    for (command, path) in [("export-image", &output), ("share", &share)] {
        let (code, _, err) = run_cli(&[command, input, path.to_str().unwrap()]);
        assert_eq!(code, EXIT_OK, "{err}");
    }
    let (manifest, flat) =
        sightparcel_artifact::read_canvas(&share, &budget, &Cancellation::default()).unwrap();
    assert_eq!(manifest.kind, ArtifactKind::FlattenedShare);
    assert!(manifest.source.is_none() && manifest.required_features.is_empty());
    assert!(!fs::read_to_string(share.join("manifest.json"))
        .unwrap()
        .contains("composite"));
    assert_eq!(flat.bytes(), &[0, 20, 30, 255, 1, 20, 30, 255]);
    assert_eq!(
        fs::read(output).unwrap(),
        fs::read(share.join(&manifest.resources[0].path)).unwrap()
    );
}

#[test]
fn scroll_export_preserves_pixels_and_share_strips_scroll_metadata() {
    use sightparcel_artifact::ScrollMetadata;
    use sightparcel_core::{StitchConfig, Stitcher};

    let tmp = TempDir::new("scroll-cli");
    let dir = tmp.path().join("stitched.capart");
    let output = tmp.path().join("stitched.png");
    let share = tmp.path().join("shared.capart");
    let budget = Budget::default();
    let cancel = Cancellation::default();

    let (w, view_h, doc_h) = (64usize, 48usize, 96usize);
    let mut doc = vec![0u8; w * doc_h * 4];
    for y in 0..doc_h {
        for x in 0..w {
            let i = (y * w + x) * 4;
            doc[i..i + 4].copy_from_slice(&[
                ((y * 19 + x * 3) & 0xFF) as u8,
                ((y * 11) ^ (x * 7)) as u8,
                ((y + 40) & 0xFF) as u8,
                255,
            ]);
        }
    }
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut st = Stitcher::new(budget.clone(), w as u32, view_h as u32, cfg).unwrap();
    for &off in &[0usize, 24, 48] {
        st.feed_rgba(w * 4, &doc[off * w * 4..(off + view_h) * w * 4], &cancel)
            .unwrap();
    }
    let segs = st.finish(&cancel).unwrap();
    let seg = &segs[0];

    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Scroll {
            artifact_id: UuidV4::from_random_bytes([7; 16]),
            revision_id: UuidV4::from_random_bytes([8; 16]),
            source_pixels: &seg.pixels,
            conversion_confidence: ConversionConfidence::Verified,
            scroll: ScrollMetadata::from_segment(seg),
            crop: seg.pixels.bounds(),
            annotations: vec![],
            masks: vec![],
        },
    )
    .unwrap();
    commit_directory(&mut session, &prepared, &dir).unwrap();

    let input = dir.to_str().unwrap();
    assert_eq!(run_cli(&["validate", input]).0, EXIT_OK);
    for (command, path) in [("export-image", &output), ("share", &share)] {
        let (code, _, err) = run_cli(&[command, input, path.to_str().unwrap()]);
        assert_eq!(code, EXIT_OK, "{err}");
    }
    let (manifest, flat) = sightparcel_artifact::read_canvas(&share, &budget, &cancel).unwrap();
    assert_eq!(manifest.kind, ArtifactKind::FlattenedShare);
    assert!(manifest.source.is_none() && manifest.required_features.is_empty());
    assert!(!fs::read_to_string(share.join("manifest.json"))
        .unwrap()
        .contains("scroll"));
    assert_eq!(flat.bytes(), doc.as_slice());
    assert_eq!(
        fs::read(output).unwrap(),
        fs::read(share.join(&manifest.resources[0].path)).unwrap()
    );
}

#[test]
fn ux04_export_share_and_readback_keep_new_annotation_pixels() {
    use sightparcel_artifact::{
        import_png_file, read_canvas_with_masks, render_directory, MaskResourceSpec,
    };
    let tmp = TempDir::new("ux04");
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let src_frame = Rect::new(0, 0, 16, 16).unwrap();
    let src_rgba = [30u8, 60, 90, 255].repeat(256);
    let src = Pixels::from_rgba(&budget, src_frame, 64, &src_rgba, &cancel).unwrap();
    let mask_rgba = [255u8, 255, 255, 255].repeat(16);
    let mask = Pixels::from_rgba(
        &Budget::default(),
        Rect::new(0, 0, 4, 4).unwrap(),
        16,
        &mask_rgba,
        &cancel,
    )
    .unwrap();
    let ann = vec![
        Annotation {
            id: "a-ellipse".into(),
            order: 0,
            visible: true,
            fill: Some([255, 255, 0, 128]),
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [255, 0, 0, 255],
            geometry: AnnotationGeometry::Ellipse(SubPixelRect {
                x_16: 16,
                y_16: 16,
                width_16: 96,
                height_16: 96,
            }),
        },
        Annotation {
            id: "a-mosaic".into(),
            order: 1,
            visible: true,
            fill: None,
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [255, 255, 255, 255],
            geometry: AnnotationGeometry::Mosaic {
                rect: SubPixelRect {
                    x_16: 0,
                    y_16: 128,
                    width_16: 128,
                    height_16: 128,
                },
                block_size_px: 8,
            },
        },
        Annotation {
            id: "a-step".into(),
            order: 2,
            visible: true,
            fill: None,
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [0, 128, 255, 255],
            geometry: AnnotationGeometry::Step {
                rect: SubPixelRect {
                    x_16: 16,
                    y_16: 160,
                    width_16: 64,
                    height_16: 64,
                },
                number: 1,
            },
        },
        Annotation {
            id: "a-highlight".into(),
            order: 3,
            visible: true,
            fill: Some([0, 255, 255, 80]),
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [0, 255, 255, 160],
            geometry: AnnotationGeometry::Highlight(SubPixelRect {
                x_16: 128,
                y_16: 32,
                width_16: 96,
                height_16: 96,
            }),
        },
        Annotation {
            id: "a-text".into(),
            order: 4,
            visible: true,
            fill: None,
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [255, 0, 255, 255],
            geometry: AnnotationGeometry::Text {
                rect: SubPixelRect {
                    x_16: 128,
                    y_16: 160,
                    width_16: 64,
                    height_16: 64,
                },
                text: "验收文本".into(),
                font_size_16: 320,
                mask_resource_id: "mask-text".into(),
            },
        },
    ];
    let capart = tmp.path().join("ux04.capart");
    let mut session = Session::default();
    let ticket = session.acquire().unwrap();
    session.acquired(&ticket).unwrap();
    let op = session.prepare(&ticket).unwrap();
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x51; 16]),
            revision_id: UuidV4::from_random_bytes([0x52; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::Verified,
            crop: src_frame,
            annotations: ann,
            masks: vec![MaskResourceSpec {
                id: "mask-text".into(),
                pixels: &mask,
            }],
            derived: vec![],
        },
    )
    .unwrap();
    commit_directory(&mut session, &prepared, &capart).unwrap();
    let (_, expected) = render_directory(&capart, &budget, &cancel).unwrap();

    // CLI export-image decodes mask-backed text and all new layers identically.
    let png = tmp.path().join("ux04.png");
    let (code, _, stderr) = run_cli(&[
        "export-image",
        capart.to_str().unwrap(),
        png.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    let imported = import_png_file(&png, &budget, &cancel).unwrap();
    assert_eq!(imported.pixels.bounds(), expected.bounds());
    assert_eq!(imported.pixels.bytes(), expected.bytes());
    assert_ne!(imported.pixels.sample(8, 8).unwrap(), [30, 60, 90, 255]);
    assert_eq!(imported.pixels.sample(8, 10).unwrap(), [255, 0, 255, 255]);

    // CLI share to a flattened directory carries rendered pixels only, no mask/text/source.
    let shared = tmp.path().join("ux04-share.capart");
    let (code, stdout, stderr) =
        run_cli(&["share", capart.to_str().unwrap(), shared.to_str().unwrap()]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    assert!(stdout.contains("\"kind\":\"flattened_share\""));
    let shared_manifest = validate_directory(&shared, &budget, &cancel).unwrap();
    assert_eq!(shared_manifest.resources.len(), 1);
    assert_eq!(shared_manifest.resources[0].role, ResourceRole::Rendered);
    assert!(shared_manifest.source.is_none() && shared_manifest.annotations.is_empty());
    let raw_manifest = fs::read_to_string(shared.join("manifest.json")).unwrap();
    assert!(!raw_manifest.contains("验收文本"));
    assert!(!raw_manifest.contains("mask-text"));
    let (_, share_pixels) = render_directory(&shared, &budget, &cancel).unwrap();
    assert_eq!(share_pixels.bytes(), expected.bytes());

    // CLI share PNG is pixel-identical too.
    let shared_png = tmp.path().join("ux04-share.png");
    let (code, _, stderr) = run_cli(&[
        "share",
        capart.to_str().unwrap(),
        shared_png.to_str().unwrap(),
    ]);
    assert_eq!(code, EXIT_OK, "stderr: {stderr}");
    let shared_png_import = import_png_file(&shared_png, &budget, &cancel).unwrap();
    assert_eq!(shared_png_import.pixels.bytes(), expected.bytes());

    // Read back through artifact API also sees the mask resource.
    let (m, _, masks) = read_canvas_with_masks(&capart, &budget, &cancel).unwrap();
    assert!(m.required_features.contains(&"annotations-2".to_string()));
    assert_eq!(masks.len(), 1);
    drop((
        src,
        mask,
        masks,
        expected,
        share_pixels,
        imported,
        shared_png_import,
    ));
    drop(prepared);
    drop(session);
    assert_eq!(budget.used(), 0);
}
