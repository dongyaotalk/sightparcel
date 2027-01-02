#![forbid(unsafe_code)]
#![cfg(feature = "directory")]

use sha2::{Digest, Sha256};
use sightparcel_artifact::{
    commit_directory, prepare_directory, read_resource_pixels, validate_directory, Annotation,
    AnnotationGeometry, ArtifactKind, ArtifactSpec, ConversionConfidence, DerivedResourceSpec,
    Error, Manifest, ResourceRole, SubPixelPoint, SubPixelRect, UuidV4, MAX_MANIFEST_BYTES,
};
use sightparcel_core::{
    Budget, Cancellation, Delivery, Error as CoreError, Outcome, Phase, Pixels, Rect, Session,
};
use std::{
    fs,
    hash::{BuildHasher, RandomState},
    io,
    path::{Path, PathBuf},
};

struct TempRoot(PathBuf);

impl TempRoot {
    fn new(label: &str) -> Self {
        let suffix = RandomState::new().hash_one((std::process::id(), label));
        let path = std::env::temp_dir().join(format!("sightparcel-t03-{label}-{suffix:016x}"));
        fs::create_dir(&path).unwrap();
        Self(path)
    }

    fn path(&self) -> &Path {
        &self.0
    }
}

impl Drop for TempRoot {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn sample_pixels(budget: &Budget, bounds: Rect, rgba: &[u8]) -> Pixels {
    Pixels::from_rgba(
        budget,
        bounds,
        bounds.width() as usize * 4,
        rgba,
        &Cancellation::default(),
    )
    .unwrap()
}

fn write_editable(target: &Path, budget: &Budget) -> (Manifest, Pixels, Pixels) {
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    let src_bounds = Rect::new(-10, -4, 4, 4).unwrap();
    let mut src_rgba = vec![0u8; 4 * 4 * 4];
    for (i, px) in src_rgba.as_chunks_mut::<4>().0.iter_mut().enumerate() {
        px.copy_from_slice(&[(i * 15) as u8, 100, 200, if i == 0 { 0 } else { 255 }]);
    }
    let src = sample_pixels(budget, src_bounds, &src_rgba);
    let crop = Rect::new(-9, -3, 2, 2).unwrap();
    let cropped = src.crop(crop, cap.cancellation()).unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let annotations = vec![
        Annotation {
            id: "ann-rect".into(),
            order: 0,
            visible: true,
            fill: None,
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 32,
            color: [255, 0, 0, 255],
            geometry: AnnotationGeometry::Rect(SubPixelRect {
                x_16: -10 * 16 + 4,
                y_16: -4 * 16 + 8,
                width_16: 32,
                height_16: 24,
            }),
        },
        Annotation {
            id: "ann-hidden-arrow".into(),
            order: 1,
            visible: false,
            fill: None,
            cap: sightparcel_core::Cap::Round,
            join: sightparcel_core::Join::Round,
            stroke_width_16: 16,
            color: [0, 0, 0, 0],
            geometry: AnnotationGeometry::Arrow {
                start: SubPixelPoint {
                    x_16: -10 * 16,
                    y_16: -4 * 16,
                },
                end: SubPixelPoint {
                    x_16: -6 * 16,
                    y_16: 0,
                },
            },
        },
    ];
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x11; 16]),
            revision_id: UuidV4::from_random_bytes([0x22; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::AssumedSrgb,
            crop,
            annotations,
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
    let manifest = prepared.manifest().clone();
    commit_directory(&mut session, &prepared, target).unwrap();
    assert_eq!(
        session.phase(),
        Phase::Finished(Outcome::Committed(Delivery::Success))
    );
    (manifest, src, cropped)
}

#[test]
fn editable_and_flattened_share_round_trip_and_identity_rules() {
    let tmp = TempRoot::new("roundtrip");
    let budget = Budget::default();
    let editable_dir = tmp.path().join("edit.capart");
    let (written, src, cropped) = write_editable(&editable_dir, &budget);

    // Exact directory layout: COMMITTED (0 bytes), manifest.json, resources/<sha256>.png
    assert_eq!(
        fs::metadata(editable_dir.join("COMMITTED")).unwrap().len(),
        0
    );
    let validated = validate_directory(&editable_dir, &budget, &Cancellation::default()).unwrap();
    assert_eq!(validated, written);
    assert_eq!(validated.kind, ArtifactKind::Editable);

    let (_, read_src) =
        read_resource_pixels(&editable_dir, "src", &budget, &Cancellation::default()).unwrap();
    assert_eq!(read_src.bounds(), src.bounds());
    assert_eq!(read_src.bytes(), src.bytes());

    let (_, read_rend) =
        read_resource_pixels(&editable_dir, "rendered", &budget, &Cancellation::default()).unwrap();
    assert_eq!(read_rend.bounds(), cropped.bounds());
    assert_eq!(read_rend.bytes(), cropped.bytes());

    // Advance revision increments revision and preserves artifact_id; branch starts new history at 1.
    let next = validated
        .advance_revision(
            UuidV4::from_random_bytes([0x33; 16]),
            validated.crop,
            validated.annotations.clone(),
            validated.resources.clone(),
        )
        .unwrap();
    assert_eq!(next.artifact_id, validated.artifact_id);
    assert_eq!(next.revision, 2);
    assert_eq!(next.resources[1].derivation.as_ref().unwrap().revision, 2);

    let branch = next
        .branch_history(
            UuidV4::from_random_bytes([0x44; 16]),
            UuidV4::from_random_bytes([0x55; 16]),
        )
        .unwrap();
    assert_ne!(branch.artifact_id, next.artifact_id);
    assert_eq!(branch.revision, 1);
    assert_eq!(branch.resources[1].derivation.as_ref().unwrap().revision, 1);

    // Flattened share carries only rendered pixels at (0,0), no source, no annotations.
    let share_dir = tmp.path().join("share.capart");
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let share_prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::FlattenedShare {
            artifact_id: UuidV4::from_random_bytes([0x66; 16]),
            revision_id: UuidV4::from_random_bytes([0x77; 16]),
            revision: 1,
            required_features: vec![],
            rendered_id: "rendered".into(),
            rendered_pixels: &cropped,
        },
    )
    .unwrap();
    commit_directory(&mut session, &share_prepared, &share_dir).unwrap();
    let share_validated =
        validate_directory(&share_dir, &budget, &Cancellation::default()).unwrap();
    assert_eq!(share_validated.kind, ArtifactKind::FlattenedShare);
    assert!(share_validated.source.is_none());
    assert!(share_validated.annotations.is_empty());
    assert_eq!(share_validated.resources.len(), 1);
    assert_eq!(share_validated.crop, Rect::new(0, 0, 2, 2).unwrap());

    // Exclusive reservation refuses existing destination without modifying it.
    let mut s2 = Session::default();
    let cap2 = s2.acquire().unwrap();
    s2.acquired(&cap2).unwrap();
    let op2 = s2.prepare(&cap2).unwrap();
    let dup = prepare_directory(
        &mut s2,
        &op2,
        ArtifactSpec::FlattenedShare {
            artifact_id: UuidV4::from_random_bytes([0x88; 16]),
            revision_id: UuidV4::from_random_bytes([0x99; 16]),
            revision: 1,
            required_features: vec![],
            rendered_id: "rendered".into(),
            rendered_pixels: &cropped,
        },
    )
    .unwrap();
    assert!(matches!(
        commit_directory(&mut s2, &dup, &share_dir),
        Err(Error::Io(e)) if e.kind() == io::ErrorKind::AlreadyExists
    ));
    assert_eq!(
        validate_directory(&share_dir, &budget, &Cancellation::default()).unwrap(),
        share_validated
    );

    drop((src, cropped, read_src, read_rend, share_prepared, dup));
    assert_eq!(budget.used(), 0);
}

