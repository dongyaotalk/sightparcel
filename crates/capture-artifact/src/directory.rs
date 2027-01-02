use crate::{
    json::MAX_MANIFEST_BYTES,
    manifest::{
        hex_encode, is_sha256_hex, Annotation, ArtifactKind, ConversionConfidence, Derivation,
        Manifest, ResourceEntry, ResourceRole, SourceInfo, UuidV4, MAX_RESOURCES,
        MAX_RESOURCE_BYTES, MAX_TOTAL_RESOURCE_BYTES,
    },
    png_io::{decode_png_pixels, encode_pixels_checked, verify_png_resource},
    prepare, Error,
};
use same_file::Handle;
use sha2::{Digest, Sha256};
use sightparcel_core::{
    validate_masks, AnnotationGeometry, Budget, Cancellation, Delivery, Error as CoreError,
    Operation, Pixels, Rect, Reservation, Session,
};
use std::{
    collections::{BTreeMap, BTreeSet},
    fs::{self, DirBuilder, File, Metadata, OpenOptions},
    io::{self, Read, Write},
    path::{self, Component, Path, PathBuf},
};

const WRITE_CHUNK: usize = 64 * 1024;

pub struct MaskResourceSpec<'a> {
    pub id: String,
    pub pixels: &'a Pixels,
}

pub struct DerivedResourceSpec<'a> {
    pub id: String,
    pub role: ResourceRole,
    pub pixels: &'a Pixels,
    pub inputs: Vec<String>,
    pub recipe: String,
}

pub enum ArtifactSpec<'a> {
    /// First revision from a validated multi-display selection.
    Composite {
        artifact_id: UuidV4,
        revision_id: UuidV4,
        selection: &'a sightparcel_core::display::Selection,
    },
    /// Editable revision from a bounded unidirectional vertical scroll capture.
    Scroll {
        artifact_id: UuidV4,
        revision_id: UuidV4,
        source_pixels: &'a Pixels,
        conversion_confidence: ConversionConfidence,
        scroll: crate::ScrollMetadata,
        crop: Rect,
        annotations: Vec<Annotation>,
        masks: Vec<MaskResourceSpec<'a>>,
    },
    Editable {
        artifact_id: UuidV4,
        revision_id: UuidV4,
        revision: u64,
        required_features: Vec<String>,
        source_id: String,
        source_pixels: &'a Pixels,
        conversion_confidence: ConversionConfidence,
        crop: Rect,
        annotations: Vec<Annotation>,
        masks: Vec<MaskResourceSpec<'a>>,
        derived: Vec<DerivedResourceSpec<'a>>,
    },
    FlattenedShare {
        artifact_id: UuidV4,
        revision_id: UuidV4,
        revision: u64,
        required_features: Vec<String>,
        rendered_id: String,
        rendered_pixels: &'a Pixels,
    },
}

struct PreparedBlob {
    bytes: Vec<u8>,
    _storage: Reservation,
}

/// Prepared, self-validated CaptureArtifact 0.1 directory payload bound to one Operation.
pub struct PreparedArtifact {
    manifest: Manifest,
    manifest_bytes: Vec<u8>,
    _manifest_storage: Reservation,
    blobs: BTreeMap<String, PreparedBlob>,
    pub(crate) op: Operation,
}

impl PreparedArtifact {
    pub fn manifest(&self) -> &Manifest {
        &self.manifest
    }

    pub fn manifest_bytes(&self) -> &[u8] {
        &self.manifest_bytes
    }
}

