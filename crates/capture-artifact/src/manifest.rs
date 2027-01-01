use crate::{
    json::{parse_strict, to_canonical_bytes, JsonValue},
    Error,
};
use sightparcel_core::{Budget, Rect};
use std::collections::{BTreeMap, BTreeSet};

pub const FORMAT_NAME: &str = "capture-artifact";
pub const FORMAT_VERSION: &str = "0.1";
pub const MAX_RESOURCES: usize = 128;
pub const MAX_RESOURCE_BYTES: u64 = 160 * 1024 * 1024;
pub const MAX_TOTAL_RESOURCE_BYTES: u64 = 512 * 1024 * 1024;
pub const SUBPIXEL_SCALE: i128 = 16;

const MAX_REQUIRED_FEATURES: usize = 32;
const MAX_DERIVATION_INPUTS: usize = 16;
const COLOR_SPACE_SRGB: &str = "srgb_straight_rgba8";
const MEDIA_TYPE_PNG: &str = "image/png";

#[derive(Clone, Debug, Eq, PartialEq, Ord, PartialOrd, Hash)]
pub struct UuidV4(String);

impl UuidV4 {
    pub fn parse(value: &str) -> Result<Self, Error> {
        let bytes = value.as_bytes();
        if bytes.len() != 36 {
            return Err(Error::InvalidManifest("invalid UUIDv4 length"));
        }
        for (i, &b) in bytes.iter().enumerate() {
            match i {
                8 | 13 | 18 | 23 => {
                    if b != b'-' {
                        return Err(Error::InvalidManifest("invalid UUIDv4 hyphen"));
                    }
                }
                14 => {
                    if b != b'4' {
                        return Err(Error::InvalidManifest("UUID must be version 4"));
                    }
                }
                19 => {
                    if !matches!(b, b'8' | b'9' | b'a' | b'b') {
                        return Err(Error::InvalidManifest("invalid UUIDv4 variant"));
                    }
                }
                _ => {
                    if !is_lower_hex(b) {
                        return Err(Error::InvalidManifest("UUIDv4 must be lowercase hex"));
                    }
                }
            }
        }
        Ok(Self(value.to_owned()))
    }

