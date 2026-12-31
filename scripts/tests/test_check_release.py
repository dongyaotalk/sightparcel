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
        self.assertEqual(report["release_phase"], "phase-a-internal-only")
        self.assertEqual(report["scope"], "macos-intel-source-preview")
        self.assertEqual(report["version"], "0.1.0-preview.1")
        self.assertEqual(report["macos_bundle_short_version"], "0.1.0")
        self.assertEqual(report["protocol_version"], "0.1")
        self.assertFalse(report["protocol_frozen"])
        self.assertEqual(report["full_platform_status"], "NO-GO")
        self.assertEqual(report["binary_release_status"], "NO-GO")
        self.assertEqual(report["targets"]["headless_rust_and_cli_source"], "GO")
        self.assertEqual(report["targets"]["macos_x86_64_source"], "GO")
        self.assertEqual(report["targets"]["windows_x86_64_source"], "NO-GO")
        self.assertEqual(report["targets"]["macos_x86_64_binary"], "NO-GO")
        self.assertGreaterEqual(report["phase_a_artifacts_count"], 1)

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
        self.assertEqual(cli_report["version"], "0.1.0-preview.1")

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
            "docs/release/approved-version.md",
            "docs/decisions/0019-approved-version.md",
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

    def test_version_drift_across_cargo_lock_docs_and_report_rejected(self):
        # Cargo.toml reverted to 0.1.0-dev or bumped without approval.
        for bad_ver in ("0.1.0-dev", "0.1.0", "0.2.0"):
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                cargo = repo / "Cargo.toml"
                cargo.write_text(
                    cargo.read_text(encoding="utf-8").replace(
                        'version = "0.1.0-preview.1"', f'version = "{bad_ver}"', 1
                    ),
                    encoding="utf-8",
                )
                res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(res["status"], "NO-GO", bad_ver)
                self.assertTrue(any("0.1.0-preview.1" in e for e in res["errors"]), res["errors"])

        # Cargo.lock member drift rejected.
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            lock = repo / "Cargo.lock"
            lock.write_text(
                lock.read_text(encoding="utf-8").replace('version = "0.1.0-preview.1"', 'version = "0.1.0-dev"', 1),
                encoding="utf-8",
            )
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("Cargo.lock" in e for e in res["errors"]), res["errors"])

        # Stale 0.1.0-dev marker in README.md or docs/README.zh-CN.md rejected.
        for readme_rel in ("README.md", "docs/README.zh-CN.md"):
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                p = repo / readme_rel
                p.write_text(p.read_text(encoding="utf-8") + "\n0.1.0-dev\n", encoding="utf-8")
                res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(res["status"], "NO-GO", readme_rel)
                self.assertTrue(any("0.1.0-dev" in e for e in res["errors"]), res["errors"])

        # Approved report version or bundle short version mismatch rejected.
        for old, new in (
            ('"workspace_version": "0.1.0-preview.1"', '"workspace_version": "0.1.0"'),
            ('"macos_bundle_short_version": "0.1.0"', '"macos_bundle_short_version": "0.2.0"'),
        ):
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                rp = repo / "docs/release/approved-version.md"
                text = rp.read_text(encoding="utf-8")
                self.assertIn(old, text)
                rp.write_text(text.replace(old, new, 1), encoding="utf-8")
                res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(res["status"], "NO-GO", f"{old} -> {new}")

    def test_false_go_artifact_stage_missing_evidence_and_freeze_rejected(self):
        cases = (
            ('"full_platform_verdict": "NO-GO"', '"full_platform_verdict": "GO"'),
            ('"binary_distribution_verdict": "NO-GO"', '"binary_distribution_verdict": "GO"'),
            ('"windows_x86_64_source": "NO-GO"', '"windows_x86_64_source": "GO"'),
            ('"macos_aarch64_source_gui": "NO-GO"', '"macos_aarch64_source_gui": "GO"'),
            ('"macos_x86_64_binary": "NO-GO"', '"macos_x86_64_binary": "GO"'),
            ('"release_phase": "phase-a-internal-only"', '"release_phase": "phase-b-public"'),
            ('"signing_and_notarization_status": "not-authorized-unsigned"', '"signing_and_notarization_status": "signed"'),
            ('"public_tag_and_release_status": "not-authorized"', '"public_tag_and_release_status": "published"'),
            ('"stage": "phase-a-unsigned-internal-observation"', '"stage": "signed-release"'),
            ('"public_distribution": "NO-GO"', '"public_distribution": "GO"'),
            ('"artifact_format_frozen": false', '"artifact_format_frozen": true'),
            ('"bundled_optional_features": []', '"bundled_optional_features": ["ocr"]'),
        )
        for old, new in cases:
            with tempfile.TemporaryDirectory() as tmp:
                repo, sha = make_temp_repo(Path(tmp))
                report_path = repo / "docs/release/approved-version.md"
                text = report_path.read_text(encoding="utf-8")
                self.assertIn(old, text, old)
                report_path.write_text(text.replace(old, new, 1), encoding="utf-8")
                res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
                self.assertEqual(res["status"], "NO-GO", f"{old} -> {new}")

        # Malformed artifact digest rejected.
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            report_path = repo / "docs/release/approved-version.md"
            text = report_path.read_text(encoding="utf-8")
            idx = text.find('"sha256": "')
            self.assertGreater(idx, 0)
            mutated = text[: idx + 11] + "not-a-valid-sha256" + text[idx + 11 + 64 :]
            report_path.write_text(mutated, encoding="utf-8")
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("sha256" in e for e in res["errors"]), res["errors"])

        # Missing macOS Intel device evidence in platform-support.md must block GO.
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            ps = repo / "docs/platform-support.md"
            lines = ps.read_text(encoding="utf-8").splitlines()
            updated = []
            replaced = False
            for line in lines:
                if line.startswith("| macOS Intel |"):
                    updated.append("| macOS Intel | ScreenCaptureKit | Local build | Unverified | Pending |")
                    replaced = True
                else:
                    updated.append(line)
            self.assertTrue(replaced)
            ps.write_text("\n".join(updated) + "\n", encoding="utf-8")
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("macos_x86_64_source" in e for e in res["errors"]), res["errors"])

        # Unexpected 1.0 schema file rejected without freeze authorization.
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            (repo / "docs/protocol/schema/capture-artifact-1.0.json").write_text("{}", encoding="utf-8")
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("capture-artifact-1.0.json" in e for e in res["errors"]), res["errors"])

    def test_unverified_screenshots_and_png_metadata_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            shutil.copy2(
                repo / "docs/screenshots/macos-capture.png",
                repo / "docs/screenshots/windows-capture.png",
            )
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("windows-capture.png" in e for e in res["errors"]))
            (repo / "docs/screenshots/windows-capture.png").unlink()

            shot = repo / "docs/screenshots/macos-capture.png"
            original = shot.read_bytes()
            shot.write_bytes(inject_text_chunk(original))
            res2 = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res2["status"], "NO-GO")
            self.assertTrue(any("disallowed PNG chunk tEXt" in e for e in res2["errors"]))

            corrupt = bytearray(original)
            corrupt[-5] ^= 0xFF
            shot.write_bytes(bytes(corrupt))
            res3 = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res3["status"], "NO-GO")
            self.assertTrue(any("CRC" in e for e in res3["errors"]))

    def test_unapproved_cargo_feature_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            repo, sha = make_temp_repo(Path(tmp))
            ffi = repo / "crates/capture-ffi/Cargo.toml"
            ffi.write_text(ffi.read_text(encoding="utf-8") + "\n[features]\nocr = []\n", encoding="utf-8")
            res = cr.evaluate(repo, {"CANDIDATE_SHA": sha})
            self.assertEqual(res["status"], "NO-GO")
            self.assertTrue(any("ocr" in e for e in res["errors"]))


if __name__ == "__main__":
    unittest.main()