/// Encode resources, compute SHA-256 digests, and self-validate the manifest in memory.
/// Performs no filesystem mutations; cancellation before commit leaves no visible output.
pub fn prepare_directory(
    session: &mut Session,
    op: &Operation,
    spec: ArtifactSpec<'_>,
) -> Result<PreparedArtifact, Error> {
    let ownership = match &spec {
        ArtifactSpec::Composite { selection, .. } => selection.check_capture(session),
        _ => Ok(()),
    };
    prepare(session, op, || {
        ownership?;
        let cancel = op.cancellation();
        let mut blobs: BTreeMap<String, PreparedBlob> = BTreeMap::new();
        let mut total_encoded = 0u64;

        let (budget, manifest) = match spec {
            ArtifactSpec::Editable {
                artifact_id,
                revision_id,
                revision,
                required_features,
                source_id,
                source_pixels,
                conversion_confidence,
                crop,
                annotations,
                masks,
                derived,
            } => {
                let required_features =
                    crate::manifest::features_for(required_features, &annotations);
                let budget = source_pixels.budget().clone();
                let mut resources = Vec::with_capacity(1 + derived.len());
                let (src_hash, src_len) =
                    encode_and_store(source_pixels, cancel, &mut blobs, &mut total_encoded)?;
                resources.push(ResourceEntry {
                    id: source_id.clone(),
                    role: ResourceRole::Source,
                    path: format!("resources/{src_hash}.png"),
                    sha256: src_hash,
                    byte_length: src_len,
                    width: source_pixels.bounds().width(),
                    height: source_pixels.bounds().height(),
                    derivation: None,
                });
                for item in derived {
                    if resources.len() >= MAX_RESOURCES {
                        return Err(Error::InvalidManifest("resource count exceeds 128"));
                    }
                    let (hash, len) =
                        encode_and_store(item.pixels, cancel, &mut blobs, &mut total_encoded)?;
                    resources.push(ResourceEntry {
                        id: item.id,
                        role: item.role,
                        path: format!("resources/{hash}.png"),
                        sha256: hash,
                        byte_length: len,
                        width: item.pixels.bounds().width(),
                        height: item.pixels.bounds().height(),
                        derivation: Some(Derivation {
                            inputs: item.inputs,
                            recipe: item.recipe,
                            revision,
                        }),
                    });
                }
                append_mask_resources(
                    &annotations,
                    masks,
                    cancel,
                    &mut resources,
                    &mut blobs,
                    &mut total_encoded,
                )?;
                let manifest = Manifest {
                    artifact_id,
                    revision_id,
                    revision,
                    kind: ArtifactKind::Editable,
                    required_features,
                    source: Some(SourceInfo {
                        composite: None,
                        scroll: None,
                        resource_id: source_id,
                        bounds: source_pixels.bounds(),
                        conversion_confidence,
                    }),
                    crop,
                    annotations,
                    resources,
                };
                (budget, manifest)
            }
            ArtifactSpec::Composite {
                artifact_id,
                revision_id,
                selection,
            } => {
                use sightparcel_core::display::Color;
                let conversion_confidence = match selection.color() {
                    Color::VerifiedSrgb => ConversionConfidence::Verified,
                    Color::ConvertedToSrgb => ConversionConfidence::Converted,
                    Color::AssumedSrgb => ConversionConfidence::AssumedSrgb,
                    Color::Unknown => return Err(Error::UnsupportedColorSpace),
                };
                let pixels = selection.pixels();
                let (hash, len) = encode_and_store(pixels, cancel, &mut blobs, &mut total_encoded)?;
                let bounds = pixels.bounds();
                let manifest = Manifest {
                    artifact_id,
                    revision_id,
                    revision: 1,
                    kind: ArtifactKind::Editable,
                    required_features: vec!["composite-1".into()],
                    source: Some(SourceInfo {
                        resource_id: "source".into(),
                        bounds,
                        conversion_confidence,
                        composite: Some(selection.mapping().clone()),
                        scroll: None,
                    }),
                    crop: bounds,
                    annotations: Vec::new(),
                    resources: vec![ResourceEntry {
                        id: "source".into(),
                        role: ResourceRole::Source,
                        path: format!("resources/{hash}.png"),
                        sha256: hash,
                        byte_length: len,
                        width: bounds.width(),
                        height: bounds.height(),
                        derivation: None,
                    }],
                };
                (pixels.budget().clone(), manifest)
            }
            ArtifactSpec::Scroll {
                artifact_id,
                revision_id,
                source_pixels,
                conversion_confidence,
                scroll,
                crop,
                annotations,
                masks,
            } => {
                let mut required_features = vec!["scroll-1".into()];
                required_features = crate::manifest::features_for(required_features, &annotations);
                let (hash, len) =
                    encode_and_store(source_pixels, cancel, &mut blobs, &mut total_encoded)?;
                let bounds = source_pixels.bounds();
                let mut resources = vec![ResourceEntry {
                    id: "source".into(),
                    role: ResourceRole::Source,
                    path: format!("resources/{hash}.png"),
                    sha256: hash,
                    byte_length: len,
                    width: bounds.width(),
                    height: bounds.height(),
                    derivation: None,
                }];
                append_mask_resources(
                    &annotations,
                    masks,
                    cancel,
                    &mut resources,
                    &mut blobs,
                    &mut total_encoded,
                )?;
                let manifest = Manifest {
                    artifact_id,
                    revision_id,
                    revision: 1,
                    kind: ArtifactKind::Editable,
                    required_features,
                    source: Some(SourceInfo {
                        resource_id: "source".into(),
                        bounds,
                        conversion_confidence,
                        composite: None,
                        scroll: Some(scroll),
                    }),
                    crop,
                    annotations,
                    resources,
                };
                (source_pixels.budget().clone(), manifest)
            }
            ArtifactSpec::FlattenedShare {
                artifact_id,
                revision_id,
                revision,
                required_features,
                rendered_id,
                rendered_pixels,
            } => {
                let budget = rendered_pixels.budget().clone();
                let (hash, len) =
                    encode_and_store(rendered_pixels, cancel, &mut blobs, &mut total_encoded)?;
                let crop = Rect::new(
                    0,
                    0,
                    rendered_pixels.bounds().width(),
                    rendered_pixels.bounds().height(),
                )?;
                let manifest = Manifest {
                    artifact_id,
                    revision_id,
                    revision,
                    kind: ArtifactKind::FlattenedShare,
                    required_features,
                    source: None,
                    crop,
                    annotations: Vec::new(),
                    resources: vec![ResourceEntry {
                        id: rendered_id,
                        role: ResourceRole::Rendered,
                        path: format!("resources/{hash}.png"),
                        sha256: hash,
                        byte_length: len,
                        width: rendered_pixels.bounds().width(),
                        height: rendered_pixels.bounds().height(),
                        derivation: None,
                    }],
                };
                (budget, manifest)
            }
        };

        finish_payload(manifest, blobs, &budget, op)
    })
}