#[test]
fn rejects_uncommitted_nonempty_marker_extra_and_orphan_files() {
    let tmp = TempRoot::new("uncommitted");
    let budget = Budget::default();
    let dir = tmp.path().join("sample.capart");
    let (manifest, _, _) = write_editable(&dir, &budget);

    // Non-empty COMMITTED marker rejected.
    fs::write(dir.join("COMMITTED"), b"x").unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::UncommittedDirectory)
    ));

    // Missing COMMITTED marker rejected.
    fs::remove_file(dir.join("COMMITTED")).unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::UncommittedDirectory)
    ));

    // Restore empty COMMITTED, add unexpected root entry -> rejected.
    fs::write(dir.join("COMMITTED"), b"").unwrap();
    fs::write(dir.join("extra.txt"), b"leak").unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::InvalidDirectory(_))
    ));
    fs::remove_file(dir.join("extra.txt")).unwrap();

    // Add orphan resource PNG -> rejected.
    let orphan = dir
        .join("resources")
        .join(format!("{}.png", "0".repeat(64)));
    fs::write(&orphan, b"orphan").unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::ResourceMismatch)
    ));
    fs::remove_file(&orphan).unwrap();

    // Corrupt a resource byte while keeping length -> SHA-256 mismatch.
    let res_path = dir.join(&manifest.resources[0].path);
    let mut bytes = fs::read(&res_path).unwrap();
    bytes[0] ^= 0xff;
    fs::write(&res_path, &bytes).unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::ResourceMismatch)
    ));
}

#[cfg(unix)]
#[test]
fn rejects_symlinks_on_root_resources_manifest_and_committed() {
    use std::os::unix::fs::symlink;

    let tmp = TempRoot::new("symlinks");
    let budget = Budget::default();
    let real_dir = tmp.path().join("real.capart");
    let (manifest, _, _) = write_editable(&real_dir, &budget);

    // 1. Symlinked root .capart directory.
    let linked_root = tmp.path().join("link.capart");
    symlink(&real_dir, &linked_root).unwrap();
    assert!(matches!(
        validate_directory(&linked_root, &budget, &Cancellation::default()),
        Err(Error::LinkNotAllowed)
    ));

    // 2. Symlinked COMMITTED file.
    let outside_empty = tmp.path().join("empty");
    fs::write(&outside_empty, b"").unwrap();
    fs::remove_file(real_dir.join("COMMITTED")).unwrap();
    symlink(&outside_empty, real_dir.join("COMMITTED")).unwrap();
    assert!(matches!(
        validate_directory(&real_dir, &budget, &Cancellation::default()),
        Err(Error::LinkNotAllowed)
    ));
    fs::remove_file(real_dir.join("COMMITTED")).unwrap();
    fs::write(real_dir.join("COMMITTED"), b"").unwrap();

    // 3. Symlinked manifest.json.
    let outside_manifest = tmp.path().join("manifest.json");
    fs::copy(real_dir.join("manifest.json"), &outside_manifest).unwrap();
    fs::remove_file(real_dir.join("manifest.json")).unwrap();
    symlink(&outside_manifest, real_dir.join("manifest.json")).unwrap();
    assert!(matches!(
        validate_directory(&real_dir, &budget, &Cancellation::default()),
        Err(Error::LinkNotAllowed)
    ));
    fs::remove_file(real_dir.join("manifest.json")).unwrap();
    fs::copy(&outside_manifest, real_dir.join("manifest.json")).unwrap();

    // 4. Symlinked resource PNG.
    let res_rel = &manifest.resources[0].path;
    let outside_png = tmp.path().join("outside.png");
    fs::copy(real_dir.join(res_rel), &outside_png).unwrap();
    fs::remove_file(real_dir.join(res_rel)).unwrap();
    symlink(&outside_png, real_dir.join(res_rel)).unwrap();
    assert!(matches!(
        validate_directory(&real_dir, &budget, &Cancellation::default()),
        Err(Error::LinkNotAllowed)
    ));
    fs::remove_file(real_dir.join(res_rel)).unwrap();
    fs::copy(&outside_png, real_dir.join(res_rel)).unwrap();

    // 5. Symlinked resources directory.
    let outside_res = tmp.path().join("outside_resources");
    fs::rename(real_dir.join("resources"), &outside_res).unwrap();
    symlink(&outside_res, real_dir.join("resources")).unwrap();
    assert!(matches!(
        validate_directory(&real_dir, &budget, &Cancellation::default()),
        Err(Error::LinkNotAllowed)
    ));
}

#[test]
fn rejects_zero_alpha_rgb_leakage_in_png_resource() {
    let tmp = TempRoot::new("leak-alpha");
    let budget = Budget::default();
    let dir = tmp.path().join("alpha.capart");
    let (mut manifest, _, _) = write_editable(&dir, &budget);

    // Craft a valid PNG containing non-zero RGB under alpha == 0.
    let mut leaked_png = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut leaked_png, 2, 2);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        enc.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
        enc.set_deflate_compression(png::DeflateCompression::Level(1));
        enc.set_filter(png::Filter::NoFilter);
        let mut writer = enc.write_header().unwrap();
        writer
            .write_image_data(&[
                99, 88, 77, 0, // leaked RGB under zero alpha
                1, 2, 3, 255, 4, 5, 6, 255, 7, 8, 9, 255,
            ])
            .unwrap();
    }
    let old_rel = manifest.resources[1].path.clone();
    fs::remove_file(dir.join(&old_rel)).unwrap();
    let mut hasher = Sha256::new();
    hasher.update(&leaked_png);
    let new_hash = format!("{:x}", hasher.finalize());
    manifest.resources[1].sha256 = new_hash.clone();
    manifest.resources[1].path = format!("resources/{new_hash}.png");
    manifest.resources[1].byte_length = leaked_png.len() as u64;
    fs::write(dir.join(&manifest.resources[1].path), &leaked_png).unwrap();
    fs::write(dir.join("manifest.json"), manifest.to_json_bytes().unwrap()).unwrap();

    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::InvalidPng)
    ));
}

