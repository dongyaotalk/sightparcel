from contextlib import redirect_stdout
from io import StringIO
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import ci_plan as ci

CORE = {"crates/capture-core/Cargo.toml", "Cargo.toml", "Cargo.lock"}
ART = CORE | {"crates/capture-artifact/Cargo.toml"}
WIN = {"hosts/windows/Cargo.toml"}
MAC = {"hosts/macos/Sources/CaptureApp/App.swift", "crates/capture-ffi/Cargo.toml", ci.MAC_BUILD}
LINUX = {"hosts/linux/Cargo.toml"}
ALL = ART | WIN | MAC | LINUX
SCHEMA = {ci.SCHEMA + "capture-artifact-0.1.json", ci.VALIDATOR, ci.REQUIREMENTS,
          "scripts/tests/test_schema.py"}
ROOT = Path(__file__).resolve().parents[2]


class PolicyTests(unittest.TestCase):
    def required(self, changed, files):
        output = ci.plan(changed, files)
        return {job for job in ci.PLATFORMS if output[job + "_required"]}

    def test_documentation_and_absent_platforms(self):
        self.assertFalse(self.required({"docs/roadmap.md", "README.md"}, ALL))
        self.assertFalse(self.required(CORE, CORE))

    def test_first_artifact_without_gui(self):
        self.assertEqual(self.required(ART - CORE, ART), {"fs_macos", "fs_windows"})

    def test_first_native_build(self):
        for new, expected in ((WIN, {"win"}), (MAC, {"mac_x64", "mac_arm64"}),
                              (LINUX, {"linux"}), ({"crates/capture-ffi/Cargo.toml"},
                                                   {"mac_x64", "mac_arm64"})):
            self.assertEqual(self.required(new, ART | new), expected)

    def test_shared_and_unknown_changes(self):
        for path in ("Cargo.toml", "Cargo.lock", "crates/capture-core/src/lib.rs",
                     "crates/capture-cli/src/main.rs", "tests/fixtures/patterns.json",
                     "docs/protocol/capture-artifact.md", "unclassified/path"):
            files = ALL | {"crates/capture-cli/Cargo.toml"}
            self.assertEqual(self.required({path}, files), set(ci.PLATFORMS))
        self.assertEqual(self.required(SCHEMA, ALL | SCHEMA), set(ci.PLATFORMS))
        self.assertRaises(ValueError, ci.plan, set(), CORE)
        self.assertRaises(ValueError, ci.plan, {"../other"}, CORE)

    def test_first_feature_and_lite(self):
        self.assertFalse(ci.plan(MAC, ALL)["mac_ocr"])
        for filename, key in (("OCR.swift", "mac_ocr"), ("Record.swift", "mac_recording")):
            source = {"hosts/macos/Sources/CaptureApp/" + filename}
            self.assertTrue(ci.plan(source, ALL | source)[key])
        self.assertTrue(ci.plan({"Cargo.lock"}, ALL, {"recording"})["mac_recording"])

    def test_removed_hooks(self):
        for tool, test in ci.HOOK_TESTS.items():
            self.assertRaises(ValueError, ci.plan, {tool}, CORE | {test})
            self.assertRaises(ValueError, ci.plan, {tool, test}, CORE)
        self.assertRaises(ValueError, ci.plan, MAC, ALL - {ci.MAC_BUILD})
        self.assertRaises(ValueError, ci.plan, WIN, ART)
        for path in SCHEMA:
            self.assertRaises(ValueError, ci.plan, SCHEMA, ART | (SCHEMA - {path}))

    def test_schema_interpreters(self):
        self.assertEqual(ci.venv_python(True).as_posix(), ".venv-schema/Scripts/python.exe")
        self.assertEqual(ci.venv_python(False).as_posix(), ".venv-schema/bin/python")
        with patch.object(ci, "git_files", return_value=SCHEMA), \
                patch.object(Path, "read_text", return_value="data"), \
                patch.object(Path, "glob", return_value=[Path("example.json")]), \
                patch.object(Path, "is_file", return_value=False), \
                patch.object(ci, "run") as run:
            self.assertRaises(ValueError, ci.python_checks, False)
            run.assert_not_called()
            with patch.object(Path, "is_file", return_value=True):
                ci.python_checks(True)
            calls = [call.args for call in run.call_args_list]
            self.assertIn("--require-hashes", calls[-3])
            self.assertIn("--only-binary=:all:", calls[-3])
            self.assertEqual(calls[-2], (ci.venv_python(os.name == "nt"), ci.VALIDATOR))
            self.assertEqual(calls[-2][0], calls[-1][0])
            self.assertIn("unittest", calls[-1])

    def jobs(self, event):
        outputs = ci.plan(CORE, CORE)
        outputs = {name: str(value).lower() for name, value in outputs.items()}
        return {"plan": {"result": "success", "outputs": outputs}, "core": {"result": "success"},
                "contract": {"result": "success" if event == "pull_request" else "skipped"},
                **{job: {"result": "skipped"} for job in ci.PLATFORMS}}

    def test_initial_push_needs_real_core(self):
        jobs = self.jobs("push")
        with redirect_stdout(StringIO()):
            ci.gate("push", jobs)
            self.assertRaises(ValueError, ci.gate, "pull_request", jobs)
            self.assertRaises(ValueError, ci.gate, "workflow_dispatch", jobs)
            for name in ("core", "plan"):
                with patch.dict(jobs[name], result="skipped"):
                    self.assertRaises(ValueError, ci.gate, "push", jobs)

    def test_missing_or_unsuccessful_jobs_block(self):
        with redirect_stdout(StringIO()):
            jobs = self.jobs("pull_request")
            ci.gate("pull_request", jobs)
            for job in ci.PLATFORMS:
                jobs["plan"]["outputs"][job + "_required"] = "true"
                for result in ("skipped", "failure", "neutral", "cancelled", ""):
                    jobs[job]["result"] = result
                    self.assertRaises(ValueError, ci.gate, "pull_request", jobs)
                jobs[job]["result"] = "success"
                ci.gate("pull_request", jobs)
                self.assertRaises(ValueError, ci.gate, "pull_request",
                                  {k: v for k, v in jobs.items() if k != job})
            del jobs["plan"]["outputs"]["win_required"]
            self.assertRaises(ValueError, ci.gate, "pull_request", jobs)

    def test_initial_event_from_git_tree(self):
        with tempfile.TemporaryDirectory() as folder:
            payload, output = Path(folder) / "event", Path(folder) / "outputs"
            payload.write_text(json.dumps({"before": "0" * 40}), encoding="utf-8")
            env = {"GITHUB_EVENT_NAME": "push", "GITHUB_EVENT_PATH": str(payload),
                   "GITHUB_OUTPUT": str(output), "GITHUB_SHA": "a" * 40}
            with patch.dict(os.environ, env), patch.object(ci, "revision", return_value="a" * 40), \
                    patch.object(ci, "git") as git, \
                    patch.object(ci, "git_files", return_value=CORE), redirect_stdout(StringIO()):
                ci.event_plan()
                git.assert_called_once_with("diff-tree", "--root", "--check", "a" * 40)
                self.assertIn("fs_windows_required=false", output.read_text(encoding="utf-8"))
                os.environ["GITHUB_SHA"] = "b" * 40
                self.assertRaises(ValueError, ci.event_plan)

    def test_workflows(self):
        base = ROOT / ".github/workflows"
        caller = (base / "ci.yml").read_text(encoding="utf-8")
        platform = (base / "platform.yml").read_text(encoding="utf-8")
        self.assertIn("if: always()", caller)
        self.assertEqual(caller.count("name: merge-check"), 1)
        self.assertIn("needs: [plan, core, contract, " + ", ".join(ci.PLATFORMS) + "]", caller)
        self.assertNotIn("pull_request_target", caller)
        self.assertNotIn("paths:", caller)
        for job in ci.PLATFORMS:
            self.assertIn(f"if: needs.plan.outputs.{job}_required == 'true'", caller)
        self.assertIn("cargo test --locked -p sightparcel-artifact\n", platform)
        self.assertIn("cargo test --locked -p sightparcel-artifact --no-default-features", platform)
        self.assertIn("cargo test --locked -p sightparcel-cli", platform)
        self.assertIn("bash scripts/build_macos.sh", platform)
        self.assertIn("--run-tests", platform)

    def test_p3_requires_report_and_exact_sha(self):
        sha = "b" * 40
        with patch.dict(os.environ, CANDIDATE_SHA=sha), patch.object(ci, "revision", return_value=sha), \
                patch.object(Path, "read_text", return_value="report"), \
                patch("subprocess.check_output") as command:
            for data in ("{}", '{"candidate":"bad","status":"GO"}',
                         json.dumps({"candidate": sha, "status": "NO-GO"})):
                command.return_value = data
                self.assertRaises((KeyError, ValueError), ci.candidate)
            with patch.object(Path, "read_text", return_value=""):
                self.assertRaises(ValueError, ci.candidate)