    pub fn from_random_bytes(mut bytes: [u8; 16]) -> Self {
        bytes[6] = (bytes[6] & 0x0f) | 0x40;
        bytes[8] = (bytes[8] & 0x3f) | 0x80;
        let hex = hex_encode(&bytes);
        let formatted = format!(
            "{}-{}-{}-{}-{}",
            &hex[0..8],
            &hex[8..12],
            &hex[12..16],
            &hex[16..20],
            &hex[20..32]
        );
        Self(formatted)
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ArtifactKind {
    Editable,
    FlattenedShare,
}

impl ArtifactKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Editable => "editable",
            Self::FlattenedShare => "flattened_share",
        }
    }

    fn parse(value: &str) -> Result<Self, Error> {
        match value {
            "editable" => Ok(Self::Editable),
            "flattened_share" => Ok(Self::FlattenedShare),
            _ => Err(Error::InvalidManifest("unknown artifact kind")),
        }
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ConversionConfidence {
    Verified,
    AssumedSrgb,
    Converted,
}

impl ConversionConfidence {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Verified => "verified",
            Self::AssumedSrgb => "assumed_srgb",
            Self::Converted => "converted",
        }
    }

    fn parse(value: &str) -> Result<Self, Error> {
        match value {
            "verified" => Ok(Self::Verified),
            "assumed_srgb" => Ok(Self::AssumedSrgb),
            "converted" => Ok(Self::Converted),
            _ => Err(Error::InvalidManifest("unknown conversion_confidence")),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SourceInfo {
    pub resource_id: String,
    pub bounds: Rect,
    pub conversion_confidence: ConversionConfidence,
    pub composite: Option<sightparcel_core::display::Mapping>,
    pub scroll: Option<crate::scroll::ScrollMetadata>,
}

pub use sightparcel_core::{
    Annotation, AnnotationGeometry, Cap, Join, SubPixelPoint, SubPixelRect,
};

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ResourceRole {
    Source,
    Rendered,
    Derived,
    Mask,
}

impl ResourceRole {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Source => "source",
            Self::Rendered => "rendered",
            Self::Derived => "derived",
            Self::Mask => "mask",
        }
    }

    fn parse(value: &str) -> Result<Self, Error> {
        match value {
            "source" => Ok(Self::Source),
            "rendered" => Ok(Self::Rendered),
            "derived" => Ok(Self::Derived),
            "mask" => Ok(Self::Mask),
            _ => Err(Error::InvalidManifest("unknown resource role")),
        }
    }
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Derivation {
    pub inputs: Vec<String>,
    pub recipe: String,
    pub revision: u64,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ResourceEntry {
    pub id: String,
    pub role: ResourceRole,
    pub sha256: String,
    pub path: String,
    pub byte_length: u64,
    pub width: u32,
    pub height: u32,
    pub derivation: Option<Derivation>,
}

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Manifest {
    pub artifact_id: UuidV4,
    pub revision_id: UuidV4,
    pub revision: u64,
    pub kind: ArtifactKind,
    pub required_features: Vec<String>,
    pub source: Option<SourceInfo>,
    pub crop: Rect,
    pub annotations: Vec<Annotation>,
    pub resources: Vec<ResourceEntry>,
}

impl Manifest {
    pub fn parse_and_validate(bytes: &[u8], budget: &Budget) -> Result<Self, Error> {
        let manifest = Self::parse_without_feature_check(bytes, budget)?;
        manifest.validate_supported_features()?;
        Ok(manifest)
    }

    pub(crate) fn parse_without_feature_check(
        bytes: &[u8],
        budget: &Budget,
    ) -> Result<Self, Error> {
        let root = parse_strict(bytes, budget)?;
        let obj = root
            .as_object()
            .ok_or(Error::InvalidManifest("manifest root must be an object"))?;
        require_exact_keys(
            obj,
            &[
                "annotations",
                "artifact_id",
                "crop",
                "format",
                "format_version",
                "kind",
                "required_features",
                "resources",
                "revision",
                "revision_id",
                "source",
            ],
        )?;

        if req_str(obj, "format")? != FORMAT_NAME {
            return Err(Error::InvalidManifest("unexpected format identifier"));
        }
        if req_str(obj, "format_version")? != FORMAT_VERSION {
            return Err(Error::InvalidManifest("unexpected format_version"));
        }

        let artifact_id = UuidV4::parse(req_str(obj, "artifact_id")?)?;
        let revision_id = UuidV4::parse(req_str(obj, "revision_id")?)?;
        let revision = req_u64(obj, "revision")?;
        let kind = ArtifactKind::parse(req_str(obj, "kind")?)?;

        let required_features = parse_required_features(obj.get("required_features"))?;
        let source = parse_source(obj.get("source"))?;
        let crop = parse_rect(obj.get("crop"))?;
        let annotations = parse_annotations(obj.get("annotations"))?;
        let resources = parse_resources(obj.get("resources"))?;

        let manifest = Self {
            artifact_id,
            revision_id,
            revision,
            kind,
            required_features,
            source,
            crop,
            annotations,
            resources,
        };
        manifest.validate_semantics()?;
        Ok(manifest)
    }

    pub fn validate_semantics(&self) -> Result<(), Error> {
        if self.artifact_id == self.revision_id {
            return Err(Error::InvalidManifest(
                "artifact_id and revision_id must differ",
            ));
        }
        if self.revision == 0 {
            return Err(Error::InvalidManifest("revision must be positive"));
        }
        if self.required_features.len() > MAX_REQUIRED_FEATURES {
            return Err(Error::InvalidManifest("too many required_features"));
        }
        let mut seen_features = BTreeSet::new();
        for feat in &self.required_features {
            if !is_slug(feat) || !seen_features.insert(feat.as_str()) {
                return Err(Error::InvalidManifest(
                    "invalid or duplicate required_feature",
                ));
            }
        }

        let composite = self.source.as_ref().and_then(|s| s.composite.as_ref());
        let scroll = self.source.as_ref().and_then(|s| s.scroll.as_ref());
        if composite.is_some() && scroll.is_some() {
            return Err(Error::InvalidManifest(
                "source cannot combine composite and scroll metadata",
            ));
        }
        if seen_features.contains("composite-1") != composite.is_some() {
            return Err(Error::InvalidManifest(
                "composite-1 must match source mapping",
            ));
        }
        if seen_features.contains("scroll-1") != scroll.is_some() {
            return Err(Error::InvalidManifest(
                "scroll-1 must match source scroll metadata",
            ));
        }
        if seen_features.contains("annotations-1") == self.annotations.is_empty() {
            return Err(Error::InvalidManifest(
                "annotations-1 must match the annotation list",
            ));
        }
        let needs_v2 = self.annotations.iter().any(|a| a.uses_annotations_v2());
        if seen_features.contains("annotations-2") != needs_v2 {
            return Err(Error::InvalidManifest(
                "annotations-2 must match extended annotation geometry",
            ));
        }
        if self.resources.is_empty() || self.resources.len() > MAX_RESOURCES {
            return Err(Error::InvalidManifest("resource count out of range"));
        }

        let mut total_bytes = 0u64;
        let mut by_id: BTreeMap<&str, &ResourceEntry> = BTreeMap::new();
        let mut by_hash: BTreeMap<&str, (u64, u32, u32)> = BTreeMap::new();

        for res in &self.resources {
            if !is_identifier(&res.id) {
                return Err(Error::InvalidManifest("invalid resource id"));
            }
            if by_id.insert(res.id.as_str(), res).is_some() {
                return Err(Error::ResourceConflict);
            }
            if !is_sha256_hex(&res.sha256) {
                return Err(Error::InvalidManifest("invalid resource sha256"));
            }
            let expected_path = format!("resources/{}.png", res.sha256);
            if res.path != expected_path {
                return Err(Error::InvalidManifest(
                    "resource path must match resources/<sha256>.png",
                ));
            }
            if res.byte_length == 0 || res.byte_length > MAX_RESOURCE_BYTES {
                return Err(Error::InvalidManifest("resource byte_length out of bounds"));
            }
            total_bytes = total_bytes
                .checked_add(res.byte_length)
                .ok_or(Error::InvalidManifest("resource size overflow"))?;
            if total_bytes > MAX_TOTAL_RESOURCE_BYTES {
                return Err(Error::InvalidManifest(
                    "total encoded resource data exceeds 512 MiB",
                ));
            }
            let dims = Rect::new(0, 0, res.width, res.height)
                .map_err(|_| Error::InvalidManifest("invalid resource dimensions"))?;
            dims.rgba_len()
                .map_err(|_| Error::InvalidManifest("resource dimensions exceed canvas limits"))?;

            if let Some(&(prev_len, prev_w, prev_h)) = by_hash.get(res.sha256.as_str()) {
                if (prev_len, prev_w, prev_h) != (res.byte_length, res.width, res.height) {
                    return Err(Error::ResourceConflict);
                }
            } else {
                by_hash.insert(
                    res.sha256.as_str(),
                    (res.byte_length, res.width, res.height),
                );
            }
        }

        // Validate derivation graph: roles, references, revisions, and acyclicity.
        for res in &self.resources {
            match (self.kind, res.role, &res.derivation) {
                (_, ResourceRole::Source, Some(_)) => {
                    return Err(Error::InvalidManifest(
                        "source resource cannot have a derivation",
                    ));
                }
                (_, ResourceRole::Mask, Some(_)) => {
                    return Err(Error::InvalidManifest(
                        "mask resource cannot have a derivation",
                    ));
                }
                (ArtifactKind::FlattenedShare, ResourceRole::Mask, None) => {
                    return Err(Error::InvalidManifest(
                        "flattened_share must not retain mask resources",
                    ));
                }
                (ArtifactKind::FlattenedShare, ResourceRole::Rendered, Some(_)) => {
                    return Err(Error::InvalidManifest(
                        "flattened_share cannot retain derivation metadata",
                    ));
                }
                (ArtifactKind::Editable, ResourceRole::Rendered | ResourceRole::Derived, None)
                | (ArtifactKind::FlattenedShare, ResourceRole::Derived, None) => {
                    return Err(Error::InvalidManifest(
                        "derived or editable rendered resource requires derivation",
                    ));
                }
                (ArtifactKind::Editable, ResourceRole::Mask, None) => {
                    if res.width == 0
                        || res.height == 0
                        || res.width > 4096
                        || res.height > 4096
                        || u64::from(res.width) * u64::from(res.height) > 4 * 1024 * 1024
                    {
                        return Err(Error::InvalidManifest("mask dimensions out of range"));
                    }
                }
                (_, _, Some(deriv)) => {
                    if deriv.inputs.is_empty() || deriv.inputs.len() > MAX_DERIVATION_INPUTS {
                        return Err(Error::InvalidManifest(
                            "derivation inputs count out of range",
                        ));
                    }
                    if !is_slug(&deriv.recipe) {
                        return Err(Error::InvalidManifest("invalid derivation recipe"));
                    }
                    if deriv.revision != self.revision {
                        return Err(Error::StaleDerivation);
                    }
                    let mut seen_inputs = BTreeSet::new();
                    for input_id in &deriv.inputs {
                        if !seen_inputs.insert(input_id.as_str()) {
                            return Err(Error::InvalidManifest("duplicate derivation input"));
                        }
                        if !by_id.contains_key(input_id.as_str()) {
                            return Err(Error::InvalidReference);
                        }
                    }
                }
                _ => {}
            }
        }

        // 3-color DFS cycle detection over derivation graph.
        let mut state: BTreeMap<&str, u8> = BTreeMap::new();
        for res in &self.resources {
            check_acyclic(res.id.as_str(), &by_id, &mut state)?;
        }

        // Mode-specific privacy, source, crop, and annotation geometry rules.
        match self.kind {
            ArtifactKind::Editable => {
                let src = self
                    .source
                    .as_ref()
                    .ok_or(Error::InvalidManifest("editable artifact requires source"))?;
                let source_entries: Vec<&ResourceEntry> = self
                    .resources
                    .iter()
                    .filter(|r| r.role == ResourceRole::Source)
                    .collect();
                if source_entries.len() != 1 || source_entries[0].id != src.resource_id {
                    return Err(Error::InvalidReference);
                }
                if let Some(map) = &src.composite {
                    if map.segments.len() < 2 || map.validate(src.bounds).is_err() {
                        return Err(Error::InvalidManifest("invalid composite geometry"));
                    }
                }
                if let Some(scroll_meta) = &src.scroll {
                    scroll_meta.validate(src.bounds)?;
                }
                let src_res = source_entries[0];
                if src.bounds.width() != src_res.width || src.bounds.height() != src_res.height {
                    return Err(Error::InvalidManifest(
                        "source bounds must match source resource dimensions",
                    ));
                }
                src.bounds
                    .rgba_len()
                    .map_err(|_| Error::InvalidManifest("source bounds exceed canvas limits"))?;
                self.crop
                    .rgba_len()
                    .map_err(|_| Error::InvalidManifest("crop exceeds canvas limits"))?;
                if !src.bounds.contains_rect(self.crop) {
                    return Err(Error::InvalidManifest(
                        "crop must be contained inside source bounds",
                    ));
                }
                validate_annotations(&self.annotations, src.bounds)?;
                self.validate_mask_references()?;
            }
            ArtifactKind::FlattenedShare => {
                if self.source.is_some() {
                    return Err(Error::InvalidManifest(
                        "flattened_share must not retain source metadata",
                    ));
                }
                if !self.annotations.is_empty() {
                    return Err(Error::InvalidManifest(
                        "flattened_share must not retain annotations",
                    ));
                }
                if self.resources.len() != 1 || self.resources[0].role != ResourceRole::Rendered {
                    return Err(Error::InvalidManifest(
                        "flattened_share must contain exactly one rendered resource",
                    ));
                }
                let rendered = &self.resources[0];
                let expected_crop = Rect::new(0, 0, rendered.width, rendered.height)
                    .map_err(|_| Error::InvalidManifest("invalid rendered dimensions"))?;
                if self.crop != expected_crop {
                    return Err(Error::InvalidManifest(
                        "flattened_share crop must be origin (0,0) matching rendered dimensions",
                    ));
                }
            }
        }

        Ok(())
    }

    fn validate_mask_references(&self) -> Result<(), Error> {
        let mut referenced = BTreeSet::new();
        for item in &self.annotations {
            if let AnnotationGeometry::Text {
                rect,
                mask_resource_id,
                ..
            } = &item.geometry
            {
                let res = self
                    .resources
                    .iter()
                    .find(|r| r.id == *mask_resource_id)
                    .ok_or(Error::InvalidReference)?;
                if res.role != ResourceRole::Mask
                    || i64::from(res.width) * 16 != i64::from(rect.width_16)
                    || i64::from(res.height) * 16 != i64::from(rect.height_16)
                    || !referenced.insert(mask_resource_id.as_str())
                {
                    return Err(Error::InvalidManifest("invalid text mask reference"));
                }
            }
        }
        for res in &self.resources {
            if res.role == ResourceRole::Mask && !referenced.contains(res.id.as_str()) {
                return Err(Error::InvalidManifest("unreferenced mask resource"));
            }
        }
        Ok(())
    }

    pub fn validate_supported_features(&self) -> Result<(), Error> {
        if self.annotations.iter().any(|a| !a.supported()) {
            return Err(Error::UnsupportedFeature(
                "annotation style or geometry".into(),
            ));
        }
        if let Some(first) = self.required_features.iter().find(|f| {
            !matches!(
                f.as_str(),
                "annotations-1" | "annotations-2" | "composite-1" | "scroll-1"
            )
        }) {
            return Err(Error::UnsupportedFeature(first.clone()));
        }
        Ok(())
    }

    pub fn advance_revision(
        &self,
        next_revision_id: UuidV4,
        crop: Rect,
        annotations: Vec<Annotation>,
        mut resources: Vec<ResourceEntry>,
    ) -> Result<Self, Error> {
        let next_revision = self
            .revision
            .checked_add(1)
            .ok_or(Error::InvalidManifest("revision counter overflow"))?;
        if next_revision_id == self.revision_id || next_revision_id == self.artifact_id {
            return Err(Error::InvalidManifest(
                "next revision_id must be fresh and distinct",
            ));
        }
        for res in &mut resources {
            if let Some(deriv) = &mut res.derivation {
                deriv.revision = next_revision;
            }
        }
        let next = Self {
            artifact_id: self.artifact_id.clone(),
            revision_id: next_revision_id,
            revision: next_revision,
            kind: self.kind,
            required_features: features_for(self.required_features.clone(), &annotations),
            source: self.source.clone(),
            crop,
            annotations,
            resources,
        };
        next.validate_semantics()?;
        Ok(next)
    }

    pub fn branch_history(
        &self,
        new_artifact_id: UuidV4,
        new_revision_id: UuidV4,
    ) -> Result<Self, Error> {
        if new_artifact_id == self.artifact_id
            || new_artifact_id == new_revision_id
            || new_artifact_id == self.revision_id
            || new_revision_id == self.revision_id
            || new_revision_id == self.artifact_id
        {
            return Err(Error::InvalidManifest(
                "branch requires a distinct new artifact_id and revision_id",
            ));
        }
        let mut resources = self.resources.clone();
        for res in &mut resources {
            if let Some(deriv) = &mut res.derivation {
                deriv.revision = 1;
            }
        }
        let branched = Self {
            artifact_id: new_artifact_id,
            revision_id: new_revision_id,
            revision: 1,
            kind: self.kind,
            required_features: self.required_features.clone(),
            source: self.source.clone(),
            crop: self.crop,
            annotations: self.annotations.clone(),
            resources,
        };
        branched.validate_semantics()?;
        Ok(branched)
    }

    pub fn to_json_bytes(&self) -> Result<Vec<u8>, Error> {
        self.validate_semantics()?;
        let mut root = BTreeMap::new();
        root.insert("format".into(), JsonValue::Str(FORMAT_NAME.into()));
        root.insert(
            "format_version".into(),
            JsonValue::Str(FORMAT_VERSION.into()),
        );
        root.insert(
            "artifact_id".into(),
            JsonValue::Str(self.artifact_id.as_str().into()),
        );
        root.insert(
            "revision_id".into(),
            JsonValue::Str(self.revision_id.as_str().into()),
        );
        root.insert("revision".into(), JsonValue::Uint(self.revision));
        root.insert("kind".into(), JsonValue::Str(self.kind.as_str().into()));
        root.insert(
            "required_features".into(),
            JsonValue::Array(
                self.required_features
                    .iter()
                    .map(|f| JsonValue::Str(f.clone()))
                    .collect(),
            ),
        );
        root.insert(
            "source".into(),
            match &self.source {
                None => JsonValue::Null,
                Some(src) => {
                    let mut m = BTreeMap::new();
                    m.insert(
                        "resource_id".into(),
                        JsonValue::Str(src.resource_id.clone()),
                    );
                    m.insert("bounds".into(), rect_to_json(src.bounds));
                    if let Some(map) = &src.composite {
                        m.insert("composite".into(), crate::composite::encode(map));
                    }
                    if let Some(scroll_meta) = &src.scroll {
                        m.insert("scroll".into(), crate::scroll::encode(scroll_meta));
                    }
                    m.insert(
                        "color_space".into(),
                        JsonValue::Str(COLOR_SPACE_SRGB.into()),
                    );
                    m.insert(
                        "conversion_confidence".into(),
                        JsonValue::Str(src.conversion_confidence.as_str().into()),
                    );
                    JsonValue::Object(m)
                }
            },
        );
        root.insert("crop".into(), rect_to_json(self.crop));
        root.insert(
            "annotations".into(),
            JsonValue::Array(self.annotations.iter().map(annotation_to_json).collect()),
        );
        root.insert(
            "resources".into(),
            JsonValue::Array(self.resources.iter().map(resource_to_json).collect()),
        );
        to_canonical_bytes(&JsonValue::Object(root))
    }
}

fn check_acyclic<'a>(
    id: &'a str,
    by_id: &BTreeMap<&'a str, &'a ResourceEntry>,
    state: &mut BTreeMap<&'a str, u8>,
) -> Result<(), Error> {
    match state.get(id).copied() {
        Some(2) => return Ok(()),
        Some(1) => return Err(Error::DerivationCycle),
        _ => {}
    }
    state.insert(id, 1);
    if let Some(res) = by_id.get(id) {
        if let Some(deriv) = &res.derivation {
            for input in &deriv.inputs {
                check_acyclic(input.as_str(), by_id, state)?;
            }
        }
    }
    state.insert(id, 2);
    Ok(())
}

fn validate_annotations(annotations: &[Annotation], bounds: Rect) -> Result<(), Error> {
    if annotations.iter().any(|a| !is_identifier(&a.id)) {
        return Err(Error::InvalidManifest("invalid annotation identifier"));
    }
    sightparcel_core::validate_annotations(annotations, bounds)
        .map_err(|_| Error::InvalidManifest("invalid annotation geometry, style, id or order"))
}

pub(crate) fn features_for(mut features: Vec<String>, annotations: &[Annotation]) -> Vec<String> {
    features.retain(|f| f != "annotations-1" && f != "annotations-2");
    if !annotations.is_empty() {
        if !features.iter().any(|f| f == "annotations-1") {
            features.push("annotations-1".into());
        }
        if annotations.iter().any(|a| a.uses_annotations_v2()) {
            features.push("annotations-2".into());
        }
    }
    features
}

pub(crate) fn rect_to_json(rect: Rect) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("x".into(), JsonValue::Int(rect.x()));
    m.insert("y".into(), JsonValue::Int(rect.y()));
    m.insert("width".into(), JsonValue::Uint(u64::from(rect.width())));
    m.insert("height".into(), JsonValue::Uint(u64::from(rect.height())));
    JsonValue::Object(m)
}