fn append_mask_resources(
    annotations: &[Annotation],
    masks: Vec<MaskResourceSpec<'_>>,
    cancel: &Cancellation,
    resources: &mut Vec<ResourceEntry>,
    blobs: &mut BTreeMap<String, PreparedBlob>,
    total_encoded: &mut u64,
) -> Result<(), Error> {
    let mut by_id: BTreeMap<String, &Pixels> = BTreeMap::new();
    for mask in masks {
        if by_id.insert(mask.id.clone(), mask.pixels).is_some() {
            return Err(Error::InvalidManifest("duplicate mask resource id"));
        }
    }
    let mut referenced = BTreeSet::new();
    for item in annotations {
        if let AnnotationGeometry::Text {
            mask_resource_id, ..
        } = &item.geometry
        {
            referenced.insert(mask_resource_id.clone());
        }
    }
    for id in referenced {
        if resources.len() >= MAX_RESOURCES {
            return Err(Error::InvalidManifest("resource count exceeds 128"));
        }
        let pixels = *by_id.get(&id).ok_or(Error::InvalidReference)?;
        if pixels.bounds().x() != 0
            || pixels.bounds().y() != 0
            || sightparcel_core::validate_mask_pixels(pixels).is_err()
        {
            return Err(Error::InvalidManifest("invalid text mask pixels or origin"));
        }
        let (hash, len) = encode_and_store(pixels, cancel, blobs, total_encoded)?;
        resources.push(ResourceEntry {
            id,
            role: ResourceRole::Mask,
            path: format!("resources/{hash}.png"),
            sha256: hash,
            byte_length: len,
            width: pixels.bounds().width(),
            height: pixels.bounds().height(),
            derivation: None,
        });
    }
    Ok(())
}

fn finish_payload(
    manifest: Manifest,
    blobs: BTreeMap<String, PreparedBlob>,
    budget: &Budget,
    op: &Operation,
) -> Result<PreparedArtifact, Error> {
    manifest.validate_semantics()?;
    manifest.validate_supported_features()?;
    let manifest_bytes = manifest.to_json_bytes()?;
    let manifest_storage = budget.reserve(manifest_bytes.len())?;
    // Round-trip self-check through the strict parser before writing anything.
    let reparsed = Manifest::parse_without_feature_check(&manifest_bytes, budget)?;
    if reparsed != manifest {
        return Err(Error::InvalidManifest(
            "manifest canonical round-trip failed",
        ));
    }
    Ok(PreparedArtifact {
        manifest,
        manifest_bytes,
        _manifest_storage: manifest_storage,
        blobs,
        op: op.clone(),
    })
}

fn encode_and_store(
    pixels: &Pixels,
    cancel: &Cancellation,
    blobs: &mut BTreeMap<String, PreparedBlob>,
    total_encoded: &mut u64,
) -> Result<(String, u64), Error> {
    let (bytes, storage) = encode_pixels_checked(pixels, cancel)?;
    let len = u64::try_from(bytes.len()).map_err(|_| CoreError::Overflow)?;
    if len == 0 || len > MAX_RESOURCE_BYTES {
        return Err(Error::InvalidManifest("encoded resource exceeds 160 MiB"));
    }
    *total_encoded = total_encoded
        .checked_add(len)
        .ok_or(Error::InvalidManifest("total resource size overflow"))?;
    if *total_encoded > MAX_TOTAL_RESOURCE_BYTES {
        return Err(Error::InvalidManifest(
            "total encoded resource data exceeds 512 MiB",
        ));
    }
    let hash = hex_encode(&Sha256::digest(&bytes));
    if let Some(existing) = blobs.get(&hash) {
        if existing.bytes != bytes {
            return Err(Error::ResourceConflict);
        }
    } else {
        blobs.insert(
            hash.clone(),
            PreparedBlob {
                bytes,
                _storage: storage,
            },
        );
    }
    Ok((hash, len))
}

/// Reserve a fresh `.capart` directory exclusively, write `resources/<sha256>.png`,
/// then `manifest.json`, and publish atomically by creating an exclusive empty `COMMITTED`
/// marker inside `Session::commit`.
pub fn commit_directory(
    session: &mut Session,
    artifact: &PreparedArtifact,
    target: &Path,
) -> Result<(), Error> {
    commit_with(session, artifact, target, |_| Ok(()))
}

fn commit_with(
    session: &mut Session,
    artifact: &PreparedArtifact,
    target: &Path,
    before_commit: impl FnOnce(&Path) -> Result<(), Error>,
) -> Result<(), Error> {
    let op = &artifact.op;
    let mut stage = prepare(session, op, || {
        let target = validate_capart_destination(target)?;
        let mut stage = DirStage::create_exclusive(&target)?;
        for (sha256, blob) in &artifact.blobs {
            op.cancellation().check()?;
            let rel = format!("resources/{sha256}.png");
            stage.write_exclusive_file(&rel, &blob.bytes, op.cancellation())?;
        }
        op.cancellation().check()?;
        stage.write_exclusive_file("manifest.json", &artifact.manifest_bytes, op.cancellation())?;
        before_commit(&stage.root_path)?;
        op.cancellation().check()?;
        stage.verify_handles()?;
        Ok(stage)
    })?;

    session.commit(op, || {
        let result = stage.create_committed_marker();
        let delivery = if result.is_ok() {
            stage.committed = true;
            Delivery::Success
        } else {
            Delivery::Failed {
                clipboard_cleared: false,
            }
        };
        (delivery, result)
    })??;
    Ok(())
}

