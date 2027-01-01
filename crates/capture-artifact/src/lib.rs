//! Ordinary static PNG output and optional CaptureArtifact 0.1 directories.
#![forbid(unsafe_code)]

mod commit;
#[cfg(feature = "directory")]
mod composite;
#[cfg(feature = "directory")]
mod directory;
#[cfg(feature = "directory")]
mod import;
#[cfg(feature = "directory")]
mod json;
#[cfg(feature = "directory")]
mod manifest;
mod png_io;
#[cfg(feature = "directory")]
mod scroll;

pub use commit::save_new;
#[cfg(feature = "directory")]
pub use directory::{
    commit_directory, prepare_directory, prepare_revision, prepare_revision_with_masks,
    read_canvas, read_canvas_with_masks, read_resource_pixels, render_directory,
    validate_directory, ArtifactSpec, DerivedResourceSpec, MaskResourceSpec, PreparedArtifact,
    Revision,
};
#[cfg(feature = "directory")]
pub use import::{import_png_file, verify_share_directory, verify_share_png, ImportedPng};
#[cfg(feature = "directory")]
pub use json::{MAX_JSON_DEPTH, MAX_MANIFEST_BYTES};
#[cfg(feature = "directory")]
pub use manifest::{
    Annotation, AnnotationGeometry, ArtifactKind, Cap, ConversionConfidence, Derivation, Join,
    Manifest, ResourceEntry, ResourceRole, SourceInfo, SubPixelPoint, SubPixelRect, UuidV4,
    FORMAT_NAME, FORMAT_VERSION, MAX_RESOURCES, MAX_RESOURCE_BYTES, MAX_TOTAL_RESOURCE_BYTES,
    SUBPIXEL_SCALE,
};
pub use png_io::{encode_png, EncodedPng};
#[cfg(feature = "directory")]
pub use scroll::ScrollMetadata;

use sightparcel_core::{Operation, Session};
use std::{fmt, io};

#[derive(Debug)]
pub enum Error {
    Core(sightparcel_core::Error),
    Encoding(png::EncodingError),
    InvalidPng,
    InvalidDestination,
    StageChanged,
    Io(io::Error),
    #[cfg(feature = "directory")]
    UncommittedDirectory,
    #[cfg(feature = "directory")]
    LinkNotAllowed,
    #[cfg(feature = "directory")]
    UnsupportedFilesystem,
    #[cfg(feature = "directory")]
    InvalidDirectory(&'static str),
    #[cfg(feature = "directory")]
    InvalidManifest(&'static str),
    #[cfg(feature = "directory")]
    ResourceConflict,
    #[cfg(feature = "directory")]
    InvalidReference,
    #[cfg(feature = "directory")]
    DerivationCycle,
    #[cfg(feature = "directory")]
    StaleDerivation,
    #[cfg(feature = "directory")]
    ResourceMismatch,
    #[cfg(feature = "directory")]
    UnsupportedFeature(String),
    #[cfg(feature = "directory")]
    UnsupportedColorSpace,
    #[cfg(feature = "directory")]
    UnsupportedPngFormat,
    #[cfg(feature = "directory")]
    UnflattenedAnnotations,
    #[cfg(feature = "directory")]
    ShareLeakage(&'static str),
}

impl From<sightparcel_core::Error> for Error {
    fn from(error: sightparcel_core::Error) -> Self {
        Self::Core(error)
    }
}

impl From<io::Error> for Error {
    fn from(error: io::Error) -> Self {
        Self::Io(error)
    }
}

impl From<png::EncodingError> for Error {
    fn from(error: png::EncodingError) -> Self {
        Self::Encoding(error)
    }
}

impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Core(e) => e.fmt(f),
            Self::Encoding(e) => e.fmt(f),
            Self::InvalidPng => f.write_str("PNG readback failed"),
            Self::InvalidDestination => f.write_str("expected a file in a controlled directory"),
            Self::StageChanged => f.write_str("staging file identity changed"),
            Self::Io(e) => e.fmt(f),
            #[cfg(feature = "directory")]
            Self::UncommittedDirectory => f.write_str("artifact directory is uncommitted"),
            #[cfg(feature = "directory")]
            Self::LinkNotAllowed => f.write_str("symlinks and reparse points are not allowed"),
            #[cfg(feature = "directory")]
            Self::UnsupportedFilesystem => f.write_str("filesystem lacks required no-follow check"),
            #[cfg(feature = "directory")]
            Self::InvalidDirectory(msg) => write!(f, "invalid artifact directory: {msg}"),
            #[cfg(feature = "directory")]
            Self::InvalidManifest(msg) => write!(f, "invalid manifest: {msg}"),
            #[cfg(feature = "directory")]
            Self::ResourceConflict => f.write_str("conflicting resource declaration"),
            #[cfg(feature = "directory")]
            Self::InvalidReference => f.write_str("missing or invalid resource reference"),
            #[cfg(feature = "directory")]
            Self::DerivationCycle => f.write_str("cycle in resource derivation graph"),
            #[cfg(feature = "directory")]
            Self::StaleDerivation => f.write_str("derived resource revision does not match"),
            #[cfg(feature = "directory")]
            Self::ResourceMismatch => f.write_str("resource length, hash or dimensions mismatch"),
            #[cfg(feature = "directory")]
            Self::UnsupportedFeature(feat) => write!(f, "unsupported required feature: {feat}"),
            #[cfg(feature = "directory")]
            Self::UnsupportedColorSpace => {
                f.write_str("unsupported or unverified PNG color profile")
            }
            #[cfg(feature = "directory")]
            Self::UnsupportedPngFormat => {
                f.write_str("unsupported PNG bit depth, color type or interlacing")
            }
            #[cfg(feature = "directory")]
            Self::UnflattenedAnnotations => {
                f.write_str("visible annotations require explicit flattening before sharing")
            }
            #[cfg(feature = "directory")]
            Self::ShareLeakage(msg) => write!(f, "share output failed leakage verification: {msg}"),
        }
    }
}

impl std::error::Error for Error {}

/// A racing cancellation may win even as preparation returns an error.
fn prepare<T>(
    session: &mut Session,
    op: &Operation,
    work: impl FnOnce() -> Result<T, Error>,
) -> Result<T, Error> {
    session.check(op)?;
    match work() {
        Ok(value) => {
            session.check(op)?;
            Ok(value)
        }
        Err(error) => {
            session.fail_preparation(op)?;
            Err(error)
        }
    }
}
