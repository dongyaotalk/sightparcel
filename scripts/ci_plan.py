"""Base-owned job selection, merge gate and local/CI checks (Python 3.11+)."""

import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tomllib

from check_scope import changes, git, literal, paths, require, revision

REPO = "dongyaotalk/sightparcel"
MAC_WORKFLOW = ".github/workflows/macos-compat.yml"
MAC_STEP = "Native file tests or host build"
MAC_EVENTS = ("schedule", "workflow_dispatch")
PLATFORMS = ("fs_windows", "fs_macos", "win", "mac_x64", "mac_arm64", "linux")
MAC_RUNNERS = {
    "fs_macos": "macos-15",
    "mac_x64": "macos-15-intel",
    "mac_arm64": "macos-15",
}
MAC_PLATFORMS = tuple(MAC_RUNNERS)
SCHEMA = "docs/protocol/schema/"
REQUIREMENTS = "scripts/requirements-schema.txt"
VALIDATOR = "scripts/check_schema.py"
MAC_BUILD = "scripts/build_macos.sh"
RELEASE = "scripts/check_release.py"
HOOK_TESTS = {
    VALIDATOR: "scripts/tests/test_schema.py",
    RELEASE: "scripts/tests/test_check_release.py",
    "scripts/bench_capture.py": "scripts/tests/test_bench_capture.py",
}
HEADLESS = {"crates/capture-core": "sightparcel-core",
            "crates/capture-artifact": "sightparcel-artifact",
            "crates/capture-cli": "sightparcel-cli"}
PACKAGES = {**HEADLESS, "crates/capture-ffi": "sightparcel-ffi",
            "hosts/windows": "sightparcel-win", "hosts/linux": "sightparcel-linux"}


def present(files, prefix):
    return any(path.startswith(prefix) for path in files)


def hooks(files, changed):
    schema = any(p.startswith(SCHEMA) or p in (VALIDATOR, REQUIREMENTS) for p in files | changed)
    if schema:
        require({VALIDATOR, REQUIREMENTS} <= files and any(
            p.startswith(SCHEMA) and p.endswith(".json") for p in files), "incomplete schema")
    for tool, test in HOOK_TESTS.items():
        if {tool, test} & (files | changed):
            require({tool, test} <= files, f"missing tool or tests for {tool}")
    if present(files | changed, "hosts/macos/") or MAC_BUILD in changed:
        require(MAC_BUILD in files, "missing Mac build script")
    if present(files | changed, "docs/release/"):
        require(RELEASE in files, "missing release checker")
    return schema


def documentation(path):
    return (path.endswith(".md") and not path.startswith("docs/protocol/")
            and ("/" not in path or path.startswith("docs/")))


def validate_tree(files, changed=frozenset()):
    changed_set = set(changed)
    scope = files | changed_set
    for path in scope:
        literal(path)
    hooks(files, changed_set)
    for package in PACKAGES:
        if present(scope, package + "/"):
            require(package + "/Cargo.toml" in files, f"missing manifest for {package}")


def mac_flags(files, changed=frozenset(), features=()):
    scope = files | set(changed)
    flags = {}
    for name, stem in (("ocr", "ocr"), ("recording", "record")):
        flags["mac_" + name] = name in features or any(
            p.startswith(("hosts/macos/", "crates/capture-ffi/"))
            and stem in Path(p).stem.lower() for p in scope)
    return flags


def mac_scope(files, features=()):
    require(files, "missing tree")
    validate_tree(files)
    mac = present(files, "hosts/macos/") or present(files, "crates/capture-ffi/")
    return {
        "fs_macos": present(files, "crates/capture-artifact/"),
        "mac_x64": mac,
        "mac_arm64": mac,
        **mac_flags(files, features=features),
    }


def plan(changed, files, features=()):
    require(changed and files, "missing diff or tree")
    validate_tree(files, changed)
    specific = ("hosts/windows/", "hosts/macos/", "hosts/linux/", "crates/capture-ffi/")
    shared = any(not documentation(p) and not p.startswith(specific) and p != MAC_BUILD
                 for p in changed)
    artifact = present(files, "crates/capture-artifact/")
    return {
        "fs_windows_required": shared and artifact,
        "fs_macos_required": False,
        "win_required": present(files, "hosts/windows/") and (shared or present(changed, "hosts/windows/")),
        "mac_x64_required": False,
        "mac_arm64_required": False,
        "linux_required": present(files, "hosts/linux/") and (shared or present(changed, "hosts/linux/")),
        **mac_flags(files, changed, features),
    }


