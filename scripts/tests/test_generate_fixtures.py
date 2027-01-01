"""Independent reader for the fixed, unfiltered test images only."""

from hashlib import sha256
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

FIXTURES = Path(__file__).resolve().parents[2] / "tests/fixtures"
RGBA = {
    "gradient.png": "b00bb4cdfcfde29bd782249b65d75e80e430f08425236fa81d37b04c3fca5881",
    "grid-1080p-0.png": "0495395a3a1b7f57c819f79aa59102c3f835bcca0845f279ce5213cf55e2384f",
    "grid-1080p-1.png": "dc32e9b582bb9ad8b8f2db1ebf3f4fcbc6948287b58b41e5430d53f485999395",
    "grid-4k-0.png": "c020a60d990c6836d3564db0a3ecee68f5433c06b1b3150a99b59d04d6b45b10",
    "grid-4k-1.png": "9b9d036a27ebdf7d1e6910f3d1c96d4a5c9b47896a0add5363c83efe00b8312b",
    "portrait.png": "4d73255fdd03025e87f86ba3bc04b78a5d703510adf522b12dc03319aab5cbab",
    "repeated-rows.png": "8dea17a7c78ccf76f3e0d7f2208a8684e39bfef57dd7e4f3b50388f900eac4ec",
    "scroll-document.png": "dcaed49c5513d520c4996813ffcd75ffa1bba0eb88dea43df3b7df61992c87fc",
}


class FixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        temp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(temp.cleanup)
        cls.parent = Path(temp.name).resolve()

        def generate():
            output = subprocess.check_output(
                [sys.executable, "-I", "-S", str(FIXTURES / "generate.py")],
                env={**os.environ, "TMPDIR": temp.name, "TMP": temp.name, "TEMP": temp.name},
                text=True,
            )
            return Path(output.strip()).resolve()

        cls.first, cls.second = generate(), generate()
        cls.manifest = json.loads((cls.first / "manifest.json").read_bytes())

    def test_repeatable_and_isolated(self):
        self.assertNotEqual(self.first, self.second)
        names = set(RGBA) | {"manifest.json"}
        for output in (self.first, self.second):
            self.assertEqual(output.parent, self.parent)
            self.assertEqual({p.name for p in output.iterdir()}, names)
        for name in names:
            self.assertEqual((self.first / name).read_bytes(), (self.second / name).read_bytes())
        self.assertEqual(self.manifest["license"], "MIT")
        self.assertEqual(self.manifest["spec"], json.loads((FIXTURES / "patterns.json").read_bytes()))
        self.assertEqual(set(self.manifest["files"]), set(RGBA))

    def decode(self, name, width, height):
        png = (self.first / name).read_bytes()
        info = self.manifest["files"][name]
        self.assertEqual(len(png), info["bytes"])
        self.assertEqual(sha256(png).hexdigest(), info["png_sha256"])
        self.assertEqual(png[:8], b"\x89PNG\r\n\x1a\n")
        offset = 8
        chunks = {}
        while offset < len(png):
            size, tag = struct.unpack_from(">I4s", png, offset)
            data = png[offset + 8:offset + 8 + size]
            crc, = struct.unpack_from(">I", png, offset + 8 + size)
            self.assertEqual(zlib.crc32(tag + data), crc)
            self.assertNotIn(tag, chunks)
            chunks[tag] = data
            offset += size + 12
        self.assertEqual(offset, len(png))
        self.assertEqual(list(chunks), [b"IHDR", b"sRGB", b"IDAT", b"IEND"])
        self.assertEqual(struct.unpack(">IIBBBBB", chunks[b"IHDR"]), (width, height, 8, 6, 0, 0, 0))
        self.assertEqual(chunks[b"sRGB"], b"\x00")
        self.assertEqual(chunks[b"IEND"], b"")
        decoded = zlib.decompress(chunks[b"IDAT"])
        stride = 1 + width * 4
        self.assertEqual(len(decoded), stride * height)
        self.assertEqual(decoded[::stride], bytes(height))
        rows = [decoded[i + 1:i + stride] for i in range(0, len(decoded), stride)]
        digest = sha256()
        for row in rows:
            digest.update(row)
        self.assertEqual(digest.hexdigest(), info["rgba_sha256"])
        self.assertEqual(digest.hexdigest(), RGBA[name])
        return rows

    def test_grid_markers_and_single_pixel_rules(self):
        white, black = bytes([255] * 4), bytes([0, 0, 0, 255])
        for label, w, h in (("1080p", 1920, 1080), ("4k", 3840, 2160)):
            for frame in (0, 1):
                rows = self.decode(f"grid-{label}-{frame}.png", w, h)
                self.assertEqual(rows[1][:4], white if frame else black)
                self.assertEqual(rows[32], white * w)
                self.assertEqual(rows[33][124:136], black + white + black)
                del rows

    def test_alpha_rotation_and_ambiguous_rows(self):
        pixels = self.decode("gradient.png", 256, 256)
        self.assertEqual(pixels[123][:4], bytes(4))
        self.assertEqual(pixels[123][3::4], bytes(range(256)))
        self.assertEqual(pixels[123][400:402], bytes([100, 123]))
        portrait = self.decode("portrait.png", 96, 160)
        self.assertEqual(portrait[0][:2], bytes([0, 95]))
        self.assertEqual(portrait[159][-4:-2], bytes([159, 0]))
        self.assertEqual(self.manifest["spec"]["patterns"][5]["origin"], [-160, -48])
        scroll = self.decode("repeated-rows.png", 256, 4096)
        self.assertEqual(scroll[1:65], scroll[65:129])
        self.assertNotEqual(scroll[509], scroll[509 - 64])
        doc = self.decode("scroll-document.png", 320, 1024)
        self.assertEqual(doc[0], bytes([255] * 4) * 320)
        self.assertEqual(doc[48], bytes([255] * 4) * 320)
        self.assertNotEqual(doc[1], doc[49])
        self.assertNotEqual(doc[100], doc[200])
