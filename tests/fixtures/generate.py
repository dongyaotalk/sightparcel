"""Generate original synthetic RGBA fixtures in a fresh temporary directory."""

import hashlib
import json
from pathlib import Path
import platform
import re
import struct
import tempfile
import zlib

SPEC = Path(__file__).with_name("patterns.json")
WHITE = b"\xff\xff\xff\xff"
BLACK = b"\x00\x00\x00\xff"


def rows(pattern, config):
    width, height = pattern["width"], pattern["height"]
    seed = config["seed"]
    kind = pattern["kind"]
    if kind == "grid":
        step, frame = config["grid_spacing"], pattern["frame"]
        # Eight opaque RGB bars. One-pixel rules cross the color boundaries.
        bars = [bytes((255 * (i >> 2), 255 * ((i >> 1) & 1), 255 * (i & 1), 255))
                for i in range(8)]
        line = b"".join(WHITE if x % step == 0 else bars[8 * x // width] for x in range(width))
        marker = (WHITE if frame else BLACK) * step
        for y in range(height):
            row = WHITE * width if y % step == 0 else line
            if 0 < y < step:
                row = marker + row[len(marker):]
            yield row
    elif kind == "gradient":
        for y in range(height):
            yield b"".join(bytes((x, y, (x + y + seed) % 256, x)) if x else bytes(4)
                           for x in range(width))
    elif kind == "rotate":
        # Inverse of clockwise rotation. Store source-local x/y in red/green.
        if pattern["clockwise"] != 90:
            raise ValueError("expected clockwise quarter turn")
        left, top = pattern["origin"]
        for y in range(height):
            yield b"".join(bytes((y, width - 1 - x, (left + y + top + width - 1 - x + seed) % 256, 255))
                           for x in range(width))
    elif kind == "scroll":
        period = config["repeat_period"]
        for y in range(height):
            # Exact repeats with unique breaks to expose ambiguous overlaps.
            key = y if y % 509 == 0 else y % period
            yield bytes((key >> 8, key % 256, seed % 256, 255)) * width
    elif kind == "document":
        band_h = pattern["band_height"]
        for y in range(height):
            band = y // band_h
            local = y % band_h
            if local == 0:
                yield WHITE * width
            else:
                yield b"".join(
                    WHITE if x % 32 == 0 else bytes((
                        (y * 13 + x * 3 + seed) % 256,
                        ((band * 41) ^ (local * 7) ^ (x * 5)) % 256,
                        (band * 29 + local * 5 + (x // 16) * 11) % 256,
                        255,
                    ))
                    for x in range(width)
                )
    else:
        raise ValueError("unknown pattern")


def chunk(tag, payload):
    return (struct.pack(">I", len(payload)) + tag + payload
            + struct.pack(">I", zlib.crc32(tag + payload)))


def encode(pattern, config):
    width, height = pattern["width"], pattern["height"]
    if not (0 < width <= 4096 and 0 < height <= 4096):
        raise ValueError("invalid fixture size")
    raw_hash = hashlib.sha256()
    compressor = zlib.compressobj(level=6)
    data = bytearray()
    for row in rows(pattern, config):
        if len(row) != width * 4:
            raise ValueError("incorrect RGBA stride")
        raw_hash.update(row)
        data.extend(compressor.compress(b"\x00" + row))
    data.extend(compressor.flush())
    header = struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0)
    png = (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", header) + chunk(b"sRGB", b"\x00")
           + chunk(b"IDAT", data) + chunk(b"IEND", b""))
    return png, raw_hash.hexdigest()


def generate():
    config = json.loads(SPEC.read_bytes())
    temp = Path(tempfile.gettempdir()).resolve()
    if temp.is_relative_to(SPEC.resolve().parents[2]):
        raise ValueError("choose a system temp directory outside the checkout")
    output = Path(tempfile.mkdtemp(prefix="sightparcel-patterns-", dir=temp))
    report = {
        "license": "MIT", "python": platform.python_version(), "zlib": zlib.ZLIB_RUNTIME_VERSION,
        "spec": config, "files": {},
    }
    for pattern in config["patterns"]:
        if not re.fullmatch("[a-z0-9-]+", pattern["name"]):
            raise ValueError("invalid fixture name")
        name = pattern["name"] + ".png"
        png, digest = encode(pattern, config)
        with (output / name).open("xb") as stream:
            stream.write(png)
        report["files"][name] = {"bytes": len(png), "png_sha256": hashlib.sha256(png).hexdigest(),
                                 "rgba_sha256": digest}
    with (output / "manifest.json").open("x", encoding="utf-8", newline="\n") as stream:
        json.dump(report, stream, indent=2, sort_keys=True)
        stream.write("\n")
    return output


if __name__ == "__main__":
    print(generate())
