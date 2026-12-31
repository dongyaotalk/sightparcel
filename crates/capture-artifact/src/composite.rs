//! Wire metadata for already composed pixels. No screen handles, desktop
//! origins, clock values or input frame buffers are part of this record.
use crate::{
    json::JsonValue as Value,
    manifest::{parse_rect, rect_to_json, req_str, req_u32, require_exact_keys},
    Error,
};
use sightparcel_core::display::{Mapping, Resampling, Rotation, Scale, Segment, MAX_DISPLAYS};
use std::collections::BTreeMap;

type Object = BTreeMap<String, Value>;

fn scale(m: &Object) -> Result<Scale, Error> {
    let ratio = (req_u32(m, "scale_num")?, req_u32(m, "scale_den")?);
    Scale::new(ratio.0, ratio.1)
        .ok()
        .filter(|s| s.ratio() == ratio)
        .ok_or(Error::InvalidManifest("expected reduced positive scale"))
}

fn kind(map: &Mapping) -> &'static str {
    if map.resampled() {
        "resampled_composite"
    } else {
        "same_density_composite"
    }
}

pub(crate) fn parse(value: &Value) -> Result<Mapping, Error> {
    let m = value
        .as_object()
        .ok_or(Error::InvalidManifest("composite must be an object"))?;
    require_exact_keys(m, &["mapping", "scale_num", "scale_den", "segments"])?;
    let items = m["segments"]
        .as_array()
        .filter(|s| (2..=MAX_DISPLAYS).contains(&s.len()))
        .ok_or(Error::InvalidManifest("invalid segment count"))?;
    let mut segments = Vec::with_capacity(items.len());
    for (index, item) in items.iter().enumerate() {
        let s = item
            .as_object()
            .ok_or(Error::InvalidManifest("invalid segment"))?;
        require_exact_keys(
            s,
            &[
                "index",
                "source_rect_px",
                "dest_rect_px",
                "scale_num",
                "scale_den",
                "rotation",
                "resampling",
            ],
        )?;
        if req_u32(s, "index")? as usize != index {
            return Err(Error::InvalidManifest("non-local segment index"));
        }
        segments.push(Segment {
            source: parse_rect(s.get("source_rect_px"))?,
            dest: parse_rect(s.get("dest_rect_px"))?,
            scale: scale(s)?,
            rotation: match req_u32(s, "rotation")? {
                0 => Rotation::R0,
                90 => Rotation::R90,
                180 => Rotation::R180,
                270 => Rotation::R270,
                _ => return Err(Error::InvalidManifest("invalid rotation")),
            },
            resampling: match req_str(s, "resampling")? {
                "none" => Resampling::None,
                "nearest" => Resampling::Nearest,
                _ => return Err(Error::InvalidManifest("invalid resampling")),
            },
        });
    }
    let map = Mapping {
        canvas_scale: scale(m)?,
        segments,
    };
    if req_str(m, "mapping")? != kind(&map) {
        return Err(Error::InvalidManifest("inconsistent composite mapping"));
    }
    Ok(map)
}

fn with_scale(scale: Scale) -> Object {
    let (n, d) = scale.ratio();
    BTreeMap::from([
        ("scale_num".into(), Value::Uint(n.into())),
        ("scale_den".into(), Value::Uint(d.into())),
    ])
}

pub(crate) fn encode(map: &Mapping) -> Value {
    let mut obj = with_scale(map.canvas_scale);
    obj.insert("mapping".into(), Value::Str(kind(map).into()));
    let items = map
        .segments
        .iter()
        .enumerate()
        .map(|(i, s)| {
            let mut m = with_scale(s.scale);
            m.insert("index".into(), Value::Uint(i as u64));
            m.insert("source_rect_px".into(), rect_to_json(s.source));
            m.insert("dest_rect_px".into(), rect_to_json(s.dest));
            m.insert(
                "rotation".into(),
                Value::Uint(match s.rotation {
                    Rotation::R0 => 0,
                    Rotation::R90 => 90,
                    Rotation::R180 => 180,
                    Rotation::R270 => 270,
                }),
            );
            let filter = match s.resampling {
                Resampling::None => "none",
                Resampling::Nearest => "nearest",
            };
            m.insert("resampling".into(), Value::Str(filter.into()));
            Value::Object(m)
        })
        .collect();
    obj.insert("segments".into(), Value::Array(items));
    Value::Object(obj)
}

/// Validate uncovered row spans as part of the existing streaming PNG pass.
/// Sorting once by x also works for disjoint segments with the same x.
pub(crate) struct Coverage(Vec<sightparcel_core::Rect>);

impl Coverage {
    pub(crate) fn new(map: &Mapping) -> Self {
        let mut rects: Vec<_> = map.segments.iter().map(|s| s.dest).collect();
        rects.sort_unstable_by_key(|r| r.x());
        Self(rects)
    }

    pub(crate) fn check(&self, y: u32, row: &[u8]) -> Result<(), Error> {
        let mut start = 0;
        let invalid = || Error::InvalidManifest("nontransparent or invalid composite gap");
        for rect in &self.0 {
            if rect.contains(rect.x(), i64::from(y)) {
                let x = rect.x() as usize * 4;
                if row
                    .get(start..x)
                    .ok_or_else(invalid)?
                    .iter()
                    .any(|&v| v != 0)
                {
                    return Err(invalid());
                }
                start = x + rect.width() as usize * 4;
            }
        }
        if row
            .get(start..)
            .ok_or_else(invalid)?
            .iter()
            .any(|&v| v != 0)
        {
            return Err(invalid());
        }
        Ok(())
    }
}