#[test]
fn validates_structure_and_hashes_before_unsupported_required_features() {
    let tmp = TempRoot::new("features-order");
    let budget = Budget::default();
    let dir = tmp.path().join("future.capart");
    let (mut manifest, _, _) = write_editable(&dir, &budget);

    // Valid directory + valid manifest with unknown required feature -> UnsupportedFeature.
    manifest.required_features.push("offline-ocr-v1".into());
    fs::write(dir.join("manifest.json"), manifest.to_json_bytes().unwrap()).unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::UnsupportedFeature(ref f)) if f == "offline-ocr-v1"
    ));

    // Break a resource hash while keeping required_features -> MUST report ResourceMismatch, NOT UnsupportedFeature!
    let res_path = dir.join(&manifest.resources[0].path);
    let mut bytes = fs::read(&res_path).unwrap();
    bytes[5] ^= 0xff;
    fs::write(&res_path, &bytes).unwrap();
    assert!(matches!(
        validate_directory(&dir, &budget, &Cancellation::default()),
        Err(Error::ResourceMismatch)
    ));
}

#[test]
fn rejects_manifest_semantic_cycles_stale_derivations_leakage_and_limits() {
    let budget = Budget::default();
    let tmp = TempRoot::new("semantics");
    let dir = tmp.path().join("base.capart");
    let (base, _, _) = write_editable(&dir, &budget);

    // 1. Stale derivation revision.
    let mut stale = base.clone();
    stale.resources[1].derivation.as_mut().unwrap().revision = 99;
    assert!(matches!(
        stale.validate_semantics(),
        Err(Error::StaleDerivation)
    ));

    // 2. Derivation cycle (A -> B -> A).
    let mut cyclic = base.clone();
    let mut b_res = cyclic.resources[1].clone();
    b_res.id = "derived-b".into();
    b_res.role = ResourceRole::Derived;
    b_res.derivation.as_mut().unwrap().inputs = vec!["rendered".into()];
    cyclic.resources[1].derivation.as_mut().unwrap().inputs = vec!["derived-b".into()];
    cyclic.resources.push(b_res);
    assert!(matches!(
        cyclic.validate_semantics(),
        Err(Error::DerivationCycle)
    ));

    // 3. Duplicate resource id conflict.
    let mut dup_id = base.clone();
    let dup = dup_id.resources[1].clone();
    dup_id.resources.push(dup);
    assert!(matches!(
        dup_id.validate_semantics(),
        Err(Error::ResourceConflict)
    ));

    // 4. Missing derivation reference.
    let mut missing = base.clone();
    missing.resources[1].derivation.as_mut().unwrap().inputs = vec!["nonexistent".into()];
    assert!(matches!(
        missing.validate_semantics(),
        Err(Error::InvalidReference)
    ));

    // 5. Crop outside source bounds.
    let mut bad_crop = base.clone();
    bad_crop.crop = Rect::new(-11, -4, 2, 2).unwrap();
    assert!(matches!(
        bad_crop.validate_semantics(),
        Err(Error::InvalidManifest(_))
    ));

    // 6. Annotation 1/16 pixel geometry outside source bounds.
    let mut bad_ann = base.clone();
    bad_ann.annotations[0].geometry = AnnotationGeometry::Rect(SubPixelRect {
        x_16: -10 * 16 - 1,
        y_16: -4 * 16,
        width_16: 16,
        height_16: 16,
    });
    assert!(matches!(
        bad_ann.validate_semantics(),
        Err(Error::InvalidManifest(_))
    ));

    // 7. FlattenedShare retaining source or annotations or non-zero origin is rejected.
    let mut leaky = base.clone();
    leaky.kind = ArtifactKind::FlattenedShare;
    assert!(matches!(
        leaky.validate_semantics(),
        Err(Error::InvalidManifest(_))
    ));

    // 8. Manifest > 2 MiB rejected before parsing.
    let huge = vec![b' '; MAX_MANIFEST_BYTES + 1];
    assert!(matches!(
        Manifest::parse_and_validate(&huge, &budget),
        Err(Error::InvalidManifest(_))
    ));

    // 9. Tight budget fails validation without leaking budget reservation.
    let tiny = Budget::new(32).unwrap();
    assert!(matches!(
        validate_directory(&dir, &tiny, &Cancellation::default()),
        Err(Error::Core(CoreError::BudgetExceeded))
    ));
    assert_eq!(tiny.used(), 0);
}

#[test]
fn revisions_preserve_source_bytes_and_fork_without_overwriting() {
    use sightparcel_artifact::{prepare_revision, render_directory, Revision};
    let root = TempRoot::new("revisions");
    let b = Budget::default();
    let cancel = Cancellation::default();
    let original = root.path().join("v1.capart");
    let (m, _, _) = write_editable(&original, &b);
    assert_eq!(m.required_features, ["annotations-1"]);
    let src_path = &m.resources[0].path;
    let original_bytes = fs::read(original.join(src_path)).unwrap();
    let old = fs::read(original.join("manifest.json")).unwrap();
    let mut changes = m.annotations.clone();
    let start = SubPixelPoint {
        x_16: -160,
        y_16: -64,
    };
    let end = SubPixelPoint { x_16: -96, y_16: 0 };
    changes[0].geometry = AnnotationGeometry::Pen(vec![start, end]);
    changes[1].geometry = AnnotationGeometry::Line { start, end };
    let mut ids = std::collections::BTreeSet::new();
    for i in 1..=3 {
        let dest = root.path().join(format!("copy{i}.capart"));
        let mut session = Session::default();
        let ticket = session.acquire().unwrap();
        session.acquired(&ticket).unwrap();
        let op = session.prepare(&ticket).unwrap();
        let next = Revision {
            id: UuidV4::from_random_bytes([i; 16]),
            branch: (i == 3).then(|| UuidV4::from_random_bytes([99; 16])),
            crop: m.crop,
            annotations: changes.clone(),
        };
        let prepared = prepare_revision(&mut session, &op, &original, &m, next, &b).unwrap();
        commit_directory(&mut session, &prepared, &dest).unwrap();
        let (edited, px) = render_directory(&dest, &b, &cancel).unwrap();
        assert!(ids.insert(edited.revision_id.clone()));
        assert_eq!(edited.revision, if i == 3 { 1 } else { 2 });
        assert_eq!(edited.artifact_id == m.artifact_id, i != 3);
        assert_eq!(edited.annotations, changes);
        assert_eq!(edited.resources, &m.resources[..1]);
        assert_eq!(fs::read(dest.join(src_path)).unwrap(), original_bytes);
        assert_eq!(fs::read(original.join("manifest.json")).unwrap(), old);
        assert_eq!(px.bounds().x(), 0);
        assert!(dest.join("COMMITTED").is_file());
    }
    let mut bad = m.clone();
    bad.required_features.clear();
    assert!(bad.validate_semantics().is_err());
    for width in [0, 1, 15, 16, 4096, 4097] {
        let mut candidate = m.clone();
        candidate.annotations[0].stroke_width_16 = width;
        assert_eq!(
            candidate.validate_semantics().is_ok(),
            (1..=4096).contains(&width)
        );
        assert_eq!(
            candidate.validate_supported_features().is_ok(),
            (16..=4096).contains(&width)
        );
    }
}

