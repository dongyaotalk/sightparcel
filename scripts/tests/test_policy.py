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


NON_MAC = set(ci.PLATFORMS) - set(ci.MAC_PLATFORMS)


def make_run(run_id, sha, *, path=ci.MAC_WORKFLOW, event="schedule", branch="main",
             status="completed", created_at="2026-12-31T03:17:00Z", repo=ci.REPO):
    return {
        "id": run_id,
        "path": path,
        "event": event,
        "head_branch": branch,
        "head_sha": sha,
        "status": status,
        "created_at": created_at,
        "head_repository": {"full_name": repo},
        "repository": {"full_name": repo},
    }


def make_plan_job(sha, *, status="completed", conclusion="success"):
    return {
        "name": "plan",
        "head_sha": sha,
        "status": status,
        "conclusion": conclusion,
        "runner_name": "GitHub Actions 1",
        "labels": ["ubuntu-24.04"],
        "steps": [],
    }


def make_mac_job(target, sha, *, status="completed", conclusion="success",
                 runner="GitHub Actions 10", labels=None, step_conclusion="success",
                 step_name=ci.MAC_STEP, name=None):
    return {
        "name": f"{target} / verify" if name is None else name,
        "head_sha": sha,
        "status": status,
        "conclusion": conclusion,
        "runner_name": runner,
        "labels": [ci.MAC_RUNNERS[target]] if labels is None else labels,
        "steps": [{"name": step_name, "status": "completed", "conclusion": step_conclusion}],
    }


def make_skipped_job(target, sha):
    return {
        "name": target,
        "head_sha": sha,
        "status": "completed",
        "conclusion": "skipped",
        "runner_name": None,
        "labels": [],
        "steps": [],
    }


def jobs_in_run(run_id, jobs):
    # The actual Jobs API returns this field for plan, native and skipped jobs.
    return [{"run_id": run_id, **job} for job in jobs]