fn annotation_to_json(ann: &Annotation) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::Str(ann.id.clone()));
    m.insert("order".into(), JsonValue::Uint(u64::from(ann.order)));
    m.insert("visible".into(), JsonValue::Bool(ann.visible));
    m.insert(
        "stroke_width_p16".into(),
        JsonValue::Uint(u64::from(ann.stroke_width_16)),
    );
    let rgba = |c: [u8; 4]| {
        JsonValue::Array(
            c.into_iter()
                .map(|v| JsonValue::Uint(u64::from(v)))
                .collect(),
        )
    };
    m.insert("color".into(), rgba(ann.color));
    m.insert("fill".into(), ann.fill.map_or(JsonValue::Null, rgba));
    m.insert(
        "cap".into(),
        JsonValue::Str(
            match ann.cap {
                Cap::Round => "round",
                Cap::Butt => "butt",
            }
            .into(),
        ),
    );
    m.insert(
        "join".into(),
        JsonValue::Str(
            match ann.join {
                Join::Round => "round",
                Join::Bevel => "bevel",
            }
            .into(),
        ),
    );
    let mut geom = BTreeMap::new();
    match ann.geometry {
        AnnotationGeometry::Rect(r) => {
            geom.insert("kind".into(), JsonValue::Str("rect".into()));
            insert_subpixel_rect(&mut geom, r);
        }
        AnnotationGeometry::Ellipse(r) => {
            geom.insert("kind".into(), JsonValue::Str("ellipse".into()));
            insert_subpixel_rect(&mut geom, r);
        }
        AnnotationGeometry::Highlight(r) => {
            geom.insert("kind".into(), JsonValue::Str("highlight".into()));
            insert_subpixel_rect(&mut geom, r);
        }
        AnnotationGeometry::Redact(r) => {
            geom.insert("kind".into(), JsonValue::Str("redact".into()));
            insert_subpixel_rect(&mut geom, r);
        }
        AnnotationGeometry::Mosaic {
            rect,
            block_size_px,
        } => {
            geom.insert("kind".into(), JsonValue::Str("mosaic".into()));
            insert_subpixel_rect(&mut geom, rect);
            geom.insert(
                "block_size_px".into(),
                JsonValue::Uint(u64::from(block_size_px)),
            );
        }
        AnnotationGeometry::Step { rect, number } => {
            geom.insert("kind".into(), JsonValue::Str("step".into()));
            insert_subpixel_rect(&mut geom, rect);
            geom.insert("number".into(), JsonValue::Uint(u64::from(number)));
        }
        AnnotationGeometry::Text {
            rect,
            ref text,
            font_size_16,
            ref mask_resource_id,
        } => {
            geom.insert("kind".into(), JsonValue::Str("text".into()));
            insert_subpixel_rect(&mut geom, rect);
            geom.insert("text".into(), JsonValue::Str(text.clone()));
            geom.insert("font_family".into(), JsonValue::Str("system".into()));
            geom.insert(
                "font_size_p16".into(),
                JsonValue::Uint(u64::from(font_size_16)),
            );
            geom.insert(
                "mask_resource_id".into(),
                JsonValue::Str(mask_resource_id.clone()),
            );
        }
        AnnotationGeometry::Pen(ref points) => {
            geom.insert("kind".into(), JsonValue::Str("pen".into()));
            geom.insert(
                "points_p16".into(),
                JsonValue::Array(
                    points
                        .iter()
                        .map(|p| {
                            JsonValue::Array(vec![JsonValue::Int(p.x_16), JsonValue::Int(p.y_16)])
                        })
                        .collect(),
                ),
            );
        }
        AnnotationGeometry::Line { start, end } | AnnotationGeometry::Arrow { start, end } => {
            let kind = if matches!(ann.geometry, AnnotationGeometry::Line { .. }) {
                "line"
            } else {
                "arrow"
            };
            geom.insert("kind".into(), JsonValue::Str(kind.into()));
            geom.insert("start_x_16".into(), JsonValue::Int(start.x_16));
            geom.insert("start_y_16".into(), JsonValue::Int(start.y_16));
            geom.insert("end_x_16".into(), JsonValue::Int(end.x_16));
            geom.insert("end_y_16".into(), JsonValue::Int(end.y_16));
        }
    }
    m.insert("geometry".into(), JsonValue::Object(geom));
    JsonValue::Object(m)
}