fn write_composite(dir: &Path, b: &Budget) -> Manifest {
    use sightparcel_core::display::{Color, Display, Frame, Plan, Resampling, Rotation, Scale};
    use sightparcel_core::frame_timing::{FrameTime, Policy, Update};
    let mut session = Session::default();
    let capture = session.acquire().unwrap();
    let displays = [
        Display {
            logical: Rect::new(-251, -9, 1, 1).unwrap(),
            scale: Scale::new(1, 1).unwrap(),
            rotation: Rotation::R0,
        },
        Display {
            logical: Rect::new(-249, -9, 1, 1).unwrap(),
            scale: Scale::new(2, 1).unwrap(),
            rotation: Rotation::R90,
        },
    ];
    let plan = Plan::new(
        &capture,
        &displays,
        Rect::new(-251, -9, 3, 1).unwrap(),
        Resampling::Nearest,
    )
    .unwrap();
    let frames = plan
        .required_inputs()
        .iter()
        .map(|&(index, bounds)| Frame {
            capture: capture.clone(),
            index,
            pixels: sample_pixels(
                b,
                bounds,
                &[index as u8 + 1, 2, 3, 255].repeat(bounds.rgba_len().unwrap() / 4),
            ),
            color: if index == 0 {
                Color::AssumedSrgb
            } else {
                Color::VerifiedSrgb
            },
            time: FrameTime {
                start: 12003450,
                end: 12003456,
                stamp: None,
                update: Update::Static,
            },
        })
        .collect();
    let selection = plan.compose(&session, frames, Policy::default()).unwrap();
    let spec = || ArtifactSpec::Composite {
        artifact_id: UuidV4::from_random_bytes([1; 16]),
        revision_id: UuidV4::from_random_bytes([2; 16]),
        selection: &selection,
    };
    let mut other = Session::default();
    let unrelated = other.acquire().unwrap();
    other.acquired(&unrelated).unwrap();
    let wrong_op = other.prepare(&unrelated).unwrap();
    assert!(matches!(
        prepare_directory(&mut other, &wrong_op, spec()),
        Err(Error::Core(CoreError::Stale))
    ));
    session.acquired(&capture).unwrap();
    let op = session.prepare(&capture).unwrap();
    let prepared = prepare_directory(&mut session, &op, spec()).unwrap();
    commit_directory(&mut session, &prepared, dir).unwrap();
    prepared.manifest().clone()
}

#[test]
fn composite_preserves_local_map_and_gap_through_revision() {
    use sightparcel_artifact::{prepare_revision, read_canvas, Revision};
    let root = TempRoot::new("composite");
    let dir = root.path().join("orig.capart");
    let b = Budget::default();
    let m = write_composite(&dir, &b);
    let (loaded, pixels) = read_canvas(&dir, &b, &Cancellation::default()).unwrap();
    assert_eq!(m, loaded);
    assert_eq!(m.required_features, ["composite-1"]);
    assert_eq!(
        m.source.as_ref().unwrap().conversion_confidence,
        ConversionConfidence::AssumedSrgb
    );
    assert_eq!(pixels.bounds(), Rect::new(0, 0, 6, 2).unwrap());
    assert_eq!(pixels.sample(2, 1).unwrap(), [0; 4]);
    assert_eq!(pixels.sample(4, 1).unwrap(), [2, 2, 3, 255]);
    let bytes = fs::read_to_string(dir.join("manifest.json")).unwrap();
    for forbidden in [
        "-251",
        "-249",
        "1200345",
        "epoch",
        "generation",
        "display_id",
    ] {
        assert!(!bytes.contains(forbidden));
    }
    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let next = Revision {
        id: UuidV4::from_random_bytes([3; 16]),
        branch: None,
        crop: Rect::new(1, 0, 4, 1).unwrap(),
        annotations: vec![],
    };
    let revision = prepare_revision(&mut session, &op, &dir, &m, next, &b).unwrap();
    let output = root.path().join("revision.capart");
    commit_directory(&mut session, &revision, &output).unwrap();
    let new = validate_directory(&output, &b, &Cancellation::default()).unwrap();
    assert_eq!(new.source, m.source);
    assert_eq!(new.required_features, m.required_features);
    assert_eq!(new.resources[0].sha256, m.resources[0].sha256);
}

#[test]
fn composite_rejects_bad_declarations_and_pixels_in_claimed_gap() {
    let root = TempRoot::new("bad-map");
    let dir = root.path().join("orig.capart");
    let b = Budget::default();
    let mut m = write_composite(&dir, &b);
    let json = fs::read_to_string(dir.join("manifest.json")).unwrap();
    for (before, after) in [
        ("\"composite-1\"", ""),
        ("\"index\":1", "\"index\":0"),
        ("\"index\":0", "\"index\":0,\"hardware_id\":67"),
        ("\"rotation\":90", "\"rotation\":45"),
        ("\"scale_den\":1", "\"scale_den\":0"),
        ("\"nearest\"", "\"none\""),
        ("\"nearest\"", "\"unknown\""),
        ("\"resampled_composite\"", "\"same_density_composite\""),
        ("\"x\":4", "\"x\":1"),
        ("\"x\":4", "\"x\":5"),
    ] {
        let bad = json.replacen(before, after, 1);
        assert_ne!(bad, json);
        assert!(
            matches!(
                Manifest::parse_and_validate(bad.as_bytes(), &b),
                Err(Error::InvalidManifest(_))
            ),
            "{before} -> {after}"
        );
    }
    // Move a segment into the gap. Geometry and PNG hashes are still valid,
    // but the newly uncovered right column actually contains opaque pixels.
    let map = m.source.as_mut().unwrap().composite.as_mut().unwrap();
    map.segments[1].dest = Rect::new(3, 0, 2, 2).unwrap();
    m.required_features.push("future-feature".into());
    m.validate_semantics().unwrap();
    fs::write(dir.join("manifest.json"), m.to_json_bytes().unwrap()).unwrap();
    assert!(matches!(
        validate_directory(&dir, &b, &Cancellation::default()),
        Err(Error::InvalidManifest(_))
    ));
    assert_eq!(b.used(), 0);
}