/// Validate a committed `.capart` directory relative to its root handle without following
/// symlinks or reparse points, verifying hashes, PNG chunks, zero-alpha RGB clearing,
/// dimensions, references, derivation graph, and geometry before checking required features.
pub fn validate_directory(
    target: &Path,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<Manifest, Error> {
    let (manifest, _, _) = inspect_directory(target, Load::Validate, budget, cancel)?;
    Ok(manifest)
}

/// Validate a `.capart` directory and decode the requested resource's pixels under `budget`.
pub fn read_resource_pixels(
    target: &Path,
    resource_id: &str,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(Manifest, Pixels), Error> {
    let (manifest, pixels, _) =
        inspect_directory(target, Load::Resource(resource_id), budget, cancel)?;
    let pixels = pixels.ok_or(Error::InvalidReference)?;
    Ok((manifest, pixels))
}

enum Load<'a> {
    Validate,
    Resource(&'a str),
    Canvas,
    Original(&'a mut Option<PreparedBlob>),
}

/// Resolve the primary pixels from the same validated snapshot. Editable
/// previews are disposable and may predate the current commands.
pub fn read_canvas(
    target: &Path,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(Manifest, Pixels), Error> {
    let (manifest, pixels, _) = read_canvas_with_masks(target, budget, cancel)?;
    Ok((manifest, pixels))
}

/// Resolve the source canvas together with all referenced immutable text masks.
pub fn read_canvas_with_masks(
    target: &Path,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(Manifest, Pixels, BTreeMap<String, Pixels>), Error> {
    let (manifest, pixels, masks) = inspect_directory(target, Load::Canvas, budget, cancel)?;
    Ok((manifest, pixels.ok_or(Error::InvalidReference)?, masks))
}

/// Use the same renderer for file export, flattened sharing and native preview.
pub fn render_directory(
    target: &Path,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(Manifest, Pixels), Error> {
    let (manifest, pixels, masks) = read_canvas_with_masks(target, budget, cancel)?;
    let result = if manifest.kind == ArtifactKind::Editable {
        sightparcel_core::render_with_masks(
            &pixels,
            manifest.crop,
            &manifest.annotations,
            &masks,
            cancel,
            Default::default(),
        )?
        .into_local()
    } else {
        pixels
    };
    Ok((manifest, result))
}

/// Prepare a new directory revision. Retain the exact validated source PNG,
/// even for a different encoder. Drop obsolete previews and derivations.
pub fn prepare_revision(
    session: &mut Session,
    op: &Operation,
    target: &Path,
    expected: &Manifest,
    next: Revision,
    budget: &Budget,
) -> Result<PreparedArtifact, Error> {
    let empty: Vec<MaskResourceSpec<'_>> = Vec::new();
    prepare_revision_with_masks(session, op, target, expected, next, empty, budget)
}

/// Prepare a revision while preserving only masks referenced by the new annotations.
pub fn prepare_revision_with_masks(
    session: &mut Session,
    op: &Operation,
    target: &Path,
    expected: &Manifest,
    next: Revision,
    masks: Vec<MaskResourceSpec<'_>>,
    budget: &Budget,
) -> Result<PreparedArtifact, Error> {
    prepare(session, op, || {
        let mut original = None;
        let (manifest, _, _) = inspect_directory(
            target,
            Load::Original(&mut original),
            budget,
            op.cancellation(),
        )?;
        if &manifest != expected {
            return Err(CoreError::Stale.into());
        }
        let src = manifest.source.as_ref().ok_or(Error::InvalidReference)?;
        let entry = manifest
            .resources
            .iter()
            .find(|r| r.id == src.resource_id)
            .ok_or(Error::InvalidReference)?
            .clone();
        let mut resources = vec![entry.clone()];
        let mut total_encoded = entry.byte_length;
        let mut blobs = BTreeMap::from([(
            entry.sha256.clone(),
            original.ok_or(Error::InvalidReference)?,
        )]);
        append_mask_resources(
            &next.annotations,
            masks,
            op.cancellation(),
            &mut resources,
            &mut blobs,
            &mut total_encoded,
        )?;
        let mut updated =
            manifest.advance_revision(next.id, next.crop, next.annotations, resources)?;
        if let Some(id) = next.branch {
            if id == manifest.revision_id || id == manifest.artifact_id || id == updated.revision_id
            {
                return Err(Error::InvalidManifest("branch needs fresh identities"));
            }
            updated.artifact_id = id;
            updated.revision = 1;
            updated.validate_semantics()?;
        }
        finish_payload(updated, blobs, budget, op)
    })
}

pub struct Revision {
    pub id: UuidV4,
    pub branch: Option<UuidV4>,
    pub crop: Rect,
    pub annotations: Vec<Annotation>,
}

type LoadedMasks = BTreeMap<String, Pixels>;

fn inspect_directory(
    target: &Path,
    mut load: Load<'_>,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<(Manifest, Option<Pixels>, LoadedMasks), Error> {
    cancel.check()?;
    validate_capart_name(target)?;
    let root = RootDir::open(target)?;

    // 1. Inspect root directory entries: require COMMITTED, manifest.json, resources only.
    let mut root_names = BTreeSet::new();
    for entry in fs::read_dir(&root.path)? {
        cancel.check()?;
        root.verify_root()?;
        let entry = entry?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| Error::InvalidDirectory("non-UTF-8 entry in root"))?;
        let meta = fs::symlink_metadata(entry.path())?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        root_names.insert(name);
    }
    if !root_names.contains("COMMITTED") {
        return Err(Error::UncommittedDirectory);
    }
    let expected_root: BTreeSet<String> = ["COMMITTED", "manifest.json", "resources"]
        .into_iter()
        .map(String::from)
        .collect();
    if root_names != expected_root {
        return Err(Error::InvalidDirectory(
            "root must contain only COMMITTED, manifest.json and resources",
        ));
    }

    // 2. Open COMMITTED without following links and require an empty regular file.
    {
        let committed_file = root.open_file_nofollow(&["COMMITTED"])?;
        if committed_file.metadata()?.len() != 0 {
            return Err(Error::UncommittedDirectory);
        }
    }

    // 3. Read and parse manifest.json without checking required_features yet.
    let manifest = {
        let manifest_file = root.open_file_nofollow(&["manifest.json"])?;
        let declared_len = manifest_file.metadata()?.len();
        if declared_len > MAX_MANIFEST_BYTES as u64 {
            return Err(Error::InvalidManifest("manifest exceeds 2 MiB limit"));
        }
        let reserve_len = usize::try_from(declared_len).map_err(|_| CoreError::Overflow)?;
        let _storage = budget.reserve(reserve_len)?;
        let raw = read_bounded(manifest_file, MAX_MANIFEST_BYTES, cancel)?;
        Manifest::parse_without_feature_check(&raw, budget)?
    };

    // 4. Inspect resources directory: exact set equality with manifest sha256 entries, no links.
    let res_dir = root.open_resources_dir()?;
    let mut disk_hashes = BTreeSet::new();
    for entry in fs::read_dir(&res_dir.path)? {
        cancel.check()?;
        root.verify_root()?;
        res_dir.verify()?;
        let entry = entry?;
        let name = entry
            .file_name()
            .into_string()
            .map_err(|_| Error::InvalidDirectory("non-UTF-8 entry in resources"))?;
        let meta = fs::symlink_metadata(entry.path())?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_file() {
            return Err(Error::InvalidDirectory(
                "resources directory may contain only regular files",
            ));
        }
        let stem = name
            .strip_suffix(".png")
            .ok_or(Error::InvalidDirectory("unexpected file in resources"))?;
        if !is_sha256_hex(stem) {
            return Err(Error::InvalidDirectory(
                "resource filename must be <lowercase-sha256>.png",
            ));
        }
        disk_hashes.insert(stem.to_owned());
    }

    let mut expected_hashes: BTreeMap<String, (u64, u32, u32)> = BTreeMap::new();
    for res in &manifest.resources {
        expected_hashes.insert(res.sha256.clone(), (res.byte_length, res.width, res.height));
    }
    let manifest_hash_set: BTreeSet<String> = expected_hashes.keys().cloned().collect();
    if disk_hashes != manifest_hash_set {
        return Err(Error::ResourceMismatch);
    }

    let load_resource_id = match &load {
        Load::Validate => None,
        Load::Resource(id) => Some(*id),
        Load::Canvas | Load::Original(_) => Some(
            manifest
                .source
                .as_ref()
                .map_or(manifest.resources[0].id.as_str(), |s| {
                    s.resource_id.as_str()
                }),
        ),
    };
    let load_target = match load_resource_id {
        Some(id) => {
            let entry = manifest
                .resources
                .iter()
                .find(|r| r.id == id)
                .ok_or(Error::InvalidReference)?;
            let origin = match (&manifest.source, entry.role) {
                (Some(src), ResourceRole::Source) if src.resource_id == entry.id => {
                    (src.bounds.x(), src.bounds.y())
                }
                (_, ResourceRole::Mask) => (0, 0),
                _ => (manifest.crop.x(), manifest.crop.y()),
            };
            Some((entry.sha256.clone(), origin))
        }
        None => None,
    };

    // 5. Hash and decode the SAME bounded bytes for every resource under Budget.
    let source_coverage = manifest.source.as_ref().and_then(|source| {
        let map = source.composite.as_ref()?;
        let entry = manifest
            .resources
            .iter()
            .find(|res| res.id == source.resource_id)?;
        Some((&entry.sha256, crate::composite::Coverage::new(map)))
    });
    let mask_hashes: BTreeSet<String> = manifest
        .resources
        .iter()
        .filter(|r| r.role == ResourceRole::Mask)
        .map(|r| r.sha256.clone())
        .collect();
    let mut loaded_pixels = None;
    let mut loaded_masks: BTreeMap<String, Pixels> = BTreeMap::new();
    for (sha256, (expected_len, expected_w, expected_h)) in expected_hashes {
        cancel.check()?;
        root.verify_root()?;
        res_dir.verify()?;
        let filename = format!("{sha256}.png");
        let file = root.open_file_nofollow(&["resources", &filename])?;
        let actual_len = file.metadata()?.len();
        if actual_len != expected_len || actual_len > MAX_RESOURCE_BYTES {
            return Err(Error::ResourceMismatch);
        }
        let cap = usize::try_from(expected_len).map_err(|_| CoreError::Overflow)?;
        let _blob_storage = budget.reserve(cap)?;
        let buf = read_bounded(file, cap, cancel)?;
        if buf.len() as u64 != expected_len {
            return Err(Error::ResourceMismatch);
        }
        let digest = hex_encode(&Sha256::digest(&buf));
        if digest != sha256 {
            return Err(Error::ResourceMismatch);
        }
        let coverage = source_coverage
            .as_ref()
            .filter(|(hash, _)| **hash == sha256)
            .map(|(_, c)| c);
        let is_mask = mask_hashes.contains(&sha256);
        let (w, h) = verify_png_resource(&buf, budget, cancel, coverage, is_mask)?;
        if (w, h) != (expected_w, expected_h) {
            return Err(Error::ResourceMismatch);
        }
        let mut keep_original = false;
        if let Some((ref target_hash, origin)) = load_target {
            if target_hash == &sha256 && loaded_pixels.is_none() {
                if let Load::Original(_) = &load {
                    keep_original = true;
                } else {
                    loaded_pixels = Some(decode_png_pixels(&buf, origin, budget, cancel)?);
                }
            }
        }
        if matches!(load, Load::Canvas) {
            let mask_ids: Vec<String> = manifest
                .resources
                .iter()
                .filter(|r| r.role == ResourceRole::Mask && r.sha256 == sha256)
                .map(|r| r.id.clone())
                .collect();
            for id in mask_ids {
                let pixels = decode_png_pixels(&buf, (0, 0), budget, cancel)?;
                loaded_masks.insert(id, pixels);
            }
        }
        if keep_original {
            if let Load::Original(slot) = &mut load {
                **slot = Some(PreparedBlob {
                    bytes: buf,
                    _storage: _blob_storage,
                });
            }
        }
    }

    // 6. Check supported features ONLY AFTER all structural, hash, PNG, graph and geometry checks.
    manifest.validate_supported_features()?;
    if matches!(load, Load::Canvas) {
        validate_masks(&manifest.annotations, &loaded_masks)
            .map_err(|_| Error::InvalidManifest("invalid text mask resource"))?;
    }
    Ok((manifest, loaded_pixels, loaded_masks))
}

pub(crate) fn read_bounded(
    file: File,
    limit: usize,
    cancel: &Cancellation,
) -> Result<Vec<u8>, Error> {
    let mut out = Vec::new();
    let max_plus_one = u64::try_from(limit)
        .ok()
        .and_then(|n| n.checked_add(1))
        .ok_or(CoreError::Overflow)?;
    let mut limited = file.take(max_plus_one);
    let mut chunk = [0u8; 16 * 1024];
    loop {
        cancel.check()?;
        let read = limited.read(&mut chunk)?;
        if read == 0 {
            break;
        }
        if out.len().saturating_add(read) > limit {
            return Err(Error::ResourceMismatch);
        }
        out.try_reserve(read)
            .map_err(|_| CoreError::AllocationFailed)?;
        out.extend_from_slice(&chunk[..read]);
    }
    Ok(out)
}

fn validate_capart_name(target: &Path) -> Result<(), Error> {
    let name = target
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or(Error::InvalidDestination)?;
    let stem = name
        .strip_suffix(".capart")
        .ok_or(Error::InvalidDestination)?;
    if stem.is_empty() || name.contains(':') || name.contains('/') || name.contains('\\') {
        return Err(Error::InvalidDestination);
    }
    Ok(())
}

fn validate_capart_destination(target: &Path) -> Result<PathBuf, Error> {
    validate_capart_name(target)?;
    let abs = path::absolute(target)?;
    let parent = abs.parent().ok_or(Error::InvalidDestination)?;
    let meta = fs::symlink_metadata(parent)?;
    if !meta.is_dir() || is_link(&meta) {
        return Err(Error::InvalidDestination);
    }
    Ok(abs)
}

struct DirStage {
    root_path: PathBuf,
    root_handle: Handle,
    resources_path: PathBuf,
    resources_handle: Handle,
    files: Vec<(PathBuf, Handle)>,
    committed: bool,
}

impl DirStage {
    fn create_exclusive(target: &Path) -> Result<Self, Error> {
        let mut dir_builder = DirBuilder::new();
        #[cfg(unix)]
        {
            use std::os::unix::fs::DirBuilderExt;
            dir_builder.mode(0o700);
        }
        dir_builder.create(target)?;
        let root_meta = fs::symlink_metadata(target)?;
        if !root_meta.is_dir() || is_link(&root_meta) {
            return Err(Error::LinkNotAllowed);
        }
        let root_handle = Handle::from_path(target)?;
        let resources_path = target.join("resources");
        dir_builder.create(&resources_path)?;
        let res_meta = fs::symlink_metadata(&resources_path)?;
        if !res_meta.is_dir() || is_link(&res_meta) {
            let _ = fs::remove_dir(target);
            return Err(Error::LinkNotAllowed);
        }
        let resources_handle = Handle::from_path(&resources_path)?;
        if Handle::from_path(target)? != root_handle {
            return Err(Error::StageChanged);
        }
        Ok(Self {
            root_path: target.to_path_buf(),
            root_handle,
            resources_path,
            resources_handle,
            files: Vec::new(),
            committed: false,
        })
    }

    fn verify_handles(&self) -> Result<(), Error> {
        let root_meta = fs::symlink_metadata(&self.root_path)?;
        if !root_meta.is_dir()
            || is_link(&root_meta)
            || Handle::from_path(&self.root_path)? != self.root_handle
        {
            return Err(Error::StageChanged);
        }
        let res_meta = fs::symlink_metadata(&self.resources_path)?;
        if !res_meta.is_dir()
            || is_link(&res_meta)
            || Handle::from_path(&self.resources_path)? != self.resources_handle
        {
            return Err(Error::StageChanged);
        }
        for (path, handle) in &self.files {
            let meta = fs::symlink_metadata(path)?;
            if !meta.is_file() || is_link(&meta) || Handle::from_path(path)? != *handle {
                return Err(Error::StageChanged);
            }
        }
        Ok(())
    }

    fn write_exclusive_file(
        &mut self,
        rel: &str,
        bytes: &[u8],
        cancel: &Cancellation,
    ) -> Result<(), Error> {
        self.verify_handles()?;
        let path = self.root_path.join(rel);
        let mut opts = OpenOptions::new();
        opts.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let mut file = opts.open(&path)?;
        let handle = Handle::from_file(file.try_clone()?)?;
        self.files.push((path.clone(), handle));
        for chunk in bytes.chunks(WRITE_CHUNK) {
            cancel.check()?;
            file.write_all(chunk)?;
        }
        cancel.check()?;
        file.sync_all()?;
        let meta = fs::symlink_metadata(&path)?;
        if !meta.is_file()
            || is_link(&meta)
            || Handle::from_path(&path)? != self.files.last().unwrap().1
        {
            return Err(Error::StageChanged);
        }
        Ok(())
    }

    fn create_committed_marker(&mut self) -> Result<(), Error> {
        self.verify_handles()?;
        let path = self.root_path.join("COMMITTED");
        let mut opts = OpenOptions::new();
        opts.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            opts.mode(0o600);
        }
        let file = opts.open(&path)?;
        file.sync_all()?;
        let handle = Handle::from_file(file)?;
        let meta = fs::symlink_metadata(&path)?;
        if !meta.is_file()
            || is_link(&meta)
            || meta.len() != 0
            || Handle::from_path(&path)? != handle
        {
            return Err(Error::StageChanged);
        }
        Ok(())
    }
}

impl Drop for DirStage {
    fn drop(&mut self) {
        if self.committed {
            return;
        }
        // Only remove files and directories whose handles still match what we created.
        for (path, handle) in self.files.iter().rev() {
            if let Ok(meta) = fs::symlink_metadata(path) {
                if meta.is_file()
                    && !is_link(&meta)
                    && Handle::from_path(path).is_ok_and(|h| h == *handle)
                {
                    let _ = fs::remove_file(path);
                }
            }
        }
        if let Ok(meta) = fs::symlink_metadata(&self.resources_path) {
            if meta.is_dir()
                && !is_link(&meta)
                && Handle::from_path(&self.resources_path).is_ok_and(|h| h == self.resources_handle)
            {
                let _ = fs::remove_dir(&self.resources_path);
            }
        }
        if let Ok(meta) = fs::symlink_metadata(&self.root_path) {
            if meta.is_dir()
                && !is_link(&meta)
                && Handle::from_path(&self.root_path).is_ok_and(|h| h == self.root_handle)
            {
                let _ = fs::remove_dir(&self.root_path);
            }
        }
    }
}

struct RootDir {
    path: PathBuf,
    handle: Handle,
}

struct SubDir {
    path: PathBuf,
    handle: Handle,
}

impl SubDir {
    fn verify(&self) -> Result<(), Error> {
        let meta = fs::symlink_metadata(&self.path)?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_dir() || Handle::from_path(&self.path)? != self.handle {
            return Err(Error::StageChanged);
        }
        Ok(())
    }
}

impl RootDir {
    fn open(target: &Path) -> Result<Self, Error> {
        let abs = path::absolute(target)?;
        let meta = fs::symlink_metadata(&abs)?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_dir() {
            return Err(Error::InvalidDirectory("target is not a directory"));
        }
        let handle = Handle::from_path(&abs)?;
        let meta2 = fs::symlink_metadata(&abs)?;
        if is_link(&meta2) || !meta2.is_dir() || Handle::from_path(&abs)? != handle {
            return Err(Error::StageChanged);
        }
        Ok(Self { path: abs, handle })
    }

    fn verify_root(&self) -> Result<(), Error> {
        let meta = fs::symlink_metadata(&self.path)?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_dir() || Handle::from_path(&self.path)? != self.handle {
            return Err(Error::StageChanged);
        }
        Ok(())
    }

    fn open_resources_dir(&self) -> Result<SubDir, Error> {
        self.verify_root()?;
        let res_path = self.path.join("resources");
        let meta = fs::symlink_metadata(&res_path)?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_dir() {
            return Err(Error::InvalidDirectory("resources is not a directory"));
        }
        let handle = Handle::from_path(&res_path)?;
        self.verify_root()?;
        if Handle::from_path(&res_path)? != handle {
            return Err(Error::StageChanged);
        }
        Ok(SubDir {
            path: res_path,
            handle,
        })
    }

    fn open_file_nofollow(&self, parts: &[&str]) -> Result<File, Error> {
        if parts.is_empty() || parts.len() > 2 {
            return Err(Error::InvalidDirectory("invalid relative component depth"));
        }
        self.verify_root()?;
        let mut path = self.path.clone();
        for &part in parts {
            validate_single_component(part)?;
            path.push(part);
        }
        if parts.len() == 2 {
            let parent = self.path.join(parts[0]);
            let pmeta = fs::symlink_metadata(&parent)?;
            if is_link(&pmeta) {
                return Err(Error::LinkNotAllowed);
            }
            if !pmeta.is_dir() {
                return Err(Error::InvalidDirectory("expected subdirectory"));
            }
        }
        let file = open_os_nofollow(&path)?;
        let handle = Handle::from_file(file.try_clone()?)?;
        self.verify_root()?;
        let meta = fs::symlink_metadata(&path)?;
        if is_link(&meta) {
            return Err(Error::LinkNotAllowed);
        }
        if !meta.is_file() || !file.metadata()?.is_file() {
            return Err(Error::InvalidDirectory("expected regular file"));
        }
        if Handle::from_path(&path)? != handle {
            return Err(Error::StageChanged);
        }
        Ok(file)
    }
}

fn validate_single_component(part: &str) -> Result<(), Error> {
    if part.is_empty()
        || part == "."
        || part == ".."
        || part.contains('/')
        || part.contains('\\')
        || part.contains(':')
        || part.contains('\0')
    {
        return Err(Error::InvalidDirectory("illegal relative path component"));
    }
    let mut comps = Path::new(part).components();
    match (comps.next(), comps.next()) {
        (Some(Component::Normal(_)), None) => Ok(()),
        _ => Err(Error::InvalidDirectory(
            "non-normal relative path component",
        )),
    }
}

#[cfg(unix)]
pub(crate) fn open_os_nofollow(path: &Path) -> Result<File, Error> {
    use std::os::unix::fs::OpenOptionsExt;

    #[cfg(target_vendor = "apple")]
    const NOFOLLOW: Option<i32> = Some(0x0100);
    #[cfg(all(target_os = "linux", any(target_arch = "aarch64", target_arch = "arm")))]
    const NOFOLLOW: Option<i32> = Some(0o100000);
    #[cfg(all(
        target_os = "linux",
        not(any(target_arch = "aarch64", target_arch = "arm"))
    ))]
    const NOFOLLOW: Option<i32> = Some(0o400000);
    #[cfg(not(any(target_vendor = "apple", target_os = "linux")))]
    const NOFOLLOW: Option<i32> = None;

    let Some(flag) = NOFOLLOW else {
        return Err(Error::UnsupportedFilesystem);
    };

    match OpenOptions::new().read(true).custom_flags(flag).open(path) {
        Ok(file) => Ok(file),
        Err(e) if is_unix_loop_error(&e) => Err(Error::LinkNotAllowed),
        Err(e) => Err(e.into()),
    }
}

#[cfg(unix)]
fn is_unix_loop_error(err: &io::Error) -> bool {
    #[cfg(target_vendor = "apple")]
    const ELOOP: i32 = 62;
    #[cfg(target_os = "linux")]
    const ELOOP: i32 = 40;
    #[cfg(not(any(target_vendor = "apple", target_os = "linux")))]
    const ELOOP: i32 = -1;

    err.raw_os_error() == Some(ELOOP)
}

#[cfg(windows)]
pub(crate) fn open_os_nofollow(path: &Path) -> Result<File, Error> {
    use std::os::windows::fs::OpenOptionsExt;
    const FILE_FLAG_OPEN_REPARSE_POINT: u32 = 0x0020_0000;
    let file = OpenOptions::new()
        .read(true)
        .custom_flags(FILE_FLAG_OPEN_REPARSE_POINT)
        .open(path)?;
    if is_link(&file.metadata()?) {
        return Err(Error::LinkNotAllowed);
    }
    Ok(file)
}

#[cfg(not(any(unix, windows)))]
pub(crate) fn open_os_nofollow(_path: &Path) -> Result<File, Error> {
    Err(Error::UnsupportedFilesystem)
}

#[cfg(windows)]
pub(crate) fn is_link(meta: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(not(windows))]
pub(crate) fn is_link(meta: &Metadata) -> bool {
    meta.is_symlink()
}

#[cfg(test)]
mod tests {
    use super::*;
    use sightparcel_core::{Outcome, Phase};
    use std::hash::{BuildHasher, RandomState};
    use std::thread;

    fn temp_capart(name: &str) -> (PathBuf, PathBuf) {
        let suffix = RandomState::new().hash_one((std::process::id(), name));
        let parent = std::env::temp_dir().join(format!("sp-dir-{suffix:016x}"));
        fs::create_dir(&parent).unwrap();
        let target = parent.join(name);
        (parent, target)
    }

    #[test]
    fn cancel_before_committed_marker_cleans_up_entire_directory() {
        let (parent, target) = temp_capart("cancel.capart");
        let budget = Budget::default();
        let mut session = Session::default();
        let cap = session.acquire().unwrap();
        let pixels = Pixels::from_rgba(
            &budget,
            Rect::new(0, 0, 2, 2).unwrap(),
            8,
            &[
                10, 20, 30, 255, 0, 0, 0, 0, 40, 50, 60, 255, 70, 80, 90, 128,
            ],
            cap.cancellation(),
        )
        .unwrap();
        session.acquired(&cap).unwrap();
        let op = session.prepare(&cap).unwrap();
        let prepared = prepare_directory(
            &mut session,
            &op,
            ArtifactSpec::FlattenedShare {
                artifact_id: UuidV4::from_random_bytes([1; 16]),
                revision_id: UuidV4::from_random_bytes([2; 16]),
                revision: 1,
                required_features: vec![],
                rendered_id: "rendered".into(),
                rendered_pixels: &pixels,
            },
        )
        .unwrap();

        let token = op.cancellation().clone();
        let result = commit_with(&mut session, &prepared, &target, |root| {
            // Files were written, COMMITTED does not exist yet.
            assert!(root.join("manifest.json").is_file());
            assert!(!root.join("COMMITTED").exists());
            assert!(thread::spawn(move || token.cancel()).join().unwrap());
            Ok(())
        });
        assert!(matches!(result, Err(Error::Core(CoreError::Cancelled))));
        assert_eq!(session.phase(), Phase::Finished(Outcome::Cancelled));
        assert!(!target.exists());
        fs::remove_dir(parent).expect("parent must be empty after cancelled cleanup");
    }

    #[test]
    fn traversal_components_are_rejected() {
        for bad in ["", ".", "..", "a/b", "a\\b", "a:stream", "a\0b"] {
            assert!(matches!(
                validate_single_component(bad),
                Err(Error::InvalidDirectory(_))
            ));
        }
    }
}
