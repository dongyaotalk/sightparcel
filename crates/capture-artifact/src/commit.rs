use crate::{prepare, EncodedPng, Error};
use same_file::Handle;
use sightparcel_core::{Delivery, Session};
use std::{
    fs::{self, File, Metadata, OpenOptions},
    hash::{BuildHasher, RandomState},
    io::{self, Write},
    path::{self, Path, PathBuf},
};

/// Publish once to a new name in a stable, application-controlled local directory.
/// The caller must exclude hostile changes to the parent chain and staging names.
/// Other writers may contend for the destination. Hard-link failure is final.
pub fn save_new(session: &mut Session, png: &EncodedPng, target: &Path) -> Result<(), Error> {
    save_with(
        session,
        png,
        target,
        |file| {
            for chunk in png.bytes().chunks(64 * 1024) {
                png.op.cancellation().check()?;
                file.write_all(chunk)?;
            }
            Ok(())
        },
        |stage, target| fs::hard_link(stage, target),
    )
}

fn save_with(
    session: &mut Session,
    png: &EncodedPng,
    target: &Path,
    write: impl FnOnce(&mut File) -> Result<(), Error>,
    link: impl FnOnce(&Path, &Path) -> io::Result<()>,
) -> Result<(), Error> {
    let op = &png.op;
    let (stage, target) = prepare(session, op, || {
        let target = path::absolute(target)?;
        let name = target.file_name().ok_or(Error::InvalidDestination)?;
        let parent = target.parent().ok_or(Error::InvalidDestination)?;
        let meta = fs::symlink_metadata(parent)?;
        if !meta.is_dir() || is_link(&meta) || name.to_string_lossy().contains(':') {
            return Err(Error::InvalidDestination);
        }
        let mut stage = Stage::create(parent, &target)?;
        write(stage.handle.as_file_mut())?;
        op.cancellation().check()?;
        stage.handle.as_file().sync_all()?;
        stage.verify()?;
        Ok((stage, target))
    })?;

    session.commit(op, || {
        let result = link(&stage.path, &target);
        let delivery = if result.is_ok() {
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

#[cfg(windows)]
fn is_link(meta: &Metadata) -> bool {
    use std::os::windows::fs::MetadataExt;
    const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
    meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT != 0
}

#[cfg(not(windows))]
fn is_link(meta: &Metadata) -> bool {
    meta.is_symlink()
}

/// Never infer ownership from the filename, even during error cleanup.
struct Stage {
    path: PathBuf,
    handle: Handle,
}

impl Stage {
    fn create(parent: &Path, target: &Path) -> Result<Self, Error> {
        let mut options = OpenOptions::new();
        options.read(true).write(true).create_new(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let random = RandomState::new();
        for attempt in 0..16 {
            let suffix = random.hash_one((std::process::id(), attempt));
            let path = parent.join(format!(".sightparcel-{suffix:016x}.tmp"));
            if path.as_os_str().eq_ignore_ascii_case(target.as_os_str()) {
                continue;
            }
            match options.open(&path) {
                Ok(file) => {
                    return Ok(Self {
                        path,
                        handle: Handle::from_file(file)?,
                    })
                }
                Err(e) if e.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(e) => return Err(e.into()),
            }
        }
        Err(io::Error::from(io::ErrorKind::AlreadyExists).into())
    }

    fn verify(&self) -> Result<(), Error> {
        let meta = fs::symlink_metadata(&self.path)?;
        if !meta.is_file() || is_link(&meta) || Handle::from_path(&self.path)? != self.handle {
            return Err(Error::StageChanged);
        }
        Ok(())
    }
}

impl Drop for Stage {
    fn drop(&mut self) {
        if self.verify().is_ok() {
            let _ = fs::remove_file(&self.path);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::encode_png;
    use sightparcel_core::{Budget, Error as CoreError, Outcome, Phase, Pixels, Rect};
    use std::thread;

    fn staged_test(test: impl FnOnce(&mut Session, &EncodedPng, &Path)) {
        let dir = std::env::temp_dir().join(format!("sp-{:016x}", RandomState::new().hash_one(0)));
        fs::create_dir(&dir).unwrap();
        let mut s = Session::default();
        let cap = s.acquire().unwrap();
        let pixels = Pixels::from_rgba(
            &Budget::default(),
            Rect::new(0, 0, 1, 1).unwrap(),
            4,
            &[10, 20, 30, 255],
            cap.cancellation(),
        )
        .unwrap();
        s.acquired(&cap).unwrap();
        let op = s.prepare(&cap).unwrap();
        let png = encode_png(&mut s, &op, &pixels).unwrap();
        test(&mut s, &png, &dir.join("result.png"));
        // Must be empty. Do not mask forgotten staging files with recursive deletion.
        fs::remove_dir(dir).unwrap();
    }

    #[test]
    fn partial_write_failure_cleans_only_our_stage() {
        staged_test(|s, png, target| {
            let sentinel = target.with_file_name(".sightparcel-other.tmp");
            fs::write(&sentinel, b"external").unwrap();
            let result = save_with(
                s,
                png,
                target,
                |file| {
                    file.write_all(&png.bytes()[..10])?;
                    Err(io::Error::other("injected write failure").into())
                },
                |_, _| panic!("published incomplete file"),
            );
            assert!(matches!(result, Err(Error::Io(_))));
            assert_eq!(s.phase(), Phase::Finished(Outcome::PreparationFailed));
            assert_eq!(fs::read(&sentinel).unwrap(), b"external");
            fs::remove_file(sentinel).unwrap();
        });
    }

    #[test]
    fn cancel_during_staging_prevents_publication() {
        staged_test(|s, png, target| {
            let token = png.op.cancellation().clone();
            let result = save_with(
                s,
                png,
                target,
                |file| {
                    file.write_all(png.bytes())?;
                    assert!(thread::spawn(move || token.cancel()).join().unwrap());
                    Ok(())
                },
                |_, _| panic!("cancelled file"),
            );
            assert!(matches!(result, Err(Error::Core(CoreError::Cancelled))));
            assert_eq!(s.phase(), Phase::Finished(Outcome::Cancelled));
            assert_eq!(
                fs::read(target).unwrap_err().kind(),
                io::ErrorKind::NotFound
            );
        });
    }

    #[test]
    fn commit_winner_reports_real_link_result_despite_late_cancel() {
        staged_test(|s, png, target| {
            let token = png.op.cancellation().clone();
            save_with(
                s,
                png,
                target,
                |file| Ok(file.write_all(png.bytes())?),
                |stage, target| {
                    assert!(!thread::spawn(move || token.cancel()).join().unwrap());
                    fs::hard_link(stage, target)
                },
            )
            .unwrap();
            assert_eq!(fs::read(target).unwrap(), png.bytes());
            assert_eq!(
                s.phase(),
                Phase::Finished(Outcome::Committed(Delivery::Success))
            );
            fs::remove_file(target).unwrap();
        });
    }

    #[test]
    fn unsupported_publication_has_no_fallback() {
        staged_test(|s, png, target| {
            let result = save_with(
                s,
                png,
                target,
                |file| Ok(file.write_all(png.bytes())?),
                |_, _| Err(io::ErrorKind::Unsupported.into()),
            );
            assert!(matches!(result,Err(Error::Io(e)) if e.kind()==io::ErrorKind::Unsupported));
            assert!(!png.op.cancellation().cancel());
            assert_eq!(
                s.phase(),
                Phase::Finished(Outcome::Committed(Delivery::Failed {
                    clipboard_cleared: false
                }))
            );
        });
    }

    #[test]
    fn substituted_stage_is_neither_published_nor_deleted() {
        staged_test(|s, png, target| {
            let original = target.with_file_name("moved");
            let parent = target.parent().unwrap();
            let result = save_with(
                s,
                png,
                target,
                |file| {
                    file.write_all(png.bytes())?;
                    let stage = fs::read_dir(parent)?.next().unwrap()?.path();
                    fs::rename(&stage, &original)?;
                    fs::write(&stage, b"external")?;
                    Ok(())
                },
                |_, _| panic!("published replacement"),
            );
            assert!(matches!(result, Err(Error::StageChanged)));
            assert_eq!(fs::read(&original).unwrap(), png.bytes());
            fs::remove_file(original).unwrap();
            let replacement = fs::read_dir(parent)
                .unwrap()
                .next()
                .unwrap()
                .unwrap()
                .path();
            assert_ne!(replacement, target);
            assert_eq!(fs::read(&replacement).unwrap(), b"external");
            fs::remove_file(replacement).unwrap();
        });
    }
}
