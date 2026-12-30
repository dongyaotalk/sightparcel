"""Exercise the independent reader with synthetic samples from both writers."""
import hashlib
import importlib.util
import json
from pathlib import Path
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