fn insert_subpixel_rect(geom: &mut BTreeMap<String, JsonValue>, r: SubPixelRect) {
    geom.insert("x_16".into(), JsonValue::Int(r.x_16));
    geom.insert("y_16".into(), JsonValue::Int(r.y_16));
    geom.insert("width_16".into(), JsonValue::Uint(u64::from(r.width_16)));
    geom.insert("height_16".into(), JsonValue::Uint(u64::from(r.height_16)));
}

fn resource_to_json(res: &ResourceEntry) -> JsonValue {
    let mut m = BTreeMap::new();
    m.insert("id".into(), JsonValue::Str(res.id.clone()));
    m.insert("role".into(), JsonValue::Str(res.role.as_str().into()));
    m.insert("media_type".into(), JsonValue::Str(MEDIA_TYPE_PNG.into()));
    m.insert("sha256".into(), JsonValue::Str(res.sha256.clone()));
    m.insert("path".into(), JsonValue::Str(res.path.clone()));
    m.insert("byte_length".into(), JsonValue::Uint(res.byte_length));
    m.insert("width".into(), JsonValue::Uint(u64::from(res.width)));
    m.insert("height".into(), JsonValue::Uint(u64::from(res.height)));
    m.insert(
        "derivation".into(),
        match &res.derivation {
            None => JsonValue::Null,
            Some(d) => {
                let mut dm = BTreeMap::new();
                dm.insert(
                    "inputs".into(),
                    JsonValue::Array(d.inputs.iter().map(|i| JsonValue::Str(i.clone())).collect()),
                );
                dm.insert("recipe".into(), JsonValue::Str(d.recipe.clone()));
                dm.insert("revision".into(), JsonValue::Uint(d.revision));
                JsonValue::Object(dm)
            }
        },
    );
    JsonValue::Object(m)
}

