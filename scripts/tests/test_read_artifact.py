"""Exercise the independent reader with synthetic samples from both writers."""
import hashlib
import importlib.util
import json
from pathlib import Path
import struct
import subprocess
import tempfile
import unittest
import zlib

ROOT = Path(__file__).resolve().parents[2]
EXAMPLES = ROOT / "docs/protocol/examples"


def module(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


reader = module("reader", EXAMPLES / "read_artifact.py")
generator = module("fixtures", ROOT / "tests/fixtures/generate.py")


class ConsumerTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.parent = Path(tmp.name)
        self.png, _ = generator.encode(dict(kind="gradient", width=6, height=6), dict(seed=7))

    def cli(self, *args):
        subprocess.run(["cargo", "run", "--quiet", "--locked", "--offline",
                        "-p", "sightparcel-cli", "--", *args], cwd=ROOT,
                       stdout=subprocess.PIPE, check=True, timeout=120)

    def independent(self, reverse=False):
        doc = json.loads((EXAMPLES / "minimal.json").read_bytes())
        root = self.parent / ("ba.capart" if reverse else "ab.capart")
        (root / "resources").mkdir(parents=True)
        digest = hashlib.sha256(self.png).hexdigest()
        entry = doc["resources"][0]
        # Deflate bytes may vary across zlib versions. Bind to the local stream.
        entry.update(path=f"resources/{digest}.png", sha256=digest, byte_length=len(self.png))
        (root / entry["path"]).write_bytes(self.png)
        if reverse:
            doc["annotations"].reverse()
            for order, item in enumerate(doc["annotations"]):
                item["order"] = order
        (root / "manifest.json").write_text(json.dumps(doc), encoding="utf8")
        (root / "COMMITTED").touch()
        return root, doc

    def test_two_valid_orders_and_rust_render(self):
        for reverse in (False, True):
            path, _ = self.independent(reverse)
            rows, order = reader.read_fixture(self.parent, path.name)
            self.assertEqual(order, ["blue", "red"] if reverse else ["red", "blue"])
            self.assertEqual((len(rows), len(rows[0])), (3, 16))
            self.assertEqual(rows[0][:4], bytes((1, 2, 10, 1)))
            self.assertEqual(rows[-1][-4:], bytes((4, 4, 15, 4)))
            out = self.parent / f"{path.stem}.png"
            self.cli("export-image", path, out)
            expected = bytes.fromhex("ff0000ff" if reverse else "0000ffff")
            self.assertEqual(reader.rgba(out.read_bytes(), 4, 3), expected * 12)

    def test_rust_writer_and_identical_pixels_across_encoders(self):
        original = self.parent / "gradient.png"
        original.write_bytes(self.png)
        path = self.parent / "rust.capart"
        self.cli("import", original, path)
        rows, order = reader.read_fixture(self.parent, path.name)
        self.assertEqual(order, [])
        self.assertEqual(rows[0][:4], bytes(4))
        self.assertEqual(rows[2][4:8], bytes((1, 2, 10, 1)))
        output = self.parent / "shared.capart"
        self.cli("share", path, output)
        manifest = json.loads((output / "manifest.json").read_bytes())
        self.assertEqual(manifest["kind"], "flattened_share")
        self.assertIsNone(manifest["source"])
        self.assertFalse(manifest["annotations"])
        self.assertEqual(len(manifest["resources"]), 1)
        raw = (output / manifest["resources"][0]["path"]).read_bytes()
        initial = json.loads((path / "manifest.json").read_bytes())
        self.assertEqual(raw, (path / initial["resources"][0]["path"]).read_bytes())
        self.assertEqual(reader.rgba(raw, 6, 6), b"".join(rows))
        self.assertEqual(reader.rgba(self.png, 6, 6), b"".join(rows))
        compressed = zlib.compress(b"".join(b"\0" + row for row in rows), 0)
        different = (raw[:46] + generator.chunk(b"IDAT", compressed) + generator.chunk(b"IEND", b""))
        self.assertNotEqual(raw, different)
        self.assertEqual(reader.rgba(different, 6, 6), b"".join(rows))
        changed = self.parent / "changed.png"
        changed.write_bytes(different)
        reencoded = self.parent / "second.capart"
        self.cli("import", changed, reencoded)
        self.assertEqual(reader.read_fixture(self.parent, reencoded.name), (rows, []))

    def test_ux04_extended_annotations_and_masks(self):
        root, doc = self.independent()
        # Add a tiny valid mask resource and replace layers with all five new kinds.
        mask_pixels = bytes((255, 255, 255, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        raw = b"".join(b"\0" + mask_pixels[y*8:(y+1)*8] for y in range(2))
        mask_png = (b"\x89PNG\r\n\x1a\n" + generator.chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0))
                    + generator.chunk(b"sRGB", b"\0") + generator.chunk(b"IDAT", zlib.compress(raw))
                    + generator.chunk(b"IEND", b""))
        digest = hashlib.sha256(mask_png).hexdigest()
        (root / "resources" / (digest + ".png")).write_bytes(mask_png)
        doc["resources"].append(dict(id="mask-text", role="mask", media_type="image/png",
                                     sha256=digest, path=f"resources/{digest}.png",
                                     byte_length=len(mask_png), width=2, height=2, derivation=None))
        def ann(i, kind, fill=None, **geom):
            return dict(id=f"a{i}", order=i, visible=True, cap="round", join="round",
                        fill=fill, stroke_width_p16=32, color=[255, 0, 0, 255],
                        geometry=dict(kind=kind, **geom))
        doc["annotations"] = [
            ann(0, "ellipse", fill=[0, 0, 255, 128], x_16=16, y_16=16, width_16=64, height_16=64),
            ann(1, "highlight", fill=[255, 255, 0, 80], x_16=16, y_16=16, width_16=48, height_16=32),
            ann(2, "mosaic", x_16=32, y_16=16, width_16=48, height_16=48, block_size_px=4),
            ann(3, "step", x_16=48, y_16=16, width_16=32, height_16=32, number=999),
            ann(4, "text", x_16=16, y_16=48, width_16=32, height_16=32, text="你好 A",
                font_family="system", font_size_p16=320, mask_resource_id="mask-text"),
        ]
        doc["required_features"] = ["annotations-1", "annotations-2"]
        manifest = root / "manifest.json"
        manifest.write_text(json.dumps(doc), encoding="utf8")
        rows, order = reader.read_fixture(self.parent, root.name)
        self.assertEqual(order, ["a0", "a1", "a2", "a3", "a4"])
        self.assertEqual(len(rows), 3)
        # Rust exposes the same fixture through CLI export with all layers intact.
        out = self.parent / "ux04.png"
        self.cli("export-image", root, out)
        self.assertNotEqual(reader.rgba(out.read_bytes(), 4, 3), b"".join(rows))
        def reject(mutator):
            candidate = json.loads(json.dumps(doc))
            mutator(candidate)
            manifest.write_text(json.dumps(candidate), encoding="utf8")
            with self.assertRaises(ValueError):
                reader.read_fixture(self.parent, root.name)
        reject(lambda d: d["required_features"].remove("annotations-2"))
        reject(lambda d: d["required_features"].append("future"))
        reject(lambda d: d["required_features"].remove("annotations-1"))
        reject(lambda d: d["annotations"][4]["geometry"].update(width_16=48))
        reject(lambda d: d["annotations"][4]["geometry"].update(mask_resource_id="missing"))
        reject(lambda d: d["annotations"][3]["geometry"].update(number=1000))
        reject(lambda d: d["annotations"][2]["geometry"].update(block_size_px=1))
        # An unreferenced mask is invalid, not silently dropped.
        orphan_digest = digest
        def add_orphan(d):
            entry = dict(d["resources"][1])
            entry["id"] = "mask-orphan"
            d["resources"].append(entry)
        # Reuse the same PNG under a different id would duplicate a path, so
        # remove the text layer instead to make the existing mask unreferenced.
        reject(lambda d: d["annotations"].pop())
        manifest.write_text(json.dumps(doc), encoding="utf8")
        # Old valid 0.1 files remain readable by the updated example.
        rows_old, _ = reader.read_fixture(self.parent, "ab.capart")
        self.assertEqual(len(rows_old), 3)

    def test_ux042_shared_mask_and_mask_pixel_contract(self):
        root, doc = self.independent()
        mask_pixels = bytes((255, 255, 255, 255, 255, 255, 255, 128, 0, 0, 0, 0, 0, 0, 0, 0))
        raw = b"".join(b"\0" + mask_pixels[y*8:(y+1)*8] for y in range(2))
        mask_png = (b"\x89PNG\r\n\x1a\n" + generator.chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0))
                    + generator.chunk(b"sRGB", b"\0") + generator.chunk(b"IDAT", zlib.compress(raw))
                    + generator.chunk(b"IEND", b""))
        digest = hashlib.sha256(mask_png).hexdigest()
        (root / "resources" / (digest + ".png")).write_bytes(mask_png)
        doc["resources"].append(dict(id="mask-shared", role="mask", media_type="image/png",
                                     sha256=digest, path=f"resources/{digest}.png",
                                     byte_length=len(mask_png), width=2, height=2, derivation=None))
        def ann(i, x16):
            return dict(id=f"t{i}", order=i, visible=True, cap="round", join="round",
                        fill=None, stroke_width_p16=32, color=[255, 0, 0, 255],
                        geometry=dict(kind="text", x_16=x16, y_16=16, width_16=32, height_16=32,
                                      text=f"共享{i}", font_family="system", font_size_p16=320,
                                      mask_resource_id="mask-shared"))
        doc["annotations"] = [ann(0, 16), ann(1, 32)]
        doc["required_features"] = ["annotations-1", "annotations-2"]
        manifest = root / "manifest.json"
        manifest.write_text(json.dumps(doc), encoding="utf8")
        rows, order = reader.read_fixture(self.parent, root.name)
        self.assertEqual(order, ["t0", "t1"])
        self.assertEqual(len(rows), 3)

        def reject(mutator):
            candidate = json.loads(json.dumps(doc))
            mutator(candidate)
            manifest.write_text(json.dumps(candidate), encoding="utf8")
            with self.assertRaises(ValueError):
                reader.read_fixture(self.parent, root.name)

        reject(lambda d: d["annotations"][1]["geometry"].update(mask_resource_id="missing"))
        reject(lambda d: d["annotations"][1]["geometry"].update(width_16=48))
        reject(lambda d: d["resources"][1].update(role="source"))
        reject(lambda d: d["annotations"].clear())
        manifest.write_text(json.dumps(doc), encoding="utf8")

        # Recompute digest, path, length and a valid PNG for [34,56,78,180].
        bad_pixels = bytes((34, 56, 78, 180, 255, 255, 255, 128, 0, 0, 0, 0, 0, 0, 0, 0))
        bad_raw = b"".join(b"\0" + bad_pixels[y*8:(y+1)*8] for y in range(2))
        bad_png = (b"\x89PNG\r\n\x1a\n" + generator.chunk(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 6, 0, 0, 0))
                   + generator.chunk(b"sRGB", b"\0") + generator.chunk(b"IDAT", zlib.compress(bad_raw))
                   + generator.chunk(b"IEND", b""))
        bad_digest = hashlib.sha256(bad_png).hexdigest()
        (root / "resources" / (digest + ".png")).unlink()
        (root / "resources" / (bad_digest + ".png")).write_bytes(bad_png)
        entry = doc["resources"][1]
        entry.update(sha256=bad_digest, path=f"resources/{bad_digest}.png", byte_length=len(bad_png))
        manifest.write_text(json.dumps(doc), encoding="utf8")
        with self.assertRaises(ValueError):
            reader.read_fixture(self.parent, root.name)

    def test_refuse_invalid_subset(self):
        root, original = self.independent()
        manifest = root / "manifest.json"
        raw = manifest.read_bytes()
        def reject():
            with self.assertRaises(ValueError):
                reader.read_fixture(self.parent, root.name)

        for key, value in (("required_features", ["annotations-1", "future"]),
                           ("crop", dict(x=4, y=1, width=3, height=1))):
            manifest.write_text(json.dumps({**original, key: value}), encoding="utf8")
            reject()
        for key, value in (("path", "../secret"), ("byte_length", 5), ("height", 12)):
            doc = json.loads(raw)
            doc["resources"][0][key] = value
            manifest.write_text(json.dumps(doc), encoding="utf8")
            reject()
        manifest.write_bytes(b'{"crop":{},' + raw[1:])
        reject()
        manifest.write_bytes(raw)
        resource = root / original["resources"][0]["path"]
        resource.write_bytes(self.png[:-1]+b"!")
        reject()
        resource.write_bytes(self.png)
        (root / "COMMITTED").write_bytes(b"x")
        reject()
        (root / "COMMITTED").unlink()
        reject()
        self.assertRaises(ValueError, reader.read_fixture, self.parent, "../ab.capart")