def gate(event, needs):
    require(event in ("pull_request", "push"), "unsupported event")
    expected = {"plan": True, "core": True, "contract": event == "pull_request"}
    require(set(needs) == set(expected) | set(PLATFORMS), "incomplete job list")
    outputs = needs["plan"]["outputs"]
    for job in PLATFORMS:
        value = outputs.get(job + "_required")
        if job in MAC_PLATFORMS:
            require(value == "false", f"unexpected hosted Mac plan for {job}")
            expected[job] = False
        else:
            require(value in ("true", "false"), f"missing plan for {job}")
            expected[job] = value == "true"
    for job, required in expected.items():
        actual = needs[job]["result"]
        print(job, actual, "required" if required else "not applicable")
        require(actual == ("success" if required else "skipped"), f"unexpected result for {job}")


def git_files(root="."):
    files = set()
    for row in git("ls-files", "--stage", "-z", root=root).decode().split("\0"):
        if row:
            mode, path = row.split("\t", 1)
            require(mode.split()[0] in ("100644", "100755"), "unexpected link or submodule")
            files.add(literal(path))
    return files


def manifest(path):
    with Path(path).open("rb") as stream:
        return tomllib.load(stream)


def tree_features(files, root="."):
    features = set()
    base = Path(root)
    for path in ("crates/capture-ffi/Cargo.toml", "hosts/macos/Cargo.toml"):
        if path in files:
            features.update(manifest(base / path).get("features", {}))
    return features


def write_outputs(result):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as stream:
        for key, value in result.items():
            line = f"{key}={str(value).lower()}"
            print(line)
            print(line, file=stream)


def event_plan():
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as stream:
        payload = json.load(stream)
    event = os.environ["GITHUB_EVENT_NAME"]
    require(event in ("push", "pull_request"), "unsupported event")
    sha = revision("HEAD")
    require(sha == os.environ["GITHUB_SHA"], "incorrect checkout")
    base = payload["before"] if event == "push" else payload["pull_request"]["base"]["sha"]
    require(re.fullmatch("[0-9a-f]{40}", base), "invalid base")
    files = git_files()
    initial = base == "0" * 40
    require(not initial or event == "push", "PR missing base")
    if initial:
        git("diff-tree", "--root", "--check", sha)
    else:
        git("diff", "--check", base, sha)
    changed = files if initial else paths(changes(base, sha))
    print(f"event={event} base={base} tested={sha}")
    result = plan(changed, files, tree_features(files))
    write_outputs(result)


def api_items(endpoint, key):
    data = json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{REPO}/{endpoint}", "--paginate", "--slurp"]))
    require(isinstance(data, list) and data
            and all(isinstance(page, dict) and isinstance(page.get(key), list)
                    and type(page.get("total_count")) is int and page["total_count"] >= 0
                    for page in data),
            f"malformed GitHub {key} pagination")
    items = [entry for page in data for entry in page[key]]
    require(all(isinstance(entry, dict) for entry in items)
            and len(items) == data[-1]["total_count"], f"partial GitHub {key} list")
    return items


def real_mac_job(job, target, sha, run_id):
    steps = job.get("steps")
    return (job.get("name") == f"{target} / verify"
            and job.get("run_id") == run_id
            and job.get("head_sha") == sha
            and job.get("status") == "completed"
            and job.get("conclusion") == "success"
            and isinstance(job.get("runner_name"), str)
            and bool(job["runner_name"].strip())
            and isinstance(job.get("labels"), list)
            and MAC_RUNNERS[target] in job["labels"]
            and isinstance(steps, list)
            and any(isinstance(step, dict)
                    and step.get("name") == MAC_STEP
                    and step.get("status") == "completed"
                    and step.get("conclusion") == "success"
                    for step in steps))


