//! Explicit local file import, export, validation and verified share CLI.
#![forbid(unsafe_code)]

use sightparcel_artifact::{
    commit_directory, encode_png, import_png_file, prepare_directory, read_resource_pixels,
    save_new, validate_directory, verify_share_directory, verify_share_png, ArtifactKind,
    ArtifactSpec, DerivedResourceSpec, Error as ArtifactError, Manifest, ResourceRole, UuidV4,
};
use sightparcel_core::{Budget, Cancellation, Pixels, Rect, Session};
use std::{
    ffi::OsString,
    hash::{BuildHasher, RandomState},
    io::Write,
    path::{Path, PathBuf},
    sync::atomic::{AtomicU64, Ordering},
};

pub const EXIT_OK: u8 = 0;
pub const EXIT_ERROR: u8 = 1;
pub const EXIT_USAGE: u8 = 2;
pub const EXIT_UNSUPPORTED: u8 = 3;

const USAGE: &str = "\
Usage:
  sightparcel-cli validate <input.capart>
  sightparcel-cli import <input.png> <output.capart> [--crop X,Y,W,H] [--flattened-share]
  sightparcel-cli export-png <input.capart> <output.png> [--resource <id>]
  sightparcel-cli share <input.capart> <output.png | output.capart>
  sightparcel-cli --help
";

enum CliError {
    Usage(String),
    Artifact(ArtifactError),
}

impl From<ArtifactError> for CliError {
    fn from(err: ArtifactError) -> Self {
        Self::Artifact(err)
    }
}

impl From<sightparcel_core::Error> for CliError {
    fn from(err: sightparcel_core::Error) -> Self {
        Self::Artifact(ArtifactError::Core(err))
    }
}

pub fn run<I, W1, W2>(args: I, stdout: &mut W1, stderr: &mut W2) -> u8
where
    I: IntoIterator<Item = OsString>,
    W1: Write,
    W2: Write,
{
    let mut iter = args.into_iter();
    let _program = iter.next();
    let rest: Vec<OsString> = iter.collect();
    if rest.is_empty() {
        let _ = write!(stderr, "missing subcommand\n{USAGE}");
        return EXIT_USAGE;
    }
    let first = rest[0].to_string_lossy();
    if first == "--help" || first == "-h" {
        let _ = write!(stdout, "{USAGE}");
        return EXIT_OK;
    }
    let result = match first.as_ref() {
        "validate" => cmd_validate(&rest[1..], stdout),
        "import" => cmd_import(&rest[1..], stdout),
        "export-png" => cmd_export_png(&rest[1..], stdout),
        "share" => cmd_share(&rest[1..], stdout),
        other => Err(CliError::Usage(format!("unknown subcommand: {other}"))),
    };
    match result {
        Ok(()) => EXIT_OK,
        Err(CliError::Usage(msg)) => {
            let _ = writeln!(stderr, "usage error: {msg}\n{USAGE}");
            EXIT_USAGE
        }
        Err(CliError::Artifact(err)) => {
            let code = match &err {
                ArtifactError::UnsupportedFeature(_)
                | ArtifactError::UnsupportedColorSpace
                | ArtifactError::UnsupportedPngFormat
                | ArtifactError::UnflattenedAnnotations
                | ArtifactError::UnsupportedFilesystem => EXIT_UNSUPPORTED,
                _ => EXIT_ERROR,
            };
            let _ = writeln!(stderr, "error: {err}");
            code
        }
    }
}

fn reject_uri(arg: &OsString) -> Result<PathBuf, CliError> {
    let lossy = arg.to_string_lossy();
    let lower = lossy.to_ascii_lowercase();
    if lower.starts_with("http://")
        || lower.starts_with("https://")
        || lower.starts_with("file://")
        || lossy.is_empty()
    {
        return Err(CliError::Usage(format!(
            "expected a local filesystem path, not URI/empty: {lossy}"
        )));
    }
    Ok(PathBuf::from(arg))
}

fn cmd_validate<W: Write>(args: &[OsString], stdout: &mut W) -> Result<(), CliError> {
    if args.len() != 1 {
        return Err(CliError::Usage(
            "validate expects exactly one <input.capart> argument".into(),
        ));
    }
    let input = reject_uri(&args[0])?;
    let budget = Budget::default();
    let cancel = Cancellation::default();
    let manifest = validate_directory(&input, &budget, &cancel)?;
    write_manifest_json(stdout, "validate", &manifest)?;
    Ok(())
}