pub(crate) fn require_exact_keys(
    obj: &BTreeMap<String, JsonValue>,
    expected: &[&str],
) -> Result<(), Error> {
    if obj.len() != expected.len() || !expected.iter().all(|k| obj.contains_key(*k)) {
        return Err(Error::InvalidManifest("missing or unexpected JSON field"));
    }
    Ok(())
}

pub(crate) fn req_str<'a>(
    obj: &'a BTreeMap<String, JsonValue>,
    key: &str,
) -> Result<&'a str, Error> {
    obj.get(key)
        .and_then(JsonValue::as_str)
        .ok_or(Error::InvalidManifest("expected string field"))
}

fn req_u64(obj: &BTreeMap<String, JsonValue>, key: &str) -> Result<u64, Error> {
    obj.get(key)
        .and_then(JsonValue::as_u64)
        .ok_or(Error::InvalidManifest("expected unsigned integer field"))
}

fn req_i64(obj: &BTreeMap<String, JsonValue>, key: &str) -> Result<i64, Error> {
    obj.get(key)
        .and_then(JsonValue::as_i64)
        .ok_or(Error::InvalidManifest("expected signed integer field"))
}

pub(crate) fn req_u32(obj: &BTreeMap<String, JsonValue>, key: &str) -> Result<u32, Error> {
    obj.get(key)
        .and_then(JsonValue::as_u32)
        .ok_or(Error::InvalidManifest("expected u32 field"))
}