def mac_job_evidence(sha):
    require(bool(re.fullmatch("[0-9a-f]{40}", sha)), "invalid commit SHA")
    current_run = os.getenv("GITHUB_RUN_ID", "")
    runs = api_items(
        f"actions/runs?branch=main&head_sha={sha}&per_page=100",
        "workflow_runs",
    )
    eligible = []
    for run in runs:
        run_id = run.get("id")
        if not (type(run_id) is int and run_id > 0) or str(run_id) == current_run:
            continue
        if (run.get("path") != MAC_WORKFLOW
                or run.get("event") not in MAC_EVENTS
                or run.get("head_branch") != "main"
                or run.get("head_sha") != sha
                or run.get("status") != "completed"):
            continue
        if not (isinstance(run.get("head_repository"), dict)
                and run["head_repository"].get("full_name") == REPO):
            continue
        if not (isinstance(run.get("repository"), dict)
                and run["repository"].get("full_name") == REPO):
            continue
        eligible.append(run)
    eligible.sort(key=lambda r: (str(r.get("created_at", "")), r["id"]))
    passed = {}
    for run in eligible:
        jobs = api_items(f"actions/runs/{run['id']}/jobs?per_page=100", "jobs")
        plans = [j for j in jobs if j.get("name") == "plan"]
        if (len(plans) != 1
                or plans[0].get("run_id") != run["id"]
                or plans[0].get("head_sha") != sha
                or plans[0].get("status") != "completed"
                or plans[0].get("conclusion") != "success"):
            continue
        for target in MAC_PLATFORMS:
            matching = [j for j in jobs if j.get("name") in (target, f"{target} / verify")]
            if not matching:
                continue
            if (len(matching) == 1
                    and matching[0].get("name") == target
                    and matching[0].get("run_id") == run["id"]
                    and matching[0].get("head_sha") == sha
                    and matching[0].get("status") == "completed"
                    and matching[0].get("conclusion") == "skipped"):
                continue
            if len(matching) == 1 and real_mac_job(matching[0], target, sha, run["id"]):
                passed[target] = (run["id"], run["event"])
            else:
                passed.pop(target, None)
    return passed


def macos_plan():
    require(os.environ.get("GITHUB_REPOSITORY") == REPO, "unexpected repository")
    event = os.environ.get("GITHUB_EVENT_NAME")
    require(event in MAC_EVENTS and os.environ.get("GITHUB_REF") == "refs/heads/main",
            "scheduled or manual main run required")
    sha = revision("HEAD")
    require(bool(re.fullmatch("[0-9a-f]{40}", sha)) and sha == os.environ.get("GITHUB_SHA"),
            "incorrect checkout")
    if event == "workflow_dispatch":
        require(bool(os.environ.get("GITHUB_EVENT_PATH")), "missing dispatch payload")
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as stream:
            payload = json.load(stream)
        inputs = payload.get("inputs") if isinstance(payload, dict) else None
        require(isinstance(inputs, dict) and inputs.get("candidate") == sha,
                "manual candidate must be the full checkout SHA")
    files = git_files()
    scope = mac_scope(files, tree_features(files))
    passed = mac_job_evidence(sha) if any(scope[job] for job in MAC_PLATFORMS) else {}
    result = {
        **{job: scope[job] and job not in passed for job in MAC_PLATFORMS},
        "mac_ocr": scope["mac_ocr"],
        "mac_recording": scope["mac_recording"],
    }
    print(f"event={event} ref=refs/heads/main tested={sha} reused={passed}")
    write_outputs(result)


def mac_evidence():
    require(os.environ.get("GITHUB_REPOSITORY") == REPO, "unexpected repository")
    require(os.environ.get("GITHUB_EVENT_NAME") == "workflow_dispatch"
            and os.environ.get("GITHUB_REF") == "refs/heads/main",
            "candidate dispatch from main required")
    sha = os.environ.get("CANDIDATE_SHA", "")
    root = Path("candidate") if Path("candidate").is_dir() else Path(".")
    head = git("rev-parse", "--verify", "--end-of-options", "HEAD^{commit}",
               root=root).decode().strip()
    require(bool(re.fullmatch("[0-9a-f]{40}", sha)) and head == sha, "wrong candidate")
    files = git_files(root)
    scope = mac_scope(files, tree_features(files, root))
    required = {job for job in MAC_PLATFORMS if scope[job]}
    passed = mac_job_evidence(sha) if required else {}
    missing = sorted(required - set(passed))
    require(not missing, "missing Mac evidence: " + ", ".join(missing))
    print(f"Mac evidence verified at {sha}: "
          + ", ".join(f"{job}={passed[job][1]} run {passed[job][0]}" for job in sorted(required)))


def run(*args):
    print("+", *args, flush=True)
    subprocess.run(args, check=True)