#[test]
fn scroll_directory_roundtrip_revision_and_validation_rejections() {
    use sightparcel_artifact::{prepare_revision, Revision, ScrollMetadata};
    use sightparcel_core::{StitchConfig, Stitcher};

    let root = TempRoot::new("scroll");
    let b = Budget::default();
    let cancel = Cancellation::default();
    let (w, view_h, doc_h) = (96usize, 80usize, 180usize);
    let mut doc = vec![0u8; w * doc_h * 4];
    for y in 0..doc_h {
        for x in 0..w {
            let i = (y * w + x) * 4;
            doc[i..i + 4].copy_from_slice(&[
                ((y * 13 + x) & 0xFF) as u8,
                ((y * 7) ^ (x * 5)) as u8,
                ((y / 16) * 29) as u8,
                255,
            ]);
        }
    }
    let cfg = StitchConfig::for_viewport(w as u32, view_h as u32).unwrap();
    let mut st = Stitcher::new(b.clone(), w as u32, view_h as u32, cfg).unwrap();
    for &off in &[0usize, 40, 80, 100] {
        let slice = &doc[off * w * 4..(off + view_h) * w * 4];
        st.feed_rgba(w * 4, slice, &cancel).unwrap();
    }
    let segs = st.finish(&cancel).unwrap();
    assert_eq!(segs.len(), 1);
    let seg = &segs[0];

    let mut session = Session::default();
    let cap = session.acquire().unwrap();
    session.acquired(&cap).unwrap();
    let op = session.prepare(&cap).unwrap();
    let scroll_meta = ScrollMetadata::from_segment(seg);
    let dir = root.path().join("stitched.capart");
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Scroll {
            artifact_id: UuidV4::from_random_bytes([0x61; 16]),
            revision_id: UuidV4::from_random_bytes([0x62; 16]),
            source_pixels: &seg.pixels,
            conversion_confidence: ConversionConfidence::Verified,
            scroll: scroll_meta,
            crop: seg.pixels.bounds(),
            annotations: vec![],
            masks: vec![],
        },
    )
    .unwrap();
    commit_directory(&mut session, &prepared, &dir).unwrap();
    assert!(dir.join("COMMITTED").is_file());

    let (manifest, decoded) = read_resource_pixels(&dir, "source", &b, &cancel).unwrap();
    assert_eq!(manifest.required_features, vec!["scroll-1"]);
    assert_eq!(manifest.resources.len(), 1);
    assert_eq!(manifest.source.as_ref().unwrap().scroll, Some(scroll_meta));
    assert_eq!(decoded.bytes(), doc.as_slice());

    // Revision preserves scroll-1 metadata and exact source resource digest.
    let mut rev_session = Session::default();
    let rev_cap = rev_session.acquire().unwrap();
    rev_session.acquired(&rev_cap).unwrap();
    let rev_op = rev_session.prepare(&rev_cap).unwrap();
    let rev_prepared = prepare_revision(
        &mut rev_session,
        &rev_op,
        &dir,
        &manifest,
        Revision {
            id: UuidV4::from_random_bytes([0x63; 16]),
            branch: None,
            crop: Rect::new(0, 10, 96, 120).unwrap(),
            annotations: vec![],
        },
        &b,
    )
    .unwrap();
    let rev_dir = root.path().join("stitched-rev2.capart");
    commit_directory(&mut rev_session, &rev_prepared, &rev_dir).unwrap();
    let rev_manifest = validate_directory(&rev_dir, &b, &cancel).unwrap();
    assert_eq!(rev_manifest.required_features, vec!["scroll-1"]);
    assert_eq!(rev_manifest.source, manifest.source);
    assert_eq!(
        rev_manifest.resources[0].sha256,
        manifest.resources[0].sha256
    );

    // Invalid scroll declarations must fail InvalidManifest before UnsupportedFeature.
    let json = fs::read_to_string(dir.join("manifest.json")).unwrap();
    for (before, after) in [
        ("\"scroll-1\"", ""),
        ("\"method\":\"scroll\"", "\"method\":\"region\""),
        ("\"mapping\":\"stitched\"", "\"mapping\":\"native_single\""),
        ("\"direction\":\"down\"", "\"direction\":\"up\""),
        ("\"viewport_width\":96", "\"viewport_width\":64"),
        ("\"frames_merged\":4", "\"frames_merged\":1"),
        ("\"sticky_top_px\":0", "\"sticky_top_px\":30"),
        ("\"min_confidence_bp\":10000", "\"min_confidence_bp\":0"),
    ] {
        let bad = json.replacen(before, after, 1);
        assert_ne!(bad, json);
        assert!(
            matches!(
                Manifest::parse_and_validate(bad.as_bytes(), &b),
                Err(Error::InvalidManifest(_))
            ),
            "{before} -> {after}"
        );
    }

    drop(decoded);
    drop(prepared);
    drop(rev_prepared);
    drop(segs);
    assert_eq!(b.used(), 0);
}