fn cmd_import<W: Write>(args: &[OsString], stdout: &mut W) -> Result<(), CliError> {
    if args.len() < 2 {
        return Err(CliError::Usage(
            "import expects <input.png> <output.capart> [--crop X,Y,W,H] [--flattened-share]"
                .into(),
        ));
    }
    let input = reject_uri(&args[0])?;
    let output = reject_uri(&args[1])?;
    let mut crop_opt: Option<Rect> = None;
    let mut flattened_share = false;
    let mut idx = 2;
    while idx < args.len() {
        let flag = args[idx].to_string_lossy();
        match flag.as_ref() {
            "--flattened-share" => {
                if flattened_share {
                    return Err(CliError::Usage("duplicate --flattened-share".into()));
                }
                flattened_share = true;
                idx += 1;
            }
            "--crop" => {
                if crop_opt.is_some() || idx + 1 >= args.len() {
                    return Err(CliError::Usage(
                        "--crop requires a single X,Y,W,H value".into(),
                    ));
                }
                crop_opt = Some(parse_rect_arg(&args[idx + 1].to_string_lossy())?);
                idx += 2;
            }
            other => return Err(CliError::Usage(format!("unknown flag for import: {other}"))),
        }
    }

    let budget = Budget::default();
    let mut session = Session::default();
    let cap = session.acquire()?;
    let imported = import_png_file(&input, &budget, cap.cancellation())?;
    let crop = crop_opt.unwrap_or_else(|| imported.pixels.bounds());
    let cropped = imported.pixels.crop(crop, cap.cancellation())?;
    let (artifact_id, revision_id) = fresh_id_pair();
    session.acquired(&cap)?;
    let op = session.prepare(&cap)?;

    let forbidden_owned = forbidden_path_tokens(&input, &output);
    let forbidden: Vec<&str> = forbidden_owned.iter().map(String::as_str).collect();

    let verified = if flattened_share {
        drop(imported.pixels);
        let prepared = prepare_directory(
            &mut session,
            &op,
            ArtifactSpec::FlattenedShare {
                artifact_id,
                revision_id,
                revision: 1,
                required_features: vec![],
                rendered_id: "rendered".into(),
                rendered_pixels: &cropped,
            },
        )?;
        commit_directory(&mut session, &prepared, &output)?;
        drop(prepared);
        verify_share_directory(
            &output,
            &cropped,
            &forbidden,
            &budget,
            &Cancellation::default(),
        )?
    } else {
        let prepared = prepare_directory(
            &mut session,
            &op,
            ArtifactSpec::Editable {
                artifact_id,
                revision_id,
                revision: 1,
                required_features: vec![],
                source_id: "src".into(),
                source_pixels: &imported.pixels,
                conversion_confidence: imported.conversion_confidence,
                crop,
                annotations: vec![],
                derived: vec![DerivedResourceSpec {
                    id: "rendered".into(),
                    role: ResourceRole::Rendered,
                    pixels: &cropped,
                    inputs: vec!["src".into()],
                    recipe: "crop".into(),
                }],
            },
        )?;
        commit_directory(&mut session, &prepared, &output)?;
        drop(prepared);
        let manifest = validate_directory(&output, &budget, &Cancellation::default())?;
        let manifest_raw =
            std::fs::read(output.join("manifest.json")).map_err(ArtifactError::Io)?;
        for token in &forbidden {
            if !token.is_empty()
                && manifest_raw
                    .windows(token.len())
                    .any(|w| w == token.as_bytes())
            {
                return Err(CliError::Artifact(ArtifactError::ShareLeakage(
                    "filesystem path leaked into manifest",
                )));
            }
        }
        manifest
    };

    write_manifest_json(stdout, "import", &verified)?;
    Ok(())
}

fn cmd_export_png<W: Write>(args: &[OsString], stdout: &mut W) -> Result<(), CliError> {
    if args.len() < 2 {
        return Err(CliError::Usage(
            "export-png expects <input.capart> <output.png> [--resource <id>]".into(),
        ));
    }
    let input = reject_uri(&args[0])?;
    let output = reject_uri(&args[1])?;
    let mut resource_opt: Option<String> = None;
    let mut idx = 2;
    while idx < args.len() {
        let flag = args[idx].to_string_lossy();
        if flag == "--resource" && resource_opt.is_none() && idx + 1 < args.len() {
            resource_opt = Some(args[idx + 1].to_string_lossy().into_owned());
            idx += 2;
        } else {
            return Err(CliError::Usage(format!(
                "invalid arguments for export-png near: {flag}"
            )));
        }
    }

    let budget = Budget::default();
    let cancel = Cancellation::default();
    let manifest = validate_directory(&input, &budget, &cancel)?;
    let chosen_id = match resource_opt {
        Some(id) => id,
        None => select_default_export_resource(&manifest)?,
    };

    let mut session = Session::default();
    let cap = session.acquire()?;
    let (_, pixels) = read_resource_pixels(&input, &chosen_id, &budget, cap.cancellation())?;
    session.acquired(&cap)?;
    let op = session.prepare(&cap)?;
    let encoded = encode_png(&mut session, &op, &pixels)?;
    save_new(&mut session, &encoded, &output)?;
    drop(encoded);

    let forbidden_owned = forbidden_path_tokens(&input, &output);
    let forbidden: Vec<&str> = forbidden_owned.iter().map(String::as_str).collect();
    verify_share_png(&output, &pixels, &forbidden, &budget, &cancel)?;

    let _ = writeln!(
        stdout,
        "{{\"command\":\"export-png\",\"status\":\"ok\",\"resource_id\":\"{}\",\"width\":{},\"height\":{}}}",
        json_escape(&chosen_id),
        pixels.bounds().width(),
        pixels.bounds().height(),
    );
    Ok(())
}

