import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_release as cr

ROOT = Path(__file__).resolve().parents[2]
COPIED_ITEMS = (
    "Cargo.toml",
    "Cargo.lock",
    "LICENSE",
    "NOTICE.md",
    "THIRD_PARTY.md",
    "README.md",
    "CHANGELOG.md",
    "deny.toml",
    "rust-toolchain.toml",
    "docs",
    "scripts/build_macos.sh",
    "scripts/check_schema.py",
    "scripts/requirements-schema.txt",
    "crates/capture-core/Cargo.toml",
    "crates/capture-artifact/Cargo.toml",
    "crates/capture-cli/Cargo.toml",
    "crates/capture-ffi/Cargo.toml",
    "hosts/macos/README.md",
)


def make_temp_repo(base_dir: Path) -> tuple[Path, str]:
    repo = base_dir / "repo"
    repo.mkdir()
    for rel in COPIED_ITEMS:
        src = ROOT / rel
        dst = repo / rel
        if src.is_dir():
            shutil.copytree(src, dst)
        else:
            dst.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dst)
    git = lambda *args: subprocess.check_output(
        ["git", "-C", str(repo), *args], stderr=subprocess.PIPE, text=True
    ).strip()
    git("init", "-q", "-b", "main")
    git("config", "user.name", "SightParcel Test")
    git("config", "user.email", "test@example.invalid")
    git("add", ".")
    git("commit", "-q", "-m", "fixture")
    return repo, git("rev-parse", "HEAD")


def inject_text_chunk(png_bytes: bytes) -> bytes:
    """Insert a valid-CRC tEXt chunk right before IEND."""
    iend_offset = len(png_bytes) - 12
    assert png_bytes[iend_offset + 4 : iend_offset + 8] == b"IEND"
    body = b"tEXtComment\x00leaked"
    chunk = struct.pack(">I", len(body) - 4) + body + struct.pack(">I", zlib.crc32(body) & 0xFFFFFFFF)
    return png_bytes[:iend_offset] + chunk + png_bytes[iend_offset:]


class CheckReleaseTests(unittest.TestCase):
    def test_real_checkout_and_cli_succeed(self):
        head = cr.git_head(ROOT)
        report = cr.evaluate(ROOT, {"CANDIDATE_SHA": head})
        self.assertEqual(report["errors"], [])
        self.assertEqual(report["status"], "GO")
        self.assertEqual(report["candidate"], head)
        self.assertEqual(report["scope"], "macos-intel-source-preview")
        self.assertEqual(report["version"], "0.1.0-dev")
        self.assertEqual(report["protocol_version"], "0.1")
        self.assertFalse(report["protocol_frozen"])
        self.assertEqual(report["full_platform_status"], "NO-GO")
        self.assertEqual(report["binary_release_status"], "NO-GO")
        self.assertEqual(report["targets"]["macos_x86_64_source"], "GO")
        self.assertEqual(report["targets"]["windows_x86_64_source"], "NO-GO")
        self.assertEqual(report["targets"]["macos_x86_64_binary"], "NO-GO")

        env = {k: v for k, v in os.environ.items() if k != "CANDIDATE_SHA"}
        env["CANDIDATE_SHA"] = head
        proc = subprocess.run(
            [sys.executable, str(ROOT / "scripts/check_release.py")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr + proc.stdout)
        cli_report = json.loads(proc.stdout)
        self.assertEqual(cli_report["candidate"], head)
        self.assertEqual(cli_report["status"], "GO")

    def test_wrong_or_malformed_candidate_sha_fails_closed_with_json(self):
        head = cr.git_head(ROOT)
        wrong = ("0" if head[0] != "0" else "1") + head[1:]
        for bad in (wrong, "not-a-sha", ""):
            report = cr.evaluate(ROOT, {"CANDIDATE_SHA": bad})
            self.assertEqual(report["status"], "NO-GO")
            self.assertTrue(report["errors"])

        env = {**os.environ, "CANDIDATE_SHA": wrong}
        proc = subprocess.run(
            [sys.executable, str(ROOT / "scripts/check_release.py")],
            cwd=ROOT,
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertNotEqual(proc.returncode, 0)
        cli_report = json.loads(proc.stdout)
        self.assertEqual(cli_report["status"], "NO-GO")
        self.assertTrue(any("CANDIDATE_SHA" in err for err in cli_report["errors"]))

    def test_missing_required_files_fail(self):
        for rel in (
            "docs/release/preview-report.md",
            "NOTICE.md",
            "docs/screenshots/macos-pin.png",
            "docs/protocol/schema/capture-artifact-0.1.json",
        ):
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                (repo / rel).unlink()
                report = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(report["status"], "NO-GO", rel)
                self.assertTrue(any(rel in err for err in report["errors"]), report["errors"])

    def test_false_go_and_protocol_freeze_escalations_rejected(self):
        cases = (
            ('"full_platform_verdict": "NO-GO"', '"full_platform_verdict": "GO"'),
            ('"binary_distribution_verdict": "NO-GO"', '"binary_distribution_verdict": "GO"'),
            ('"windows_x86_64_source": "NO-GO"', '"windows_x86_64_source": "GO"'),
            ('"macos_aarch64_source_gui": "NO-GO"', '"macos_aarch64_source_gui": "GO"'),
            ('"macos_x86_64_binary": "NO-GO"', '"macos_x86_64_binary": "GO"'),
            ('"artifact_format_frozen": false', '"artifact_format_frozen": true'),
            ('"bundled_optional_features": []', '"bundled_optional_features": ["ocr"]'),
        )
        for old, new in cases:
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                report_path = repo / "docs/release/preview-report.md"
                text = report_path.read_text(encoding="utf-8")
                self.assertIn(old, text)
                report_path.write_text(text.replace(old, new, 1), encoding="utf-8")
                res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(res["status"], "NO-GO", f"{old} -> {new}")

    def test_unverified_screenshots_and_png_metadata_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            # Adding a Windows screenshot while Windows is Unverified must fail.
            shutil.copy2(
                repo / "docs/screenshots/macos-capture.png",
                repo / "docs/screenshots/windows-capture.png",
            )
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("windows-capture.png" in e for e in res["errors"]))
            (repo / "docs/screenshots/windows-capture.png").unlink()

            # Injecting a tEXt metadata chunk into macos-capture.png must fail.
            shot = repo / "docs/screenshots/macos-capture.png"
            original = shot.read_bytes()
            shot.write_bytes(inject_text_chunk(original))
            res2 = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res2["status"], "NO-GO")
            self.assertTrue(any("disallowed PNG chunk tEXt" in e for e in res2["errors"]))

            # Corrupting CRC must fail.
            corrupt = bytearray(original)
            corrupt[-5] ^= 0xFF
            shot.write_bytes(bytes(corrupt))
            res3 = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res3["status"], "NO-GO")
            self.assertTrue(any("CRC" in e for e in res3["errors"]))

    def test_unapproved_feature_or_version_bump_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            ffi = repo / "crates/capture-ffi/Cargo.toml"
            ffi.write_text(ffi.read_text(encoding="utf-8") + "\n[features]\nocr = []\n", encoding="utf-8")
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("ocr" in e for e in res["errors"]))

        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            cargo = repo / "Cargo.toml"
            cargo.write_text(
                cargo.read_text(encoding="utf-8").replace('version = "0.1.0-dev"', 'version = "0.1.0"', 1),
                encoding="utf-8",
            )
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("0.1.0-dev" in e for e in res["errors"]))


if __name__ == "__main__":
    unittest.main()