fn parse_required_features(val: Option<&JsonValue>) -> Result<Vec<String>, Error> {
    let items = val
        .and_then(JsonValue::as_array)
        .ok_or(Error::InvalidManifest("required_features must be an array"))?;
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let s = item
            .as_str()
            .ok_or(Error::InvalidManifest("feature name must be a string"))?;
        out.push(s.to_owned());
    }
    Ok(out)
}

pub(crate) fn parse_rect(val: Option<&JsonValue>) -> Result<Rect, Error> {
    let obj = val
        .and_then(JsonValue::as_object)
        .ok_or(Error::InvalidManifest("rect must be an object"))?;
    require_exact_keys(obj, &["height", "width", "x", "y"])?;
    Rect::new(
        req_i64(obj, "x")?,
        req_i64(obj, "y")?,
        req_u32(obj, "width")?,
        req_u32(obj, "height")?,
    )
    .map_err(|_| Error::InvalidManifest("invalid rect coordinates or extents"))
}

fn parse_source(val: Option<&JsonValue>) -> Result<Option<SourceInfo>, Error> {
    match val {
        Some(JsonValue::Null) => Ok(None),
        Some(JsonValue::Object(obj)) => {
            let mut keys = vec![
                "bounds",
                "color_space",
                "conversion_confidence",
                "resource_id",
            ];
            let composite = obj
                .get("composite")
                .map(crate::composite::parse)
                .transpose()?;
            if composite.is_some() {
                keys.push("composite");
            }
            let scroll = obj.get("scroll").map(crate::scroll::parse).transpose()?;
            if scroll.is_some() {
                keys.push("scroll");
            }
            require_exact_keys(obj, &keys)?;
            if req_str(obj, "color_space")? != COLOR_SPACE_SRGB {
                return Err(Error::InvalidManifest("unsupported source color_space"));
            }
            Ok(Some(SourceInfo {
                composite,
                scroll,
                resource_id: req_str(obj, "resource_id")?.to_owned(),
                bounds: parse_rect(obj.get("bounds"))?,
                conversion_confidence: ConversionConfidence::parse(req_str(
                    obj,
                    "conversion_confidence",
                )?)?,
            }))
        }
        _ => Err(Error::InvalidManifest("source must be null or an object")),
    }
}