def workspace():
    root = manifest("Cargo.toml")["workspace"]
    info = json.loads(subprocess.check_output(
        ["cargo", "metadata", "--locked", "--format-version", "1", "--no-deps"]))
    members = {folder for folder in PACKAGES if Path(folder).is_dir()}
    default = members.intersection(HEADLESS)
    require("crates/capture-core" in members and root["resolver"] == "2"
            and set(root["members"]) == members and set(root["default-members"]) == default,
            "unexpected workspace layout")
    packages = {Path(p["manifest_path"]).parent.relative_to(Path.cwd()).as_posix(): p
                for p in info["packages"]}
    require(set(packages) == members and set(info["workspace_default_members"])
            == {packages[p]["id"] for p in default}, "metadata mismatch")
    for folder, pkg in packages.items():
        settings = manifest(pkg["manifest_path"])["package"]
        require(settings["version"] == {"workspace": True} and pkg["publish"] == []
                and pkg["version"] == root["package"]["version"] and pkg["name"] == PACKAGES[folder],
                f"invalid package settings for {folder}")


def venv_python(windows):
    return Path(".venv-schema") / ("Scripts/python.exe" if windows else "bin/python")


def python_checks(bootstrap):
    files = git_files()
    # Include brand new hooks even before they are staged locally.
    files.update(p for p in (*HOOK_TESTS, *HOOK_TESTS.values(), REQUIREMENTS, MAC_BUILD)
                 if Path(p).is_file())
    if Path(SCHEMA).exists():
        files.add(SCHEMA + "directory")
        files.update(p.as_posix() for p in Path(SCHEMA).glob("*.json"))
    python = Path(sys.executable)
    if hooks(files, set()):
        for path in (REQUIREMENTS, VALIDATOR):
            require(Path(path).read_text(encoding="utf-8").strip(), f"empty {path}")
        require(any(Path(SCHEMA).glob("*.json")), "empty schema directory")
        python = venv_python(os.name == "nt")
        if bootstrap:
            if not python.exists():
                run(sys.executable, "-m", "venv", ".venv-schema")
            run(python, "-m", "pip", "install", "--require-hashes", "--only-binary=:all:",
                "-r", REQUIREMENTS)
        require(python.is_file(), "review the lock and opt in with --bootstrap-schema")
        run(python, VALIDATOR)
    else:
        print("Schema not present. Running standard library tests.")
    run(python, "-m", "unittest", "discover", "-s", "scripts/tests")


def check_all(bootstrap):
    version = manifest("rust-toolchain.toml")["toolchain"]["channel"]
    tool_bin = Path(subprocess.check_output(["rustup", "which", "rustc"], text=True).strip()).parent
    os.environ["PATH"] = str(tool_bin) + os.pathsep + os.environ["PATH"]
    require(subprocess.check_output(["rustc", "-V"], text=True).split()[1] == version,
            "wrong Rust toolchain")
    run("rustc", "-Vv")
    workspace()
    run("cargo", "fmt", "--all", "--", "--check")
    run("cargo", "clippy", "--locked", "--all-targets", "--", "-D", "warnings")
    run("cargo", "test", "--locked")
    python_checks(bootstrap)
    run("git", "diff", "--check")
    run("git", "diff", "--cached", "--check")


def candidate():
    sha = os.environ["CANDIDATE_SHA"]
    require(re.fullmatch("[0-9a-f]{40}", sha) and revision("HEAD") == sha, "wrong candidate")
    for path in (RELEASE, "docs/platform-support.md", "docs/release/preview-report.md"):
        require(Path(path).read_text(encoding="utf-8").strip(), f"missing {path}")
    report = json.loads(subprocess.check_output(["python3", RELEASE]))
    require(report["candidate"] == sha and report["status"] == "GO", "candidate rejected")
    print(f"Candidate verified at {sha}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("plan", "gate", "check", "candidate", "macos", "mac-evidence"))
    parser.add_argument("--bootstrap-schema", action="store_true")
    args = parser.parse_args()
    if args.mode == "plan":
        event_plan()
    elif args.mode == "gate":
        gate(os.environ["GITHUB_EVENT_NAME"], json.loads(os.environ["JOB_RESULTS"]))
    elif args.mode == "candidate":
        candidate()
    elif args.mode == "macos":
        macos_plan()
    elif args.mode == "mac-evidence":
        mac_evidence()
    else:
        check_all(args.bootstrap_schema)
