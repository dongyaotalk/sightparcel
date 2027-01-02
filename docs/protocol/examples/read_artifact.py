"""Read tiny, locally generated examples only. No SDK, UI or network.

The caller owns a private, stationary fixture directory. This deliberately
limited reader is unsuitable for untrusted data or concurrently edited paths.
"""
from hashlib import sha256
import json
from pathlib import Path
import re
import struct
from uuid import UUID
import zlib


def require(ok):
    if not ok:
        raise ValueError("invalid or unsupported fixture")


def unique(items):
    obj = dict(items)
    require(len(obj) == len(items))
    return obj


def plain(path):
    require(not path.is_symlink() and not getattr(path, "is_junction", lambda: False)())
    return path


def read(path, limit):
    require(plain(path).is_file() and path.stat().st_size <= limit)
    with path.open("rb") as stream:
        data = stream.read(limit + 1)
    require(len(data) <= limit)
    return data


def rgba(data, w, h):
    """Only non-interlaced sRGB RGBA8 with unfiltered rows, up to 64 × 64."""
    require(type(w) is type(h) is int and 0 < w <= 64 and 0 < h <= 64)
    require(data[:8] == b"\x89PNG\r\n\x1a\n")
    pos, tags, payload = 8, [], bytearray()
    while pos < len(data):
        require(pos + 12 <= len(data))
        length, tag = struct.unpack_from(">I4s", data, pos)
        stop = pos + 8 + length
        require(stop + 4 <= len(data))
        require(zlib.crc32(data[pos+4:stop]) == int.from_bytes(data[stop:stop+4], "big"))
        value = data[pos+8:stop]
        tags.append(tag)
        if tag == b"IHDR":
            require(value == struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
        elif tag == b"sRGB":
            require(value == b"\x00")
        elif tag == b"IDAT":
            require(length)
            payload.extend(value)
        else:
            require(tag == b"IEND" and not length)
        pos = stop + 4
    require(len(tags) >= 4 and tags[:2] == [b"IHDR", b"sRGB"] and tags[-1] == b"IEND")
    require(all(t == b"IDAT" for t in tags[2:-1]))
    stride = 1 + 4*w
    decoder = zlib.decompressobj()
    raw = decoder.decompress(payload, stride*h + 1)
    require(decoder.eof and not decoder.unused_data and len(raw) == stride*h)
    require(not any(raw[::stride]))
    pixels = b"".join(raw[i+1:i+stride] for i in range(0, len(raw), stride))
    require(all(pixels[i+3] or pixels[i:i+3] == bytes(3) for i in range(0, len(pixels), 4)))
    return pixels


def read_fixture(parent, name):
    """Return source rows inside the crop and layer IDs in paint order."""
    require(re.fullmatch(r"[a-z0-9-]+\.capart", name))
    root = plain(plain(Path(parent)) / name)
    require({p.name for p in root.iterdir()} == {"COMMITTED", "manifest.json", "resources"})
    require(read(root / "COMMITTED", 0) == b"")
    doc = json.loads(read(root / "manifest.json", 65536).decode("utf8"), object_pairs_hook=unique)
    require(set(doc) == {"format", "format_version", "artifact_id", "revision_id", "revision",
                         "kind", "required_features", "source", "crop", "annotations", "resources"})
    require(doc["format"] == "capture-artifact" and doc["format_version"] == "0.1")
    require(type(doc["revision"]) is int and doc["revision"] > 0 and doc["kind"] == "editable")
    require(doc["artifact_id"] != doc["revision_id"])
    for key in ("artifact_id", "revision_id"):
        uuid = UUID(doc[key])
        require(uuid.version == 4 and str(uuid) == doc[key])
    layers = doc["annotations"]
    require(isinstance(layers, list))
    extended = {"ellipse", "highlight", "mosaic", "step", "text"}
    kinds = [a["geometry"]["kind"] for a in layers]
    expected_features = (["annotations-1"] if layers else [])
    if any(k in extended for k in kinds):
        expected_features.append("annotations-2")
    # Exact feature binding: unknown features (including future ones) are rejected.
    require(doc["required_features"] == expected_features)
    resources = plain(root / "resources")
    entries = doc["resources"]
    require(1 <= len(entries) <= 8 and len({r["id"] for r in entries}) == len(entries))
    require(sum(r["role"] == "source" for r in entries) == 1)
    require(sum(r["role"] == "rendered" for r in entries) <= 1)
    require(all(r["role"] in {"source", "rendered", "mask"} for r in entries))
    expected = set()
    masks = {}
    source_w = source_h = 0
    source = b""
    for r in entries:
        digest = r["sha256"]
        require(re.fullmatch("[0-9a-f]{64}", digest) and r["media_type"] == "image/png")
        filename = digest + ".png"
        expected.add(filename)
        require(r["path"] == "resources/" + filename)
        data = read(resources / filename, 65536)
        require(len(data) == r["byte_length"] and sha256(data).hexdigest() == digest)
        decoded = rgba(data, r["width"], r["height"])
        if r["role"] == "source":
            require(r["id"] == doc["source"]["resource_id"] and r["derivation"] is None)
            source_w, source_h, source = r["width"], r["height"], decoded
        elif r["role"] == "rendered":
            require(r["derivation"]["recipe"] == "crop")
        else:
            require(r["derivation"] is None)
            require(0 < r["width"] <= 4096 and 0 < r["height"] <= 4096)
            require(r["width"] * r["height"] <= 4 * 1024 * 1024)
            # Text masks are white coverage: alpha zero has zero RGB (checked by rgba),
            # and every nonzero-alpha pixel must carry RGB 255.
            require(all(decoded[i:i+3] == b"\xff\xff\xff"
                        for i in range(0, len(decoded), 4) if decoded[i+3] != 0))
            masks[r["id"]] = (decoded, r["width"], r["height"])
    require({p.name for p in resources.iterdir()} == expected)
    w, h = source_w, source_h
    require(doc["source"]["bounds"] == dict(x=0, y=0, width=w, height=h))
    crop = doc["crop"]
    x, y, width, height = (crop[k] for k in ("x", "y", "width", "height"))
    require(all(type(i) is int for i in (x, y, width, height)))
    require(0 <= x < x+width <= w and 0 <= y < y+height <= h)

    def inside_box(g):
        require(all(type(g[k]) is int for k in ("x_16", "y_16", "width_16", "height_16")))
        require(g["width_16"] > 0 and g["height_16"] > 0)
        require(0 <= g["x_16"] < g["x_16"] + g["width_16"] <= w*16)
        require(0 <= g["y_16"] < g["y_16"] + g["height_16"] <= h*16)

    mask_refs = set()
    order = []
    for index, a in enumerate(layers):
        require(a["order"] == index and a["id"] not in order)
        require(16 <= a["stroke_width_p16"] <= 4096)
        g = a["geometry"]
        kind = g["kind"]
        inside_box(g)
        if kind == "rect":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16"})
        elif kind == "ellipse":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16"})
        elif kind == "highlight":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16"})
        elif kind == "mosaic":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16", "block_size_px"})
            require(type(g["block_size_px"]) is int and 2 <= g["block_size_px"] <= 128)
        elif kind == "step":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16", "number"})
            require(type(g["number"]) is int and 1 <= g["number"] <= 999)
            require(g["width_16"] == g["height_16"])
        elif kind == "text":
            require(set(g) == {"kind", "x_16", "y_16", "width_16", "height_16", "text",
                               "font_family", "font_size_p16", "mask_resource_id"})
            require(g["x_16"] % 16 == 0 and g["y_16"] % 16 == 0)
            require(g["width_16"] % 16 == 0 and g["height_16"] % 16 == 0)
            require(g["width_16"] // 16 <= 4096 and g["height_16"] // 16 <= 4096)
            require((g["width_16"] // 16) * (g["height_16"] // 16) <= 4 * 1024 * 1024)
            require(g["font_family"] == "system")
            require(type(g["font_size_p16"]) is int and 128 <= g["font_size_p16"] <= 8192)
            text = g["text"]
            require(isinstance(text, str) and text and len(text) <= 256 and len(text.encode("utf8")) <= 1024)
            require(all(ord(c) >= 32 and not 127 <= ord(c) <= 159 for c in text))
            mid = g["mask_resource_id"]
            require(mid in masks)
            _, mw, mh = masks[mid]
            require(mw * 16 == g["width_16"] and mh * 16 == g["height_16"])
            mask_refs.add(mid)
        else:
            require(False)
        order.append(a["id"])
    # No orphan mask resources and no missing references.
    require(mask_refs == set(masks))
    rows = [source[4*(row*w+x):4*(row*w+x+width)] for row in range(y, y+height)]
    return rows, order