fn parse_annotations(val: Option<&JsonValue>) -> Result<Vec<Annotation>, Error> {
    let items = val
        .and_then(JsonValue::as_array)
        .ok_or(Error::InvalidManifest("annotations must be an array"))?;
    if items.len() > 4096 {
        return Err(Error::InvalidManifest("too many annotations"));
    }
    let mut point_count = 0;
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let obj = item
            .as_object()
            .ok_or(Error::InvalidManifest("annotation must be an object"))?;
        require_exact_keys(
            obj,
            &[
                "cap",
                "color",
                "fill",
                "geometry",
                "id",
                "join",
                "order",
                "stroke_width_p16",
                "visible",
            ],
        )?;
        let rgba = |v: &JsonValue| -> Result<[u8; 4], Error> {
            let values = v
                .as_array()
                .filter(|c| c.len() == 4)
                .ok_or(Error::InvalidManifest("expected RGBA"))?;
            let mut c = [0; 4];
            for (byte, v) in c.iter_mut().zip(values) {
                *byte = v.as_u8().ok_or(Error::InvalidManifest("bad channel"))?;
            }
            Ok(c)
        };
        let color = rgba(&obj["color"])?;
        let fill = match &obj["fill"] {
            JsonValue::Null => None,
            v => Some(rgba(v)?),
        };
        let cap = match req_str(obj, "cap")? {
            "round" => Cap::Round,
            "butt" => Cap::Butt,
            _ => return Err(Error::InvalidManifest("invalid cap")),
        };
        let join = match req_str(obj, "join")? {
            "round" => Join::Round,
            "bevel" => Join::Bevel,
            _ => return Err(Error::InvalidManifest("invalid join")),
        };
        let visible = obj
            .get("visible")
            .and_then(JsonValue::as_bool)
            .ok_or(Error::InvalidManifest("annotation visible must be a bool"))?;
        let geom_obj = obj
            .get("geometry")
            .and_then(JsonValue::as_object)
            .ok_or(Error::InvalidManifest("annotation geometry must be object"))?;
        let geometry = match req_str(geom_obj, "kind")? {
            kind @ ("rect" | "ellipse" | "highlight" | "redact") => {
                require_exact_keys(geom_obj, &["height_16", "kind", "width_16", "x_16", "y_16"])?;
                let rect = SubPixelRect {
                    x_16: req_i64(geom_obj, "x_16")?,
                    y_16: req_i64(geom_obj, "y_16")?,
                    width_16: req_u32(geom_obj, "width_16")?,
                    height_16: req_u32(geom_obj, "height_16")?,
                };
                match kind {
                    "rect" => AnnotationGeometry::Rect(rect),
                    "ellipse" => AnnotationGeometry::Ellipse(rect),
                    "highlight" => AnnotationGeometry::Highlight(rect),
                    _ => AnnotationGeometry::Redact(rect),
                }
            }
            "mosaic" => {
                require_exact_keys(
                    geom_obj,
                    &[
                        "block_size_px",
                        "height_16",
                        "kind",
                        "width_16",
                        "x_16",
                        "y_16",
                    ],
                )?;
                let rect = SubPixelRect {
                    x_16: req_i64(geom_obj, "x_16")?,
                    y_16: req_i64(geom_obj, "y_16")?,
                    width_16: req_u32(geom_obj, "width_16")?,
                    height_16: req_u32(geom_obj, "height_16")?,
                };
                AnnotationGeometry::Mosaic {
                    rect,
                    block_size_px: req_u32(geom_obj, "block_size_px")?,
                }
            }
            "step" => {
                require_exact_keys(
                    geom_obj,
                    &["height_16", "kind", "number", "width_16", "x_16", "y_16"],
                )?;
                let rect = SubPixelRect {
                    x_16: req_i64(geom_obj, "x_16")?,
                    y_16: req_i64(geom_obj, "y_16")?,
                    width_16: req_u32(geom_obj, "width_16")?,
                    height_16: req_u32(geom_obj, "height_16")?,
                };
                AnnotationGeometry::Step {
                    rect,
                    number: req_u32(geom_obj, "number")?,
                }
            }
            "text" => {
                require_exact_keys(
                    geom_obj,
                    &[
                        "font_family",
                        "font_size_p16",
                        "height_16",
                        "kind",
                        "mask_resource_id",
                        "text",
                        "width_16",
                        "x_16",
                        "y_16",
                    ],
                )?;
                if req_str(geom_obj, "font_family")? != "system" {
                    return Err(Error::InvalidManifest("unsupported text font_family"));
                }
                let rect = SubPixelRect {
                    x_16: req_i64(geom_obj, "x_16")?,
                    y_16: req_i64(geom_obj, "y_16")?,
                    width_16: req_u32(geom_obj, "width_16")?,
                    height_16: req_u32(geom_obj, "height_16")?,
                };
                AnnotationGeometry::Text {
                    rect,
                    text: req_str(geom_obj, "text")?.to_owned(),
                    font_size_16: req_u32(geom_obj, "font_size_p16")?,
                    mask_resource_id: req_str(geom_obj, "mask_resource_id")?.to_owned(),
                }
            }
            kind @ ("line" | "arrow") => {
                require_exact_keys(
                    geom_obj,
                    &["end_x_16", "end_y_16", "kind", "start_x_16", "start_y_16"],
                )?;
                let start = SubPixelPoint {
                    x_16: req_i64(geom_obj, "start_x_16")?,
                    y_16: req_i64(geom_obj, "start_y_16")?,
                };
                let end = SubPixelPoint {
                    x_16: req_i64(geom_obj, "end_x_16")?,
                    y_16: req_i64(geom_obj, "end_y_16")?,
                };
                if kind == "line" {
                    AnnotationGeometry::Line { start, end }
                } else {
                    AnnotationGeometry::Arrow { start, end }
                }
            }
            "pen" => {
                require_exact_keys(geom_obj, &["kind", "points_p16"])?;
                let bad = Error::InvalidManifest("invalid pen points");
                let list = geom_obj["points_p16"]
                    .as_array()
                    .filter(|p| (2..=8192).contains(&p.len()))
                    .ok_or(bad)?;
                point_count += list.len();
                if point_count > 65536 {
                    return Err(Error::InvalidManifest("too many points"));
                }
                let mut points = Vec::with_capacity(list.len());
                for pair in list {
                    let coords = pair
                        .as_array()
                        .filter(|v| v.len() == 2)
                        .ok_or(Error::InvalidManifest("invalid pen point"))?;
                    let coord = |i: usize| {
                        coords[i]
                            .as_i64()
                            .ok_or(Error::InvalidManifest("invalid pen coordinate"))
                    };
                    points.push(SubPixelPoint {
                        x_16: coord(0)?,
                        y_16: coord(1)?,
                    });
                }
                AnnotationGeometry::Pen(points)
            }
            _ => return Err(Error::InvalidManifest("unknown annotation geometry kind")),
        };
        out.push(Annotation {
            id: req_str(obj, "id")?.to_owned(),
            order: req_u32(obj, "order")?,
            visible,
            stroke_width_16: req_u32(obj, "stroke_width_p16")?,
            color,
            fill,
            cap,
            join,
            geometry,
        });
    }
    Ok(out)
}

