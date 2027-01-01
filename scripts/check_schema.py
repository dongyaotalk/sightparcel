"""Validate CaptureArtifact 0.1 JSON Schema and strict manifest semantics."""

import argparse
import copy
import json
from fractions import Fraction
from pathlib import Path

import fastjsonschema

ROOT = Path(__file__).resolve().parents[1]
SCHEMA_PATH = ROOT / "docs/protocol/schema/capture-artifact-0.1.json"

MAX_MANIFEST_BYTES = 2 * 1024 * 1024
MAX_JSON_DEPTH = 32
MAX_SIDE = 32_768
MAX_PIXELS = 32 * 1024 * 1024
MAX_RESOURCES = 128
MAX_RESOURCE_BYTES = 160 * 1024 * 1024
MAX_TOTAL_RESOURCE_BYTES = 512 * 1024 * 1024
SUBPIXEL_SCALE = 16
SUPPORTED_FEATURES = frozenset({"annotations-1", "annotations-2", "composite-1", "scroll-1"})


class InvalidManifestError(ValueError):
    """Structural, syntactic, cryptographic, graph, geometry, or leakage error."""


class UnsupportedFeatureError(ValueError):
    """Syntactically and semantically valid manifest requiring an unsupported feature."""


def _reject_float(token):
    raise InvalidManifestError(f"floating-point number not allowed: {token}")


def _reject_constant(token):
    raise InvalidManifestError(f"non-standard JSON constant not allowed: {token}")