#[test]
fn ux04_text_masks_roundtrip_revisions_and_flattened_share_stripping() {
    use sightparcel_artifact::{
        prepare_revision_with_masks, read_canvas_with_masks, render_directory, MaskResourceSpec,
        Revision,
    };
    let root = TempRoot::new("ux04");
    let b = Budget::default();
    let cancel = Cancellation::default();
    let frame = Rect::new(0, 0, 8, 8).unwrap();
    let src = sample_pixels(&b, frame, &[10, 20, 30, 255].repeat(64));
    let mask_rgba = [255, 255, 255, 255].repeat(4);
    let mask_budget = Budget::default();
    let mask = sample_pixels(&mask_budget, Rect::new(0, 0, 2, 2).unwrap(), &mask_rgba);
    let text_box = SubPixelRect {
        x_16: 16,
        y_16: 16,
        width_16: 32,
        height_16: 32,
    };
    let text = Annotation {
        id: "ann-text".into(),
        order: 0,
        visible: true,
        fill: None,
        cap: sightparcel_core::Cap::Round,
        join: sightparcel_core::Join::Round,
        stroke_width_16: 32,
        color: [0, 255, 0, 255],
        geometry: AnnotationGeometry::Text {
            rect: text_box,
            text: "私有文字".into(),
            font_size_16: 320,
            mask_resource_id: "mask-text".into(),
        },
    };
    let dir = root.path().join("v1.capart");
    let mut session = Session::default();
    let ticket = session.acquire().unwrap();
    session.acquired(&ticket).unwrap();
    let op = session.prepare(&ticket).unwrap();
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x41; 16]),
            revision_id: UuidV4::from_random_bytes([0x42; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::Verified,
            crop: frame,
            annotations: vec![text.clone()],
            masks: vec![MaskResourceSpec {
                id: "mask-text".into(),
                pixels: &mask,
            }],
            derived: vec![],
        },
    )
    .unwrap();
    let manifest = prepared.manifest().clone();
    assert_eq!(
        manifest.required_features,
        ["annotations-1", "annotations-2"]
    );
    assert!(manifest
        .resources
        .iter()
        .any(|r| r.id == "mask-text" && r.role == ResourceRole::Mask));
    assert!(manifest
        .resources
        .iter()
        .any(|r| r.id == "src" && r.role == ResourceRole::Source));
    assert!(manifest
        .resources
        .iter()
        .all(|r| r.id != "mask-text" || r.derivation.is_none()));
    manifest.validate_supported_features().unwrap();
    commit_directory(&mut session, &prepared, &dir).unwrap();

    // Reopen preserves mask bytes and rendered pixels (same as CLI export path).
    let (m2, pixels, masks) = read_canvas_with_masks(&dir, &b, &cancel).unwrap();
    assert_eq!(m2.annotations, vec![text.clone()]);
    assert_eq!(masks["mask-text"].bounds(), Rect::new(0, 0, 2, 2).unwrap());
    assert_eq!(masks["mask-text"].bytes(), &mask_rgba[..]);
    assert_eq!(pixels.sample(1, 1).unwrap(), [10, 20, 30, 255]);
    let (_, rendered) = render_directory(&dir, &b, &cancel).unwrap();
    assert_eq!(rendered.sample(1, 1).unwrap(), [0, 255, 0, 255]);
    assert_eq!(rendered.sample(0, 0).unwrap(), [10, 20, 30, 255]);
    let mask_expected = sample_pixels(
        &Budget::default(),
        Rect::new(0, 0, 2, 2).unwrap(),
        &mask_rgba,
    );
    let expected = sightparcel_core::render_with_masks(
        &src,
        frame,
        std::slice::from_ref(&text),
        &std::collections::BTreeMap::from([("mask-text".into(), mask_expected)]),
        &cancel,
        Default::default(),
    )
    .unwrap();
    assert_eq!(rendered.bytes(), expected.bytes());
    let reopened_pixels = rendered.bytes().to_vec();

    // Feature/semantics validation: annotations-2 is exact; dropping it from a new
    // artifact must fail rather than silently discarding the text layer.
    let mut missing_v2 = manifest.clone();
    missing_v2
        .required_features
        .retain(|f| f != "annotations-2");
    assert!(missing_v2.validate_semantics().is_err());
    // Old readers supporting only annotations-1 reject because annotations-2 is required.
    assert!(manifest
        .required_features
        .contains(&"annotations-2".to_string()));

    // Revision reusing the same mask persists it, and pixels stay identical on reopen.
    let moved = Annotation {
        geometry: AnnotationGeometry::Text {
            rect: SubPixelRect {
                x_16: 64,
                y_16: 64,
                width_16: 32,
                height_16: 32,
            },
            text: "私有文字".into(),
            font_size_16: 320,
            mask_resource_id: "mask-text".into(),
        },
        ..text.clone()
    };
    let rev2 = root.path().join("v2.capart");
    let mut session2 = Session::default();
    let t2 = session2.acquire().unwrap();
    session2.acquired(&t2).unwrap();
    let op2 = session2.prepare(&t2).unwrap();
    let prepared2 = prepare_revision_with_masks(
        &mut session2,
        &op2,
        &dir,
        &manifest,
        Revision {
            id: UuidV4::from_random_bytes([0x43; 16]),
            branch: None,
            crop: frame,
            annotations: vec![moved.clone()],
        },
        vec![MaskResourceSpec {
            id: "mask-text".into(),
            pixels: &mask,
        }],
        &b,
    )
    .unwrap();
    commit_directory(&mut session2, &prepared2, &rev2).unwrap();
    let (moved_manifest, moved_pixels, moved_masks) =
        read_canvas_with_masks(&rev2, &b, &cancel).unwrap();
    assert!(moved_manifest.resources.iter().any(|r| r.id == "mask-text"));
    assert_eq!(moved_masks["mask-text"].bytes(), &mask_rgba[..]);
    assert_eq!(moved_pixels.sample(4, 4).unwrap(), [10, 20, 30, 255]);
    let (_, moved_rendered) = render_directory(&rev2, &b, &cancel).unwrap();
    assert_eq!(moved_rendered.sample(4, 4).unwrap(), [0, 255, 0, 255]);
    assert_eq!(moved_rendered.sample(1, 1).unwrap(), [10, 20, 30, 255]);

    // Revision with only a Step drops the now-unreferenced mask from persisted resources.
    let step = Annotation {
        id: "ann-step".into(),
        order: 0,
        visible: true,
        fill: None,
        cap: sightparcel_core::Cap::Round,
        join: sightparcel_core::Join::Round,
        stroke_width_16: 32,
        color: [255, 200, 0, 255],
        geometry: AnnotationGeometry::Step {
            rect: SubPixelRect {
                x_16: 32,
                y_16: 32,
                width_16: 48,
                height_16: 48,
            },
            number: 1,
        },
    };
    let rev3 = root.path().join("v3.capart");
    let mut session3 = Session::default();
    let t3 = session3.acquire().unwrap();
    session3.acquired(&t3).unwrap();
    let op3 = session3.prepare(&t3).unwrap();
    let prepared3 = prepare_revision_with_masks(
        &mut session3,
        &op3,
        &rev2,
        &moved_manifest,
        Revision {
            id: UuidV4::from_random_bytes([0x44; 16]),
            branch: None,
            crop: frame,
            annotations: vec![step],
        },
        vec![MaskResourceSpec {
            id: "mask-text".into(),
            pixels: &mask,
        }],
        &b,
    )
    .unwrap();
    let m3 = prepared3.manifest().clone();
    assert!(
        !m3.resources.iter().any(|r| r.role == ResourceRole::Mask),
        "unreferenced masks are not persisted"
    );
    assert!(m3.resources.iter().all(|r| r.id != "mask-text"));
    commit_directory(&mut session3, &prepared3, &rev3).unwrap();
    validate_directory(&rev3, &b, &cancel).unwrap();
    let (_, _, masks3) = read_canvas_with_masks(&rev3, &b, &cancel).unwrap();
    assert!(masks3.is_empty());

    // Missing mask on prepare is rejected, and flattened share strips source, text,
    // mask resources, and hidden layers while carrying rendered pixels only.
    let mut bad_session = Session::default();
    let bt = bad_session.acquire().unwrap();
    bad_session.acquired(&bt).unwrap();
    let bop = bad_session.prepare(&bt).unwrap();
    let bad = prepare_directory(
        &mut bad_session,
        &bop,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x45; 16]),
            revision_id: UuidV4::from_random_bytes([0x46; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::Verified,
            crop: frame,
            annotations: vec![text.clone()],
            masks: vec![],
            derived: vec![],
        },
    );
    assert!(bad.is_err());

    let share_dir = root.path().join("share.capart");
    let rendered_share = rendered
        .crop(Rect::new(0, 0, 8, 8).unwrap(), &cancel)
        .unwrap();
    let mut share_session = Session::default();
    let st = share_session.acquire().unwrap();
    share_session.acquired(&st).unwrap();
    let sop = share_session.prepare(&st).unwrap();
    let share_prepared = prepare_directory(
        &mut share_session,
        &sop,
        ArtifactSpec::FlattenedShare {
            artifact_id: UuidV4::from_random_bytes([0x47; 16]),
            revision_id: UuidV4::from_random_bytes([0x48; 16]),
            revision: 1,
            required_features: vec![],
            rendered_id: "rendered".into(),
            rendered_pixels: &rendered_share,
        },
    )
    .unwrap();
    commit_directory(&mut share_session, &share_prepared, &share_dir).unwrap();
    let share = validate_directory(&share_dir, &b, &cancel).unwrap();
    assert_eq!(share.kind, ArtifactKind::FlattenedShare);
    assert!(share.source.is_none() && share.annotations.is_empty());
    assert_eq!(share.resources.len(), 1);
    assert_eq!(share.resources[0].role, ResourceRole::Rendered);
    assert!(!share
        .required_features
        .iter()
        .any(|f| f.starts_with("annotations")));
    let manifest_text = fs::read_to_string(share_dir.join("manifest.json")).unwrap();
    assert!(!manifest_text.contains("私有文字"));
    assert!(!manifest_text.contains("mask-text"));
    let resource_files: Vec<_> = fs::read_dir(share_dir.join("resources"))
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    assert_eq!(
        resource_files.len(),
        1,
        "no source or mask image files leak into share"
    );
    let (_, share_px) = render_directory(&share_dir, &b, &cancel).unwrap();
    assert_eq!(share_px.bytes(), reopened_pixels.as_slice());
}