fn parse_resources(val: Option<&JsonValue>) -> Result<Vec<ResourceEntry>, Error> {
    let items = val
        .and_then(JsonValue::as_array)
        .ok_or(Error::InvalidManifest("resources must be an array"))?;
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let obj = item
            .as_object()
            .ok_or(Error::InvalidManifest("resource entry must be an object"))?;
        require_exact_keys(
            obj,
            &[
                "byte_length",
                "derivation",
                "height",
                "id",
                "media_type",
                "path",
                "role",
                "sha256",
                "width",
            ],
        )?;
        if req_str(obj, "media_type")? != MEDIA_TYPE_PNG {
            return Err(Error::InvalidManifest("unsupported resource media_type"));
        }
        let derivation = match obj.get("derivation") {
            Some(JsonValue::Null) => None,
            Some(JsonValue::Object(dm)) => {
                require_exact_keys(dm, &["inputs", "recipe", "revision"])?;
                let arr = dm
                    .get("inputs")
                    .and_then(JsonValue::as_array)
                    .ok_or(Error::InvalidManifest("derivation inputs must be array"))?;
                let mut inputs = Vec::with_capacity(arr.len());
                for i in arr {
                    inputs.push(
                        i.as_str()
                            .ok_or(Error::InvalidManifest("input id must be string"))?
                            .to_owned(),
                    );
                }
                Some(Derivation {
                    inputs,
                    recipe: req_str(dm, "recipe")?.to_owned(),
                    revision: req_u64(dm, "revision")?,
                })
            }
            _ => {
                return Err(Error::InvalidManifest(
                    "derivation must be null or an object",
                ))
            }
        };
        out.push(ResourceEntry {
            id: req_str(obj, "id")?.to_owned(),
            role: ResourceRole::parse(req_str(obj, "role")?)?,
            sha256: req_str(obj, "sha256")?.to_owned(),
            path: req_str(obj, "path")?.to_owned(),
            byte_length: req_u64(obj, "byte_length")?,
            width: req_u32(obj, "width")?,
            height: req_u32(obj, "height")?,
            derivation,
        });
    }
    Ok(out)
}

pub(crate) fn hex_encode(bytes: &[u8]) -> String {
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(bytes.len() * 2);
    for &b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0x0f) as usize] as char);
    }
    out
}

pub(crate) fn is_sha256_hex(s: &str) -> bool {
    s.len() == 64 && s.bytes().all(is_lower_hex)
}

fn is_lower_hex(b: u8) -> bool {
    matches!(b, b'0'..=b'9' | b'a'..=b'f')
}

fn is_identifier(s: &str) -> bool {
    let bytes = s.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= 64
        && bytes[0].is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|&b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

fn is_slug(s: &str) -> bool {
    let bytes = s.as_bytes();
    if bytes.is_empty() || bytes.len() > 64 || bytes[0] == b'-' || bytes[bytes.len() - 1] == b'-' {
        return false;
    }
    let mut prev_hyphen = false;
    for &b in bytes {
        if b == b'-' {
            if prev_hyphen {
                return false;
            }
            prev_hyphen = true;
        } else if matches!(b, b'a'..=b'z' | b'0'..=b'9') {
            prev_hyphen = false;
        } else {
            return false;
        }
    }
    true
}