fn cmd_share<W: Write>(args: &[OsString], stdout: &mut W) -> Result<(), CliError> {
    if args.len() != 2 {
        return Err(CliError::Usage(
            "share expects <input.capart> <output.png | output.capart>".into(),
        ));
    }
    let input = reject_uri(&args[0])?;
    let output = reject_uri(&args[1])?;
    let out_name = output
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| CliError::Usage("invalid output filename".into()))?;
    let output_is_capart = out_name.ends_with(".capart");
    let output_is_png = out_name.to_ascii_lowercase().ends_with(".png");
    if !output_is_capart && !output_is_png {
        return Err(CliError::Usage(
            "share output must end with .png or .capart".into(),
        ));
    }

    let budget = Budget::default();
    let cancel = Cancellation::default();
    let manifest = validate_directory(&input, &budget, &cancel)?;

    let rendered_entry = manifest
        .resources
        .iter()
        .find(|r| r.role == ResourceRole::Rendered);
    let has_visible_annotations = manifest.annotations.iter().any(|a| a.visible);
    if has_visible_annotations {
        let is_flattened = rendered_entry
            .and_then(|r| r.derivation.as_ref())
            .is_some_and(|d| d.recipe == "flatten");
        if !is_flattened {
            return Err(CliError::Artifact(ArtifactError::UnflattenedAnnotations));
        }
    }

    let mut session = Session::default();
    let cap = session.acquire()?;
    let share_pixels = match rendered_entry {
        Some(entry) => {
            let (_, px) = read_resource_pixels(&input, &entry.id, &budget, cap.cancellation())?;
            reorigin_zero(&px, &budget, cap.cancellation())?
        }
        None => {
            let src = manifest
                .source
                .as_ref()
                .ok_or(ArtifactError::InvalidReference)?;
            let (_, src_px) =
                read_resource_pixels(&input, &src.resource_id, &budget, cap.cancellation())?;
            let cropped = src_px.crop(manifest.crop, cap.cancellation())?;
            drop(src_px);
            reorigin_zero(&cropped, &budget, cap.cancellation())?
        }
    };

    let mut forbidden_owned = forbidden_path_tokens(&input, &output);
    for ann in &manifest.annotations {
        if !ann.visible {
            forbidden_owned.push(ann.id.clone());
        }
    }
    if manifest.kind == ArtifactKind::Editable {
        if let Some(src) = &manifest.source {
            if let Some(src_res) = manifest.resources.iter().find(|r| r.id == src.resource_id) {
                let same_hash_as_rendered =
                    rendered_entry.is_some_and(|r| r.sha256 == src_res.sha256);
                if !same_hash_as_rendered {
                    forbidden_owned.push(src_res.sha256.clone());
                }
            }
        }
    }
    let forbidden: Vec<&str> = forbidden_owned.iter().map(String::as_str).collect();

    session.acquired(&cap)?;
    let op = session.prepare(&cap)?;

    if output_is_png {
        let encoded = encode_png(&mut session, &op, &share_pixels)?;
        save_new(&mut session, &encoded, &output)?;
        drop(encoded);
        verify_share_png(&output, &share_pixels, &forbidden, &budget, &cancel)?;
        let _ = writeln!(
            stdout,
            "{{\"command\":\"share\",\"status\":\"ok\",\"format\":\"png\",\"width\":{},\"height\":{}}}",
            share_pixels.bounds().width(),
            share_pixels.bounds().height(),
        );
    } else {
        let (mut artifact_id, mut revision_id) = fresh_id_pair();
        while artifact_id == manifest.artifact_id || revision_id == manifest.revision_id {
            (artifact_id, revision_id) = fresh_id_pair();
        }
        let prepared = prepare_directory(
            &mut session,
            &op,
            ArtifactSpec::FlattenedShare {
                artifact_id,
                revision_id,
                revision: 1,
                required_features: vec![],
                rendered_id: "rendered".into(),
                rendered_pixels: &share_pixels,
            },
        )?;
        commit_directory(&mut session, &prepared, &output)?;
        drop(prepared);
        let verified =
            verify_share_directory(&output, &share_pixels, &forbidden, &budget, &cancel)?;
        if verified.artifact_id == manifest.artifact_id {
            return Err(CliError::Artifact(ArtifactError::ShareLeakage(
                "share directory reused source artifact_id",
            )));
        }
        write_manifest_json(stdout, "share", &verified)?;
    }
    Ok(())
}