#[test]
fn ux042_shared_masks_canonical_pixels_and_invalid_mask_pixel_rejection() {
    use sightparcel_artifact::{
        prepare_revision_with_masks, read_canvas, read_canvas_with_masks, render_directory,
        MaskResourceSpec, Revision,
    };
    let root = TempRoot::new("ux042");
    let b = Budget::default();
    let cancel = Cancellation::default();
    let frame = Rect::new(0, 0, 4, 4).unwrap();
    let mut src_rgba = vec![0u8; 4 * 4 * 4];
    for y in 0..4 {
        for x in 0..4 {
            let i = (y * 4 + x) * 4;
            src_rgba[i..i + 4].copy_from_slice(&[20 + x as u8 * 40, 60 + y as u8 * 30, 90, 255]);
        }
    }
    let src = sample_pixels(&b, frame, &src_rgba);
    let mask_rgba = [
        255u8, 255, 255, 255, 255, 255, 255, 128, 0, 0, 0, 0, 255, 255, 255, 128,
    ];
    let mask = sample_pixels(
        &Budget::default(),
        Rect::new(0, 0, 2, 2).unwrap(),
        &mask_rgba,
    );
    let text = |id: &str, order: u32, x16: i64, color: [u8; 4]| Annotation {
        id: id.into(),
        order,
        visible: true,
        fill: None,
        cap: sightparcel_core::Cap::Round,
        join: sightparcel_core::Join::Round,
        stroke_width_16: 16,
        color,
        geometry: AnnotationGeometry::Text {
            rect: SubPixelRect {
                x_16: x16,
                y_16: 0,
                width_16: 32,
                height_16: 32,
            },
            text: "共享".into(),
            font_size_16: 320,
            mask_resource_id: "mask-shared".into(),
        },
    };
    let t1 = text("t1", 0, 0, [255, 0, 0, 255]);
    let t2 = text("t2", 1, 32, [0, 255, 0, 255]);
    let dir = root.path().join("shared.capart");
    let mut session = Session::default();
    let ticket = session.acquire().unwrap();
    session.acquired(&ticket).unwrap();
    let op = session.prepare(&ticket).unwrap();
    let prepared = prepare_directory(
        &mut session,
        &op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x61; 16]),
            revision_id: UuidV4::from_random_bytes([0x62; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::Verified,
            crop: frame,
            annotations: vec![t1.clone(), t2.clone()],
            masks: vec![MaskResourceSpec {
                id: "mask-shared".into(),
                pixels: &mask,
            }],
            derived: vec![],
        },
    )
    .unwrap();
    let manifest = prepared.manifest().clone();
    commit_directory(&mut session, &prepared, &dir).unwrap();
    // One mask resource is referenced by two size-matching text layers.
    assert_eq!(
        manifest
            .resources
            .iter()
            .filter(|r| r.role == ResourceRole::Mask)
            .count(),
        1
    );
    manifest.validate_semantics().unwrap();
    validate_directory(&dir, &b, &cancel).unwrap();
    let (_, _, masks) = read_canvas_with_masks(&dir, &b, &cancel).unwrap();
    assert_eq!(masks.len(), 1);
    assert_eq!(masks["mask-shared"].bytes(), &mask_rgba);
    let (_, rendered) = render_directory(&dir, &b, &cancel).unwrap();
    assert_eq!(rendered.sample(0, 0).unwrap(), [255, 0, 0, 255]);
    assert_eq!(rendered.sample(0, 1).unwrap(), [20, 90, 90, 255]);
    assert_eq!(rendered.sample(2, 0).unwrap(), [0, 255, 0, 255]);

    // Changing one referencing layer keeps the shared mask for the remaining layer.
    let rev = root.path().join("shared-one.capart");
    let mut s2 = Session::default();
    let t = s2.acquire().unwrap();
    s2.acquired(&t).unwrap();
    let o = s2.prepare(&t).unwrap();
    let mut t2_only = t2.clone();
    t2_only.order = 0;
    let prepared_one = prepare_revision_with_masks(
        &mut s2,
        &o,
        &dir,
        &manifest,
        Revision {
            id: UuidV4::from_random_bytes([0x63; 16]),
            branch: None,
            crop: frame,
            annotations: vec![t2_only],
        },
        vec![MaskResourceSpec {
            id: "mask-shared".into(),
            pixels: &mask,
        }],
        &b,
    )
    .unwrap();
    commit_directory(&mut s2, &prepared_one, &rev).unwrap();
    validate_directory(&rev, &b, &cancel).unwrap();
    let (_, source_one, rev_masks) = read_canvas_with_masks(&rev, &b, &cancel).unwrap();
    assert_eq!(rev_masks.len(), 1);
    assert_eq!(source_one.sample(0, 0).unwrap(), [20, 60, 90, 255]);
    let (_, rendered_one) = render_directory(&rev, &b, &cancel).unwrap();
    assert_eq!(rendered_one.sample(0, 0).unwrap(), [20, 60, 90, 255]);
    assert_eq!(rendered_one.sample(2, 0).unwrap(), [0, 255, 0, 255]);

    // Deleting the last referencing layer drops the mask from a prepared revision.
    let rev_empty = root.path().join("shared-none.capart");
    let mut s3 = Session::default();
    let t3 = s3.acquire().unwrap();
    s3.acquired(&t3).unwrap();
    let o3 = s3.prepare(&t3).unwrap();
    let (one_manifest, _) = read_canvas(&rev, &b, &cancel).unwrap();
    let prepared_empty = prepare_revision_with_masks(
        &mut s3,
        &o3,
        &rev,
        &one_manifest,
        Revision {
            id: UuidV4::from_random_bytes([0x64; 16]),
            branch: None,
            crop: frame,
            annotations: vec![],
        },
        vec![MaskResourceSpec {
            id: "mask-shared".into(),
            pixels: &mask,
        }],
        &b,
    )
    .unwrap();
    commit_directory(&mut s3, &prepared_empty, &rev_empty).unwrap();
    let empty_m = validate_directory(&rev_empty, &b, &cancel).unwrap();
    assert!(empty_m
        .resources
        .iter()
        .all(|r| r.role != ResourceRole::Mask));

    // Manifest reference semantics reject orphan, missing, wrong role and size mismatch.
    let mut missing = manifest.clone();
    missing.annotations[0].geometry = match &missing.annotations[0].geometry {
        AnnotationGeometry::Text { .. } => AnnotationGeometry::Text {
            rect: SubPixelRect {
                x_16: 0,
                y_16: 0,
                width_16: 32,
                height_16: 32,
            },
            text: "共享".into(),
            font_size_16: 320,
            mask_resource_id: "missing".into(),
        },
        other => panic!("unexpected geometry {other:?}"),
    };
    assert!(missing.validate_semantics().is_err());
    let mut orphan = manifest.clone();
    orphan.annotations.clear();
    orphan.required_features.clear();
    assert!(orphan.validate_semantics().is_err());
    let mut wrong_role = manifest.clone();
    let entry = wrong_role
        .resources
        .iter_mut()
        .find(|r| r.role == ResourceRole::Mask)
        .unwrap();
    entry.role = ResourceRole::Derived;
    entry.derivation = Some(sightparcel_artifact::Derivation {
        inputs: vec!["src".into()],
        recipe: "mask".into(),
        revision: 1,
    });
    assert!(wrong_role.validate_semantics().is_err());
    let mut wrong_size = manifest.clone();
    wrong_size.annotations[0].geometry = match &wrong_size.annotations[0].geometry {
        AnnotationGeometry::Text {
            text,
            font_size_16,
            mask_resource_id,
            ..
        } => AnnotationGeometry::Text {
            rect: SubPixelRect {
                x_16: 0,
                y_16: 0,
                width_16: 48,
                height_16: 32,
            },
            text: text.clone(),
            font_size_16: *font_size_16,
            mask_resource_id: mask_resource_id.clone(),
        },
        other => panic!("unexpected geometry {other:?}"),
    };
    assert!(wrong_size.validate_semantics().is_err());

    // Construct a valid PNG/hash/length manifest whose mask pixel is [34,56,78,180].
    let mut bad_rgba = vec![0u8; 2 * 2 * 4];
    bad_rgba[0..4].copy_from_slice(&[34, 56, 78, 180]);
    bad_rgba[4..8].copy_from_slice(&[255, 255, 255, 128]);
    bad_rgba[12..16].copy_from_slice(&[255, 255, 255, 64]);
    let bad_mask = sample_pixels(
        &Budget::default(),
        Rect::new(0, 0, 2, 2).unwrap(),
        &bad_rgba,
    );
    // Creation rejects non-canonical mask pixels before any directory is written.
    let bad_target = root.path().join("bad-source.capart");
    let mut bad_session = Session::default();
    let bad_ticket = bad_session.acquire().unwrap();
    bad_session.acquired(&bad_ticket).unwrap();
    let bad_op = bad_session.prepare(&bad_ticket).unwrap();
    assert!(prepare_directory(
        &mut bad_session,
        &bad_op,
        ArtifactSpec::Editable {
            artifact_id: UuidV4::from_random_bytes([0x65; 16]),
            revision_id: UuidV4::from_random_bytes([0x66; 16]),
            revision: 1,
            required_features: vec![],
            source_id: "src".into(),
            source_pixels: &src,
            conversion_confidence: ConversionConfidence::Verified,
            crop: frame,
            annotations: vec![t1.clone()],
            masks: vec![MaskResourceSpec {
                id: "mask-shared".into(),
                pixels: &bad_mask,
            }],
            derived: vec![],
        },
    )
    .is_err());
    assert!(!bad_target.exists());

    // Mutate the existing committed directory: recompute PNG digest/length/path
    // while keeping the manifest structurally and referentially valid.
    let mut png_bytes = Vec::new();
    {
        let mut enc = png::Encoder::new(&mut png_bytes, 2, 2);
        enc.set_color(png::ColorType::Rgba);
        enc.set_depth(png::BitDepth::Eight);
        enc.set_source_srgb(png::SrgbRenderingIntent::Perceptual);
        let mut writer = enc.write_header().unwrap();
        writer.write_image_data(&bad_rgba).unwrap();
    }
    let digest: String = Sha256::digest(&png_bytes)
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    let old_mask_entry = manifest
        .resources
        .iter()
        .find(|r| r.role == ResourceRole::Mask)
        .unwrap()
        .clone();
    fs::remove_file(dir.join(&old_mask_entry.path)).unwrap();
    fs::write(dir.join(format!("resources/{digest}.png")), &png_bytes).unwrap();
    let mut bad_manifest = manifest.clone();
    let mask_res = bad_manifest
        .resources
        .iter_mut()
        .find(|r| r.role == ResourceRole::Mask)
        .unwrap();
    mask_res.sha256 = digest.clone();
    mask_res.path = format!("resources/{digest}.png");
    mask_res.byte_length = png_bytes.len() as u64;
    bad_manifest.validate_semantics().unwrap();
    fs::write(
        dir.join("manifest.json"),
        bad_manifest.to_json_bytes().unwrap(),
    )
    .unwrap();
    assert!(validate_directory(&dir, &b, &cancel).is_err());
    assert!(read_canvas_with_masks(&dir, &b, &cancel).is_err());
    assert!(read_resource_pixels(&dir, "src", &b, &cancel).is_err());
    assert!(render_directory(&dir, &b, &cancel).is_err());
}