class PolicyTests(unittest.TestCase):
    def required(self, changed, files):
        output = ci.plan(changed, files)
        return {job for job in ci.PLATFORMS if output[job + "_required"]}

    def mac_required(self, files, features=()):
        output = ci.mac_scope(files, features)
        return {job for job in ci.MAC_PLATFORMS if output[job]}

    def test_documentation_and_absent_platforms(self):
        self.assertFalse(self.required({"docs/roadmap.md", "README.md"}, ALL))
        self.assertFalse(self.required(CORE, CORE))
        self.assertFalse(self.mac_required(CORE))

    def test_first_artifact_without_gui(self):
        self.assertEqual(self.required(ART - CORE, ART), {"fs_windows"})
        self.assertEqual(self.mac_required(ART), {"fs_macos"})

    def test_first_native_build(self):
        for new, expected in ((WIN, {"win"}), (MAC, set()),
                              (LINUX, {"linux"}), ({"crates/capture-ffi/Cargo.toml"}, set())):
            self.assertEqual(self.required(new, ART | new), expected)
        for new in (MAC, {"crates/capture-ffi/Cargo.toml"}):
            self.assertEqual(self.mac_required(ART | new), set(ci.MAC_PLATFORMS))

    def test_shared_and_unknown_changes(self):
        for path in ("Cargo.toml", "Cargo.lock", "crates/capture-core/src/lib.rs",
                     "crates/capture-cli/src/main.rs", "tests/fixtures/patterns.json",
                     "docs/protocol/capture-artifact.md", "unclassified/path"):
            files = ALL | {"crates/capture-cli/Cargo.toml"}
            self.assertEqual(self.required({path}, files), NON_MAC)
        self.assertEqual(self.required(SCHEMA, ALL | SCHEMA), NON_MAC)
        self.assertEqual(self.mac_required(ALL | SCHEMA), set(ci.MAC_PLATFORMS))
        self.assertRaises(ValueError, ci.plan, set(), CORE)
        self.assertRaises(ValueError, ci.plan, {"../other"}, CORE)
        self.assertRaises(ValueError, ci.mac_scope, set())
        self.assertRaises(ValueError, ci.mac_scope, CORE | {"../other"})

    def test_first_feature_and_lite(self):
        self.assertFalse(ci.plan(MAC, ALL)["mac_ocr"])
        self.assertFalse(ci.mac_scope(ALL)["mac_ocr"])
        for filename, key in (("OCR.swift", "mac_ocr"), ("Record.swift", "mac_recording")):
            source = {"hosts/macos/Sources/CaptureApp/" + filename}
            self.assertTrue(ci.plan(source, ALL | source)[key])
            self.assertTrue(ci.mac_scope(ALL | source)[key])
        self.assertTrue(ci.plan({"Cargo.lock"}, ALL, {"recording"})["mac_recording"])
        self.assertTrue(ci.mac_scope(ALL, {"ocr"})["mac_ocr"])
        self.assertTrue(ci.mac_scope(ALL, {"recording"})["mac_recording"])

    def test_removed_hooks(self):
        for tool, test in ci.HOOK_TESTS.items():
            self.assertRaises(ValueError, ci.plan, {tool}, CORE | {test})
            self.assertRaises(ValueError, ci.plan, {tool, test}, CORE)
            self.assertRaises(ValueError, ci.mac_scope, CORE | {tool})
        self.assertRaises(ValueError, ci.plan, MAC, ALL - {ci.MAC_BUILD})
        self.assertRaises(ValueError, ci.mac_scope, ALL - {ci.MAC_BUILD})
        self.assertRaises(ValueError, ci.plan, WIN, ART)
        self.assertRaises(ValueError, ci.mac_scope, ART | {"hosts/windows/src/main.rs"})
        for path in SCHEMA:
            self.assertRaises(ValueError, ci.plan, SCHEMA, ART | (SCHEMA - {path}))
            self.assertRaises(ValueError, ci.mac_scope, ART | (SCHEMA - {path}))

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
            self.assertRaises(ValueError, ci.gate, "schedule", jobs)
            for name in ("core", "plan"):
                with patch.dict(jobs[name], result="skipped"):
                    self.assertRaises(ValueError, ci.gate, "push", jobs)

    def test_missing_or_unsuccessful_jobs_block(self):
        with redirect_stdout(StringIO()):
            jobs = self.jobs("pull_request")
            ci.gate("pull_request", jobs)
            for job in NON_MAC:
                jobs["plan"]["outputs"][job + "_required"] = "true"
                for result in ("skipped", "failure", "neutral", "cancelled", ""):
                    jobs[job]["result"] = result
                    self.assertRaises(ValueError, ci.gate, "pull_request", jobs)
                jobs[job]["result"] = "success"
                ci.gate("pull_request", jobs)
                self.assertRaises(ValueError, ci.gate, "pull_request",
                                  {k: v for k, v in jobs.items() if k != job})
            for job in ci.MAC_PLATFORMS:
                jobs["plan"]["outputs"][job + "_required"] = "true"
                jobs[job]["result"] = "success"
                self.assertRaises(ValueError, ci.gate, "pull_request", jobs)
                jobs["plan"]["outputs"][job + "_required"] = "false"
                for result in ("success", "failure", "neutral", "cancelled", ""):
                    jobs[job]["result"] = result
                    self.assertRaises(ValueError, ci.gate, "pull_request", jobs)
                jobs[job]["result"] = "skipped"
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
                text = output.read_text(encoding="utf-8")
                self.assertIn("fs_windows_required=false", text)
                self.assertIn("fs_macos_required=false", text)
                self.assertIn("mac_x64_required=false", text)
                self.assertIn("mac_arm64_required=false", text)
                os.environ["GITHUB_SHA"] = "b" * 40
                self.assertRaises(ValueError, ci.event_plan)

    def test_workflows(self):
        base = ROOT / ".github/workflows"
        caller = (base / "ci.yml").read_text(encoding="utf-8")
        platform = (base / "platform.yml").read_text(encoding="utf-8")
        daily = (base / "macos-compat.yml").read_text(encoding="utf-8")
        release = (base / "release-check.yml").read_text(encoding="utf-8")
        self.assertIn("if: always()", caller)
        self.assertEqual(caller.count("name: merge-check"), 1)
        self.assertIn("needs: [plan, core, contract, " + ", ".join(ci.PLATFORMS) + "]", caller)
        self.assertNotIn("pull_request_target", caller)
        self.assertNotIn("paths:", caller)
        for job in ci.PLATFORMS:
            self.assertIn(f"if: needs.plan.outputs.{job}_required == 'true'", caller)
        self.assertIn('[[ "$(git rev-parse HEAD)" == "$GITHUB_SHA" ]]', platform)
        self.assertIn('[[ "$host" == "$target" ]]', platform)
        self.assertIn("cargo test --locked -p sightparcel-artifact\n", platform)
        self.assertIn("cargo test --locked -p sightparcel-artifact --no-default-features", platform)
        self.assertIn("cargo test --locked -p sightparcel-cli", platform)
        self.assertIn("bash scripts/build_macos.sh", platform)
        self.assertIn("--run-tests", platform)
        self.assertIn("schedule:", daily)
        self.assertIn("cron: '17 3 * * *'", daily)
        self.assertIn("workflow_dispatch:", daily)
        dispatch = daily.split("workflow_dispatch:", 1)[1].split("permissions:", 1)[0]
        self.assertIn("candidate:", dispatch)
        self.assertIn("required: true", dispatch)
        self.assertIn('[[ "$GITHUB_REF" == refs/heads/main ]]', daily)
        self.assertIn('[[ "$CANDIDATE_SHA" =~ ^[0-9a-f]{40}$ ]]', daily)
        self.assertIn('[[ "$CANDIDATE_SHA" == "$GITHUB_SHA" ]]', daily)
        self.assertLess(daily.index('[[ "$CANDIDATE_SHA" == "$GITHUB_SHA" ]]'),
                        daily.index("uses: actions/checkout"))
        for forbidden in ("pull_request", "pull_request_target",
                          "push:", "continue-on-error", ": write"):
            self.assertNotIn(forbidden, daily)
        self.assertIn("group: macos-compat-main", daily)
        self.assertIn("cancel-in-progress: false", daily)
        self.assertIn("python3 scripts/ci_plan.py macos", daily)
        for job in ci.MAC_PLATFORMS:
            self.assertIn(f"if: needs.plan.outputs.{job} == 'true'", daily)
        self.assertIn("ocr: ${{ needs.plan.outputs.mac_ocr == 'true' }}", daily)
        self.assertIn("recording: ${{ needs.plan.outputs.mac_recording == 'true' }}", daily)
        self.assertIn("actions: read", release)
        self.assertNotIn(": write", release)
        ev_pos = release.index("python3 policy/scripts/ci_plan.py mac-evidence")
        cand_pos = release.index("python3 ../policy/scripts/ci_plan.py candidate")
        self.assertLess(ev_pos, cand_pos)

    def test_workflow_event_selection(self):
        sha = "a" * 40
        with tempfile.TemporaryDirectory() as folder:
            payload, output = Path(folder) / "event", Path(folder) / "outputs"
            payload.write_text(json.dumps({"before": "0" * 40}), encoding="utf-8")
            for event in ("schedule", "workflow_dispatch"):
                env = {"GITHUB_EVENT_NAME": event, "GITHUB_EVENT_PATH": str(payload),
                       "GITHUB_OUTPUT": str(output), "GITHUB_SHA": sha}
                with patch.dict(os.environ, env):
                    self.assertRaises(ValueError, ci.event_plan)

            base_env = {
                "GITHUB_REPOSITORY": ci.REPO,
                "GITHUB_EVENT_NAME": "schedule",
                "GITHUB_REF": "refs/heads/main",
                "GITHUB_SHA": sha,
                "GITHUB_OUTPUT": str(output),
                "GITHUB_EVENT_PATH": str(payload),
            }
            for overrides in (
                {"GITHUB_EVENT_NAME": "workflow_dispatch"},
                {"GITHUB_EVENT_NAME": "push"},
                {"GITHUB_EVENT_NAME": "pull_request"},
                {"GITHUB_REF": "refs/heads/chore/daily-macos-ci"},
                {"GITHUB_REPOSITORY": "other/sightparcel"},
                {"GITHUB_SHA": "b" * 40},
            ):
                with patch.dict(os.environ, {**base_env, **overrides}), \
                        patch.object(ci, "revision", return_value=sha):
                    self.assertRaises(ValueError, ci.macos_plan)

            ev_env = {
                "GITHUB_REPOSITORY": ci.REPO,
                "GITHUB_EVENT_NAME": "workflow_dispatch",
                "GITHUB_REF": "refs/heads/main",
                "CANDIDATE_SHA": sha,
            }
            for overrides in (
                {"GITHUB_EVENT_NAME": "schedule"},
                {"GITHUB_EVENT_NAME": "push"},
                {"GITHUB_EVENT_NAME": "pull_request"},
                {"GITHUB_REF": "refs/heads/chore/daily-macos-ci"},
                {"GITHUB_REPOSITORY": "other/sightparcel"},
                {"CANDIDATE_SHA": "not-a-sha"},
            ):
                with patch.dict(os.environ, {**ev_env, **overrides}), \
                        patch.object(ci, "git", return_value=(sha + "\n").encode()):
                    self.assertRaises(ValueError, ci.mac_evidence)

            cand_dir = Path(folder) / "candidate"
            cand_dir.mkdir()
            old_cwd = Path.cwd()
            try:
                os.chdir(folder)
                with patch.dict(os.environ, ev_env), \
                        patch.object(ci, "git", return_value=(sha + "\n").encode()) as git_mock, \
                        patch.object(ci, "git_files", return_value=ART | MAC) as files_mock, \
                        patch.object(ci, "tree_features", return_value=set()), \
                        patch.object(ci, "mac_job_evidence",
                                     return_value={job: (10, "schedule") for job in ci.MAC_PLATFORMS}), \
                        redirect_stdout(StringIO()):
                    ci.mac_evidence()
                    self.assertEqual(git_mock.call_args.kwargs["root"], Path("candidate"))
                    files_mock.assert_called_once_with(Path("candidate"))
                with patch.dict(os.environ, ev_env), \
                        patch.object(ci, "git", return_value=("b" * 40 + "\n").encode()):
                    self.assertRaises(ValueError, ci.mac_evidence)
            finally:
                os.chdir(old_cwd)

    def test_manual_macos_requires_explicit_exact_candidate(self):
        sha = "a" * 40
        with tempfile.TemporaryDirectory() as folder:
            payload, output = Path(folder) / "event", Path(folder) / "output"
            env = {"GITHUB_REPOSITORY": ci.REPO, "GITHUB_EVENT_NAME": "workflow_dispatch",
                   "GITHUB_REF": "refs/heads/main", "GITHUB_SHA": sha,
                   "GITHUB_EVENT_PATH": str(payload), "GITHUB_OUTPUT": str(output)}
            with patch.dict(os.environ, env), patch.object(ci, "revision", return_value=sha), \
                    patch.object(ci, "git_files", return_value=ALL) as files, \
                    patch.object(ci, "tree_features", return_value=set()), \
                    patch.object(ci, "mac_job_evidence", return_value={}) as evidence, \
                    redirect_stdout(StringIO()) as log:
                for bad in ({}, {"inputs": None}, {"inputs": []}, {"inputs": {}},
                            {"inputs": {"candidate": ""}}, {"inputs": {"candidate": sha[:12]}},
                            {"inputs": {"candidate": "b" * 40}}, {"inputs": {"candidate": sha.upper()}},
                            {"inputs": {"candidate": 123}}, []):
                    payload.write_text(json.dumps(bad), encoding="utf-8")
                    self.assertRaises(ValueError, ci.macos_plan)
                files.assert_not_called()
                evidence.assert_not_called()
                payload.write_text(json.dumps({"inputs": {"candidate": sha}}), encoding="utf-8")
                with patch.dict(os.environ, GITHUB_REF="refs/heads/topic"):
                    self.assertRaises(ValueError, ci.macos_plan)
                ci.macos_plan()
                evidence.assert_called_once_with(sha)
                self.assertTrue(all(f"{job}=true" in output.read_text() for job in ci.MAC_PLATFORMS))
                self.assertIn(f"event=workflow_dispatch ref=refs/heads/main tested={sha}", log.getvalue())

    def test_macos_retry_and_reuse_both_events(self):
        sha = "c" * 40
        with tempfile.TemporaryDirectory() as folder:
            def run_macos_plan(runs, jobs_by_run, files=ALL, features=(), current_run="999"):
                out = Path(folder) / f"out-{current_run}.txt"
                if out.exists():
                    out.unlink()
                env = {
                    "GITHUB_REPOSITORY": ci.REPO,
                    "GITHUB_EVENT_NAME": "schedule",
                    "GITHUB_REF": "refs/heads/main",
                    "GITHUB_SHA": sha,
                    "GITHUB_RUN_ID": current_run,
                    "GITHUB_OUTPUT": str(out),
                }

                def fake_api(endpoint, key):
                    if key == "workflow_runs":
                        return runs
                    run_id = int(endpoint.split("/")[2])
                    return jobs_in_run(run_id, jobs_by_run[run_id])

                with patch.dict(os.environ, env), \
                        patch.object(ci, "revision", return_value=sha), \
                        patch.object(ci, "git_files", return_value=files), \
                        patch.object(ci, "tree_features", return_value=set(features)), \
                        patch.object(ci, "api_items", side_effect=fake_api), \
                        redirect_stdout(StringIO()):
                    ci.macos_plan()
                return dict(line.split("=", 1) for line in out.read_text(encoding="utf-8").splitlines())

            # Day 1: only current in-progress run exists -> queue all 3 Mac jobs and preserve features
            day1 = run_macos_plan(
                [make_run(101, sha, status="in_progress")],
                {},
                features=("ocr",),
                current_run="101",
            )
            self.assertEqual(day1, {
                "fs_macos": "true",
                "mac_x64": "true",
                "mac_arm64": "true",
                "mac_ocr": "true",
                "mac_recording": "false",
            })

            # Day 2 (same SHA): Run 101 passed fs_macos + mac_x64, cancelled mac_arm64 -> retry only mac_arm64
            run1 = make_run(101, sha, created_at="2026-12-31T03:17:00Z")
            jobs1 = [
                make_plan_job(sha),
                make_mac_job("fs_macos", sha),
                make_mac_job("mac_x64", sha),
                make_mac_job("mac_arm64", sha, conclusion="cancelled", step_conclusion="cancelled"),
            ]
            day2 = run_macos_plan([run1], {101: jobs1}, current_run="102")
            self.assertEqual(day2, {
                "fs_macos": "false",
                "mac_x64": "false",
                "mac_arm64": "true",
                "mac_ocr": "false",
                "mac_recording": "false",
            })

            ev_env = {
                "GITHUB_REPOSITORY": ci.REPO,
                "GITHUB_EVENT_NAME": "workflow_dispatch",
                "GITHUB_REF": "refs/heads/main",
                "CANDIDATE_SHA": sha,
            }
            with patch.dict(os.environ, ev_env), \
                    patch.object(ci, "git", return_value=(sha + "\n").encode()), \
                    patch.object(ci, "git_files", return_value=ALL), \
                    patch.object(ci, "tree_features", return_value=set()), \
                    patch.object(ci, "api_items", side_effect=lambda ep, k: [run1] if k == "workflow_runs" else jobs_in_run(101, jobs1)):
                self.assertRaises(ValueError, ci.mac_evidence)

            # Manual retry (same SHA): Run 102 skipped fs_macos & mac_x64 and passed mac_arm64.
            run2 = make_run(102, sha, event="workflow_dispatch", created_at="2027-01-01T03:17:00Z")
            jobs2 = [
                make_plan_job(sha),
                make_skipped_job("fs_macos", sha),
                make_skipped_job("mac_x64", sha),
                make_mac_job("mac_arm64", sha),
            ]
            day3 = run_macos_plan([run2, run1], {101: jobs1, 102: jobs2}, current_run="103")
            self.assertEqual(day3, {
                "fs_macos": "false",
                "mac_x64": "false",
                "mac_arm64": "false",
                "mac_ocr": "false",
                "mac_recording": "false",
            })
            with patch.dict(os.environ, ev_env), \
                    patch.object(ci, "git", return_value=(sha + "\n").encode()), \
                    patch.object(ci, "git_files", return_value=ALL), \
                    patch.object(ci, "tree_features", return_value=set()), \
                    patch.object(ci, "api_items", side_effect=lambda ep, k: (
                        [run2, run1] if k == "workflow_runs" else jobs_in_run(
                            int(ep.split("/")[2]), {101: jobs1, 102: jobs2}[int(ep.split("/")[2])])
                    )), \
                    redirect_stdout(StringIO()) as log:
                ci.mac_evidence()
                self.assertIn("fs_macos=schedule run 101", log.getvalue())
                self.assertIn("mac_arm64=workflow_dispatch run 102", log.getvalue())

            # A newer real failure invalidates an earlier pass
            run3 = make_run(103, sha, created_at="2027-01-02T03:17:00Z")
            jobs3 = [
                make_plan_job(sha),
                make_skipped_job("fs_macos", sha),
                make_mac_job("mac_x64", sha, conclusion="failure", step_conclusion="failure"),
                make_skipped_job("mac_arm64", sha),
            ]
            day4 = run_macos_plan([run3, run2, run1], {101: jobs1, 102: jobs2, 103: jobs3}, current_run="104")
            self.assertEqual(day4["mac_x64"], "true")
            self.assertEqual(day4["fs_macos"], "false")
            self.assertEqual(day4["mac_arm64"], "false")

    def test_macos_evidence_isolation(self):
        sha = "d" * 40
        other = "e" * 40
        good_jobs = [
            make_plan_job(sha),
            make_mac_job("fs_macos", sha),
            make_mac_job("mac_x64", sha),
            make_mac_job("mac_arm64", sha),
        ]
        bad_runs = [
            make_run(1, sha, path=".github/workflows/ci.yml"),
            make_run(2, sha, event="push"),
            make_run(3, sha, event="pull_request"),
            make_run(4, sha, event="workflow_run"),
            make_run(5, sha, branch="chore/daily-macos-ci"),
            make_run(6, sha, repo="fork/sightparcel"),
            make_run(7, other),
            make_run(8, sha, status="in_progress"),
            make_run(9, sha, event="workflow_dispatch", branch="topic"),
            make_run(10, other, event="workflow_dispatch"),
            make_run(11, sha, event="workflow_dispatch", repo="fork/sightparcel"),
            make_run(12, sha, event="workflow_dispatch", status="in_progress"),
            make_run(13, sha, event="workflow_dispatch", path=".github/workflows/release-check.yml"),
            make_run(0, sha, event="workflow_dispatch"),
        ]
        with patch.object(ci, "api_items", side_effect=lambda ep, k: bad_runs if k == "workflow_runs" else
                          jobs_in_run(int(ep.split("/")[2]), good_jobs)) as api:
            self.assertEqual(ci.mac_job_evidence(sha), {})
            api.assert_called_once_with(f"actions/runs?branch=main&head_sha={sha}&per_page=100", "workflow_runs")

        for event in ci.MAC_EVENTS:
            with patch.object(ci, "api_items", side_effect=lambda ep, k, ev=event:
                              [make_run(50, sha, event=ev)] if k == "workflow_runs" else jobs_in_run(50, good_jobs)):
                self.assertEqual(ci.mac_job_evidence(sha), {job: (50, event) for job in ci.MAC_PLATFORMS})
                with patch.dict(os.environ, GITHUB_RUN_ID="50"):
                    self.assertEqual(ci.mac_job_evidence(sha), {})

        bad_job_sets = [
            [make_plan_job(sha, conclusion="failure"), make_mac_job("mac_x64", sha)],
            [make_plan_job(other), make_mac_job("mac_x64", sha)],
            [{**make_plan_job(sha), "run_id": 49}, make_mac_job("mac_x64", sha)],
            [make_plan_job(sha), {**make_mac_job("mac_x64", sha), "run_id": 49}],
            [make_plan_job(sha), make_skipped_job("mac_x64", sha)],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, conclusion="skipped")],
            [make_plan_job(sha), make_mac_job("mac_x64", other)],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, runner="")],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, runner=None)],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, labels=["macos-15"])],
            [make_plan_job(sha), make_mac_job("mac_arm64", sha, labels=["macos-15-intel"])],
            [make_plan_job(sha), make_mac_job("fs_macos", sha, labels=["ubuntu-24.04"])],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, step_conclusion="skipped")],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, step_name="Other step")],
            [make_plan_job(sha), make_mac_job("mac_x64", sha, name="mac_x64")],
        ]
        for event in ci.MAC_EVENTS:
            run_ok = [make_run(50, sha, event=event)]
            for bad_jobs in bad_job_sets:
                with patch.object(ci, "api_items",
                                  side_effect=lambda ep, k, bj=bad_jobs: run_ok if k == "workflow_runs" else jobs_in_run(50, bj)):
                    self.assertEqual(ci.mac_job_evidence(sha), {})

        for raw in ("[]", "{}", '[{"total_count": 2, "jobs": [{}]}]',
                    '[{"total_count": true, "jobs": [{}]}]', '[{"total_count": 1, "jobs": ["bad"]}]'):
            with patch("subprocess.check_output", return_value=raw.encode()):
                self.assertRaises(ValueError, ci.api_items, "actions/runs/1/jobs", "jobs")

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