def _no_duplicate_keys(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise InvalidManifestError(f"duplicate JSON key: {key}")
        obj[key] = value
    return obj


def _check_depth(value, depth=0):
    if isinstance(value, dict):
        next_depth = depth + 1
        if next_depth > MAX_JSON_DEPTH:
            raise InvalidManifestError("JSON nesting exceeds depth 32")
        for item in value.values():
            _check_depth(item, next_depth)
    elif isinstance(value, list):
        next_depth = depth + 1
        if next_depth > MAX_JSON_DEPTH:
            raise InvalidManifestError("JSON nesting exceeds depth 32")
        for item in value:
            _check_depth(item, next_depth)


def load_strict_json(raw_bytes):
    if not isinstance(raw_bytes, (bytes, bytearray)):
        raise InvalidManifestError("expected UTF-8 bytes")
    if not raw_bytes:
        raise InvalidManifestError("empty JSON input")
    if len(raw_bytes) > MAX_MANIFEST_BYTES:
        raise InvalidManifestError("manifest exceeds 2 MiB limit")
    if raw_bytes.startswith(b"\xef\xbb\xbf"):
        raise InvalidManifestError("UTF-8 BOM is not allowed")
    try:
        text = bytes(raw_bytes).decode("utf-8")
    except UnicodeDecodeError as exc:
        raise InvalidManifestError("invalid UTF-8") from exc
    decoder = json.JSONDecoder(
        object_pairs_hook=_no_duplicate_keys,
        parse_float=_reject_float,
        parse_constant=_reject_constant,
    )
    stripped = text.lstrip(" \t\r\n")
    try:
        value, end = decoder.raw_decode(stripped)
    except json.JSONDecodeError as exc:
        raise InvalidManifestError(f"malformed JSON: {exc}") from exc
    if stripped[end:].strip(" \t\r\n"):
        raise InvalidManifestError("trailing content after JSON value")
    _check_depth(value)
    return value


def _require_closed_objects(node, path="$"):
    if isinstance(node, dict):
        if node.get("type") == "object" and node.get("additionalProperties") is not False:
            raise InvalidManifestError(f"schema object at {path} must set additionalProperties=false")
        for key, val in node.items():
            _require_closed_objects(val, f"{path}.{key}")
    elif isinstance(node, list):
        for idx, item in enumerate(node):
            _require_closed_objects(item, f"{path}[{idx}]")


def compile_artifact_schema(schema_path=SCHEMA_PATH):
    raw = Path(schema_path).read_bytes()
    schema = load_strict_json(raw)
    if schema.get("$schema") != "http://json-schema.org/draft-07/schema#":
        raise InvalidManifestError("expected JSON Schema Draft-07")
    _require_closed_objects(schema)
    return fastjsonschema.compile(schema)


def _check_rect_bounds(rect):
    x, y, w, h = rect["x"], rect["y"], rect["width"], rect["height"]
    if w < 1 or h < 1 or w > MAX_SIDE or h > MAX_SIDE or w * h > MAX_PIXELS:
        raise InvalidManifestError("rectangle exceeds canvas limits")
    if x + w > (1 << 63) - 1 or y + h > (1 << 63) - 1:
        raise InvalidManifestError("rectangle endpoint overflow")


def _rect_contains(outer, inner):
    return (
        outer["x"] <= inner["x"]
        and outer["y"] <= inner["y"]
        and inner["x"] + inner["width"] <= outer["x"] + outer["width"]
        and inner["y"] + inner["height"] <= outer["y"] + outer["height"]
    )


def _scale(item):
    n, d = item["scale_num"], item["scale_den"]
    scale = Fraction(n, d)
    if (scale.numerator, scale.denominator) != (n, d):
        raise InvalidManifestError("scale must be reduced")
    return scale


def _logical_range(scale, pixels, destination=False):
    n, d = scale.numerator, scale.denominator
    lower = (pixels * d - 2 * (d - 1) + n - 1) // n
    upper = (pixels * d + (d - 1 if destination else 0)) // n
    return max(lower, 1), min(upper, 4294967295)


def _check_composite(canvas, mapping):
    if canvas["x"] or canvas["y"]:
        raise InvalidManifestError("composites require local canvas coordinates")
    target = _scale(mapping)
    scales = [_scale(s) for s in mapping["segments"]]
    if target != max(scales):
        raise InvalidManifestError("wrong canvas scale")
    mixed = min(scales) != target
    if mixed != (mapping["mapping"] == "resampled_composite"):
        raise InvalidManifestError("inconsistent composite mapping")
    covered = []
    for i, segment in enumerate(mapping["segments"]):
        src, dst = segment["source_rect_px"], segment["dest_rect_px"]
        _check_rect_bounds(src)
        _check_rect_bounds(dst)
        if (segment["index"] != i or min(src["x"], src["y"]) < 0
                or src["x"] + src["width"] > MAX_SIDE or src["y"] + src["height"] > MAX_SIDE
                or (src["x"] + src["width"]) * (src["y"] + src["height"]) > MAX_PIXELS
                or not _rect_contains(canvas, dst)):
            raise InvalidManifestError("segment outside local bounds")
        x, y = dst["x"], dst["y"]
        right, bottom = x + dst["width"], y + dst["height"]
        if any(x < r and l < right and y < b and t < bottom for l, t, r, b in covered):
            raise InvalidManifestError("overlapping display segments")
        covered.append((x, y, right, bottom))
        w, h = src["width"], src["height"]
        if segment["rotation"] in (90, 270):
            w, h = h, w
        for size, out in ((w, dst["width"]), (h, dst["height"])):
            a, b = _logical_range(scales[i], size)
            c, d = _logical_range(target, out, destination=True)
            if max(a, c) > min(b, d):
                raise InvalidManifestError("inconsistent segment extent")
        if scales[i] == target:
            if segment["resampling"] != "none" or (w, h) != (dst["width"], dst["height"]):
                raise InvalidManifestError("native segment must preserve dimensions")
        elif segment["resampling"] != "nearest":
            raise InvalidManifestError("mixed density requires explicit resampling")


def _check_scroll(canvas, scroll):
    if canvas["x"] or canvas["y"]:
        raise InvalidManifestError("stitched scroll sources require local (0,0) canvas origin")
    vw, vh = scroll["viewport_width"], scroll["viewport_height"]
    if vw != canvas["width"] or vh > canvas["height"]:
        raise InvalidManifestError("invalid scroll viewport dimensions")
    frames = scroll["frames_merged"]
    if not vh + frames - 1 <= canvas["height"] <= vh + (frames - 1) * (vh - 8):
        raise InvalidManifestError("scroll frames_merged inconsistent with canvas height")
    max_sticky = vh // 3
    if (scroll["sticky_top_px"] > max_sticky or scroll["sticky_bottom_px"] > max_sticky
            or scroll["sticky_top_px"] + scroll["sticky_bottom_px"] >= vh):
        raise InvalidManifestError("scroll sticky bands exceed viewport bounds")


def validate_manifest_semantics(manifest):
    if manifest["artifact_id"] == manifest["revision_id"]:
        raise InvalidManifestError("artifact_id and revision_id must differ")

    resources = manifest["resources"]
    if not (1 <= len(resources) <= MAX_RESOURCES):
        raise InvalidManifestError("resource count out of range")

    total_bytes = 0
    by_id = {}
    by_hash = {}
    for res in resources:
        rid = res["id"]
        if rid in by_id:
            raise InvalidManifestError("duplicate resource id")
        by_id[rid] = res
        sha = res["sha256"]
        if res["path"] != f"resources/{sha}.png":
            raise InvalidManifestError("resource path does not match sha256")
        blen = res["byte_length"]
        if not (1 <= blen <= MAX_RESOURCE_BYTES):
            raise InvalidManifestError("resource byte_length out of range")
        total_bytes += blen
        if total_bytes > MAX_TOTAL_RESOURCE_BYTES:
            raise InvalidManifestError("total encoded resource bytes exceed 512 MiB")
        w, h = res["width"], res["height"]
        if w > MAX_SIDE or h > MAX_SIDE or w * h > MAX_PIXELS:
            raise InvalidManifestError("resource dimensions exceed 32 MiPixels")
        sig = (blen, w, h)
        if sha in by_hash and by_hash[sha] != sig:
            raise InvalidManifestError("conflicting metadata for identical sha256")
        by_hash[sha] = sig

    kind = manifest["kind"]
    revision = manifest["revision"]
    for res in resources:
        role = res["role"]
        deriv = res["derivation"]
        if role == "source" and deriv is not None:
            raise InvalidManifestError("source resource cannot have derivation")
        if role == "mask" and deriv is not None:
            raise InvalidManifestError("mask resource cannot have derivation")
        if kind == "flattened_share" and role == "mask":
            raise InvalidManifestError("flattened_share must not retain mask resources")
        if role == "mask":
            if kind != "editable" or not (1 <= res["width"] <= 4096 and 1 <= res["height"] <= 4096 and res["width"] * res["height"] <= 4 * 1024 * 1024):
                raise InvalidManifestError("mask resource dimensions out of range")
        if kind == "flattened_share" and role == "rendered" and deriv is not None:
            raise InvalidManifestError("flattened_share cannot retain derivation")
        if (kind == "editable" and role in ("rendered", "derived")) or (
            kind == "flattened_share" and role == "derived"
        ):
            if deriv is None:
                raise InvalidManifestError("derived resource requires derivation")
        if deriv is not None:
            if deriv["revision"] != revision:
                raise InvalidManifestError("stale derivation revision")
            for inp in deriv["inputs"]:
                if inp not in by_id:
                    raise InvalidManifestError("missing derivation input reference")

    state = {}

    def visit(rid):
        cur = state.get(rid, 0)
        if cur == 2:
            return
        if cur == 1:
            raise InvalidManifestError("cycle in derivation graph")
        state[rid] = 1
        deriv = by_id[rid]["derivation"]
        if deriv is not None:
            for inp in deriv["inputs"]:
                visit(inp)
        state[rid] = 2

    for rid in by_id:
        visit(rid)

    composite = (manifest["source"] or {}).get("composite")
    scroll = (manifest["source"] or {}).get("scroll")
    if composite is not None and scroll is not None:
        raise InvalidManifestError("source cannot combine composite and scroll metadata")
    if ("composite-1" in manifest["required_features"]) != (composite is not None):
        raise InvalidManifestError("composite-1 must match source mapping")
    if ("scroll-1" in manifest["required_features"]) != (scroll is not None):
        raise InvalidManifestError("scroll-1 must match source scroll metadata")
    _check_rect_bounds(manifest["crop"])
    if kind == "editable":
        src = manifest["source"]
        if src is None:
            raise InvalidManifestError("editable manifest requires source")
        sources = [r for r in resources if r["role"] == "source"]
        if len(sources) != 1 or sources[0]["id"] != src["resource_id"]:
            raise InvalidManifestError("source must reference unique source resource")
        _check_rect_bounds(src["bounds"])
        if composite is not None:
            _check_composite(src["bounds"], composite)
        if scroll is not None:
            _check_scroll(src["bounds"], scroll)
        if src["bounds"]["width"] != sources[0]["width"] or src["bounds"]["height"] != sources[0]["height"]:
            raise InvalidManifestError("source bounds must match source resource dimensions")
        if not _rect_contains(src["bounds"], manifest["crop"]):
            raise InvalidManifestError("crop outside source bounds")

        min_x = src["bounds"]["x"] * SUBPIXEL_SCALE
        min_y = src["bounds"]["y"] * SUBPIXEL_SCALE
        max_x = (src["bounds"]["x"] + src["bounds"]["width"]) * SUBPIXEL_SCALE
        max_y = (src["bounds"]["y"] + src["bounds"]["height"]) * SUBPIXEL_SCALE
        seen_ann = set()
        points = 0
        mask_refs = set()
        new_kinds = {"ellipse", "highlight", "mosaic", "step", "text"}
        for idx, ann in enumerate(manifest["annotations"]):
            if ann["id"] in seen_ann:
                raise InvalidManifestError("duplicate annotation id")
            seen_ann.add(ann["id"])
            if ann["order"] != idx:
                raise InvalidManifestError("annotations must have sequential order")
            c = ann["color"]
            if c[3] == 0 and (c[0] or c[1] or c[2]):
                raise InvalidManifestError("transparent annotation color must clear RGB")
            g = ann["geometry"]
            kind_g = g["kind"]
            fill = ann["fill"]
            if fill is not None:
                if kind_g not in ("rect", "ellipse", "highlight") or (fill[3] == 0 and any(fill[:3])):
                    raise InvalidManifestError("invalid fill")
            if kind_g in ("line", "arrow", "pen"):
                vertices = (g["points_p16"] if kind_g == "pen" else
                            [[g["start_x_16"], g["start_y_16"]], [g["end_x_16"], g["end_y_16"]]])
                points += len(vertices)
                for n, (px, py) in enumerate(vertices):
                    if n and vertices[n-1] == vertices[n]:
                        raise InvalidManifestError("empty stroke segment")
                    if not (min_x <= px <= max_x and min_y <= py <= max_y):
                        raise InvalidManifestError("stroke outside source bounds")
            else:
                points += 4
                x0, y0 = g["x_16"], g["y_16"]
                x1, y1 = x0 + g["width_16"], y0 + g["height_16"]
                if x0 < min_x or y0 < min_y or x1 > max_x or y1 > max_y:
                    raise InvalidManifestError("annotation box outside source bounds")
                if kind_g == "step":
                    if g["width_16"] != g["height_16"] or not (1 <= g["number"] <= 999):
                        raise InvalidManifestError("invalid step geometry")
                if kind_g == "mosaic":
                    if not (2 <= g["block_size_px"] <= 128):
                        raise InvalidManifestError("invalid mosaic block size")
                if kind_g == "text":
                    text = g["text"]
                    if (not text or len(text) > 256 or len(text.encode("utf-8")) > 1024
                            or any(ord(ch) < 32 or ord(ch) == 127 for ch in text)):
                        raise InvalidManifestError("invalid text content")
                    if (x0 % 16 or y0 % 16 or g["width_16"] % 16 or g["height_16"] % 16):
                        raise InvalidManifestError("text box must align to whole pixels")
                    if not (128 <= g["font_size_p16"] <= 8192):
                        raise InvalidManifestError("text size out of range")
                    mask = by_id.get(g["mask_resource_id"])
                    if mask is None or mask["role"] != "mask":
                        raise InvalidManifestError("text mask reference missing or wrong role")
                    if mask["width"] * 16 != g["width_16"] or mask["height"] * 16 != g["height_16"]:
                        raise InvalidManifestError("text mask dimensions mismatch")
                    mask_refs.add(g["mask_resource_id"])
        for res in resources:
            if res["role"] == "mask" and res["id"] not in mask_refs:
                raise InvalidManifestError("unreferenced mask resource")
        needs_v2 = any(a["geometry"]["kind"] in new_kinds for a in manifest["annotations"])
        if ("annotations-2" in manifest["required_features"]) != needs_v2:
            raise InvalidManifestError("annotations-2 must match extended annotation geometry")
    else:
        if manifest["source"] is not None:
            raise InvalidManifestError("flattened_share must not retain source")
        if manifest["annotations"]:
            raise InvalidManifestError("flattened_share must not retain annotations")
        if len(resources) != 1 or resources[0]["role"] != "rendered":
            raise InvalidManifestError("flattened_share must contain one rendered resource")
        rendered = resources[0]
        if manifest["crop"] != {"x": 0, "y": 0, "width": rendered["width"], "height": rendered["height"]}:
            raise InvalidManifestError("flattened_share crop must have zero origin and rendered size")

    if kind == "editable" and points > 65536:
        raise InvalidManifestError("too many vertices")
    if ("annotations-1" in manifest["required_features"]) != bool(manifest["annotations"]):
        raise InvalidManifestError("annotations-1 must match annotation list")

    # Feature support check runs ONLY after structure, limits, graph, geometry, and leakage checks.
    for ann in manifest["annotations"]:
        if ann["stroke_width_p16"] < 16 or ann["geometry"]["kind"] == "redact":
            raise UnsupportedFeatureError("unsupported stroke or geometry")
    for feature in manifest["required_features"]:
        if feature not in SUPPORTED_FEATURES:
            raise UnsupportedFeatureError(f"unsupported required feature: {feature}")


def validate_manifest_bytes(raw_bytes, validator=None):
    manifest = load_strict_json(raw_bytes)
    check = compile_artifact_schema() if validator is None else validator
    try:
        check(manifest)
    except fastjsonschema.JsonSchemaValueException as exc:
        raise InvalidManifestError(str(exc)) from exc
    validate_manifest_semantics(manifest)
    return manifest


def sample_editable_manifest():
    h1 = "a" * 64
    h2 = "b" * 64
    return {
        "format": "capture-artifact",
        "format_version": "0.1",
        "artifact_id": "11111111-1111-4111-8111-111111111111",
        "revision_id": "22222222-2222-4222-9222-222222222222",
        "revision": 1,
        "kind": "editable",
        "required_features": ["annotations-1"],
        "source": {
            "resource_id": "src",
            "bounds": {"x": -10, "y": -4, "width": 64, "height": 32},
            "color_space": "srgb_straight_rgba8",
            "conversion_confidence": "assumed_srgb",
        },
        "crop": {"x": -8, "y": -2, "width": 32, "height": 16},
        "annotations": [
            {
                "id": "ann-0",
                "order": 0,
                "visible": True,
                "cap": "round",
                "join": "round",
                "fill": None,
                "stroke_width_p16": 32,
                "color": [255, 0, 0, 255],
                "geometry": {
                    "kind": "rect",
                    "x_16": -10 * 16 + 4,
                    "y_16": -4 * 16 + 4,
                    "width_16": 64,
                    "height_16": 48,
                },
            },
            {
                "id": "ann-1",
                "order": 1,
                "visible": False,
                "cap": "round",
                "join": "round",
                "fill": None,
                "stroke_width_p16": 16,
                "color": [0, 0, 0, 0],
                "geometry": {
                    "kind": "arrow",
                    "start_x_16": -10 * 16,
                    "start_y_16": -4 * 16,
                    "end_x_16": 54 * 16,
                    "end_y_16": 28 * 16,
                },
            },
        ],
        "resources": [
            {
                "id": "src",
                "role": "source",
                "media_type": "image/png",
                "sha256": h1,
                "path": f"resources/{h1}.png",
                "byte_length": 512,
                "width": 64,
                "height": 32,
                "derivation": None,
            },
            {
                "id": "rendered",
                "role": "rendered",
                "media_type": "image/png",
                "sha256": h2,
                "path": f"resources/{h2}.png",
                "byte_length": 256,
                "width": 32,
                "height": 16,
                "derivation": {
                    "inputs": ["src"],
                    "recipe": "crop",
                    "revision": 1,
                },
            },
        ],
    }


def sample_flattened_share_manifest():
    h = "c" * 64
    return {
        "format": "capture-artifact",
        "format_version": "0.1",
        "artifact_id": "33333333-3333-4333-a333-333333333333",
        "revision_id": "44444444-4444-4444-b444-444444444444",
        "revision": 1,
        "kind": "flattened_share",
        "required_features": [],
        "source": None,
        "crop": {"x": 0, "y": 0, "width": 32, "height": 16},
        "annotations": [],
        "resources": [
            {
                "id": "rendered",
                "role": "rendered",
                "media_type": "image/png",
                "sha256": h,
                "path": f"resources/{h}.png",
                "byte_length": 256,
                "width": 32,
                "height": 16,
                "derivation": None,
            }
        ],
    }


def self_check():
    validator = compile_artifact_schema()
    for sample in (sample_editable_manifest(), sample_flattened_share_manifest()):
        validate_manifest_bytes(json.dumps(sample).encode("utf-8"), validator)

    unsupported = copy.deepcopy(sample_flattened_share_manifest())
    unsupported["required_features"] = ["offline-ocr-v1"]
    try:
        validate_manifest_bytes(json.dumps(unsupported).encode("utf-8"), validator)
    except UnsupportedFeatureError:
        pass
    else:
        raise AssertionError("expected UnsupportedFeatureError")

    # Invalid data combined with unknown required feature must raise InvalidManifestError first.
    broken = copy.deepcopy(unsupported)
    broken["crop"]["x"] = 5
    try:
        validate_manifest_bytes(json.dumps(broken).encode("utf-8"), validator)
    except InvalidManifestError:
        pass
    else:
        raise AssertionError("expected InvalidManifestError before UnsupportedFeatureError")

    print(f"Schema OK ({SCHEMA_PATH.relative_to(ROOT).as_posix()})")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, help="optional manifest.json to validate")
    args = parser.parse_args()
    if args.manifest is None:
        self_check()
    else:
        validator = compile_artifact_schema()
        validate_manifest_bytes(args.manifest.read_bytes(), validator)
        print(f"Manifest OK ({args.manifest})")


if __name__ == "__main__":
    main()