fn reorigin_zero(
    pixels: &Pixels,
    budget: &Budget,
    cancel: &Cancellation,
) -> Result<Pixels, ArtifactError> {
    let bounds = Rect::new(0, 0, pixels.bounds().width(), pixels.bounds().height())?;
    Ok(Pixels::from_rgba(
        budget,
        bounds,
        pixels.stride(),
        pixels.bytes(),
        cancel,
    )?)
}

fn select_default_export_resource(manifest: &Manifest) -> Result<String, ArtifactError> {
    if let Some(rendered) = manifest
        .resources
        .iter()
        .find(|r| r.role == ResourceRole::Rendered)
    {
        return Ok(rendered.id.clone());
    }
    if let Some(src) = &manifest.source {
        return Ok(src.resource_id.clone());
    }
    manifest
        .resources
        .first()
        .map(|r| r.id.clone())
        .ok_or(ArtifactError::InvalidReference)
}

fn parse_rect_arg(text: &str) -> Result<Rect, CliError> {
    let parts: Vec<&str> = text.split(',').collect();
    if parts.len() != 4 {
        return Err(CliError::Usage(format!(
            "invalid --crop '{text}', expected X,Y,W,H"
        )));
    }
    let x = parts[0]
        .parse::<i64>()
        .map_err(|_| CliError::Usage("invalid crop x".into()))?;
    let y = parts[1]
        .parse::<i64>()
        .map_err(|_| CliError::Usage("invalid crop y".into()))?;
    let w = parts[2]
        .parse::<u32>()
        .map_err(|_| CliError::Usage("invalid crop width".into()))?;
    let h = parts[3]
        .parse::<u32>()
        .map_err(|_| CliError::Usage("invalid crop height".into()))?;
    Rect::new(x, y, w, h).map_err(|e| CliError::Usage(format!("invalid crop rect: {e}")))
}

fn fresh_id_pair() -> (UuidV4, UuidV4) {
    let a = fresh_uuid();
    let mut b = fresh_uuid();
    while b == a {
        b = fresh_uuid();
    }
    (a, b)
}

fn fresh_uuid() -> UuidV4 {
    static COUNTER: AtomicU64 = AtomicU64::new(1);
    let seq = COUNTER.fetch_add(1, Ordering::Relaxed);
    let pid = std::process::id();
    let h1 = RandomState::new().hash_one((pid, seq, 1u8));
    let h2 = RandomState::new().hash_one((pid, seq, 2u8));
    let mut bytes = [0u8; 16];
    bytes[..8].copy_from_slice(&h1.to_le_bytes());
    bytes[8..].copy_from_slice(&h2.to_le_bytes());
    UuidV4::from_random_bytes(bytes)
}

fn forbidden_path_tokens(input: &Path, output: &Path) -> Vec<String> {
    let mut tokens = Vec::new();
    for path in [input, output] {
        let s = path.to_string_lossy().into_owned();
        if !s.is_empty() {
            if s.contains('\\') {
                tokens.push(s.replace('\\', "\\\\"));
            }
            tokens.push(s);
        }
        if let Some(stem) = path.file_stem().and_then(|v| v.to_str()) {
            if stem.len() >= 8 {
                tokens.push(stem.to_owned());
            }
        }
    }
    tokens
}

fn write_manifest_json<W: Write>(
    stdout: &mut W,
    command: &str,
    manifest: &Manifest,
) -> Result<(), CliError> {
    let _ = writeln!(
        stdout,
        "{{\"command\":\"{}\",\"status\":\"ok\",\"artifact_id\":\"{}\",\"revision_id\":\"{}\",\"revision\":{},\"kind\":\"{}\",\"width\":{},\"height\":{},\"resources\":{},\"annotations\":{}}}",
        command,
        manifest.artifact_id.as_str(),
        manifest.revision_id.as_str(),
        manifest.revision,
        manifest.kind.as_str(),
        manifest.crop.width(),
        manifest.crop.height(),
        manifest.resources.len(),
        manifest.annotations.len(),
    );
    Ok(())
}

fn json_escape(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    for ch in s.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c => out.push(c),
        }
    }
    out
}
