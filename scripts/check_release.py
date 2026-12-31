"""Validate SightParcel developer preview candidate metadata, docs, screenshots and verdicts.

Pure Python 3.11+ standard library only. Invoked with no arguments by
`scripts/ci_plan.py candidate` inside `.github/workflows/release-check.yml`.
Always prints a JSON report to stdout; exits 0 only on a verified GO verdict.
"""

import argparse
from collections.abc import Mapping
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import tomllib
import zlib

SHA_RE = re.compile(r"^[0-9a-f]{40}$")
PLACEHOLDER_RE = re.compile(r"(?im)^\s*(?:TODO|TBD|PLACEHOLDER)\s*$")
UNAPPROVED_FEATURES = frozenset({"ocr", "recording", "scroll", "zip", "mcp"})
ALLOWED_PNG_CHUNKS = frozenset({b"IHDR", b"sRGB", b"IDAT", b"IEND"})
MAX_SCREENSHOT_BYTES = 4 * 1024 * 1024

EXPECTED_MEMBERS = {
    "crates/capture-core": "sightparcel-core",
    "crates/capture-artifact": "sightparcel-artifact",
    "crates/capture-cli": "sightparcel-cli",
    "crates/capture-ffi": "sightparcel-ffi",
}
EXPECTED_DEFAULT_MEMBERS = {
    "crates/capture-core",
    "crates/capture-artifact",
    "crates/capture-cli",
}
REQUIRED_BASELINE_FILES = (
    "Cargo.toml",
    "Cargo.lock",
    "LICENSE",
    "NOTICE.md",
    "THIRD_PARTY.md",
    "deny.toml",
    "rust-toolchain.toml",
    "scripts/build_macos.sh",
    "scripts/check_schema.py",
    "scripts/requirements-schema.txt",
    "docs/protocol/schema/capture-artifact-0.1.json",
    "docs/protocol/examples/read_artifact.py",
)
REQUIRED_R01_DOCS = (
    "README.md",
    "docs/README.zh-CN.md",
    "CHANGELOG.md",
    "NOTICE.md",
    "THIRD_PARTY.md",
    "docs/platform-support.md",
    "docs/roadmap.md",
    "docs/decisions/0011-preview-gates.md",
    "docs/development/acceptance.md",
    "docs/development/benchmark.md",
    "docs/development/user-flow.md",
    "docs/development/interoperability.md",
    "docs/protocol/capture-artifact.md",
    "docs/screenshots/README.md",
    "docs/release/preview-report.md",
)
REQUIRED_REPORT_HEADINGS = (
    "## Scope and authorization",
    "## Machine-readable candidate verdict",
    "## Target verdicts",
    "## Prerequisite and test matrix",
    "## Binary size and resource envelope",
    "## User flow and independent consumer",
    "## Timing status and accepted limitations",
    "## Licenses, notices and third-party ledger",
    "## P3 and R03 gate requirements",
)
EXPECTED_TARGETS = (
    "headless_rust_and_cli_source",
    "macos_x86_64_source",
    "macos_aarch64_source_gui",
    "windows_x86_64_source",
    "linux_source",
    "macos_x86_64_binary",
    "macos_aarch64_binary",
    "windows_x86_64_binary",
)
REQUIRED_MACOS_SCREENSHOTS = (
    "docs/screenshots/macos-capture.png",
    "docs/screenshots/macos-pin.png",
)


def unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError("duplicate JSON key")
    return obj


def git_head(root: Path) -> str:
    output = subprocess.check_output(
        ["git", "-C", str(root), "rev-parse", "--verify", "--end-of-options", "HEAD^{commit}"],
        stderr=subprocess.PIPE,
        text=True,
    ).strip()
    if not SHA_RE.fullmatch(output):
        raise ValueError("unexpected git HEAD format")
    return output


def read_nonempty_text(path: Path, rel: str, errors: list[str]) -> str:
    if path.is_symlink():
        errors.append(f"symlink not allowed: {rel}")
        return ""
    if not path.is_file():
        errors.append(f"missing required file: {rel}")
        return ""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        errors.append(f"unreadable UTF-8 file {rel}: {exc}")
        return ""
    if not text.strip():
        errors.append(f"empty required file: {rel}")
        return ""
    return text


def inspect_png(path: Path, rel: str, errors: list[str]) -> dict | None:
    if path.is_symlink():
        errors.append(f"screenshot must not be a symlink: {rel}")
        return None
    if not path.is_file():
        errors.append(f"missing required screenshot: {rel}")
        return None
    data = path.read_bytes()
    if not data or len(data) > MAX_SCREENSHOT_BYTES:
        errors.append(f"invalid screenshot byte size ({len(data)}): {rel}")
        return None
    if not data.startswith(b"\x89PNG\r\n\x1a\n"):
        errors.append(f"invalid PNG signature: {rel}")
        return None
    pos = 8
    tags: list[bytes] = []
    width = height = 0
    idat_bytes = 0
    while pos < len(data):
        if pos + 12 > len(data):
            errors.append(f"truncated PNG chunk header: {rel}")
            return None
        length, tag = struct.unpack_from(">I4s", data, pos)
        stop = pos + 8 + length
        if stop + 4 > len(data):
            errors.append(f"truncated PNG chunk payload: {rel}")
            return None
        crc = int.from_bytes(data[stop : stop + 4], "big")
        if (zlib.crc32(data[pos + 4 : stop]) & 0xFFFFFFFF) != crc:
            errors.append(f"PNG CRC mismatch in {tag!r}: {rel}")
            return None
        if tag not in ALLOWED_PNG_CHUNKS:
            errors.append(f"disallowed PNG chunk {tag.decode('ascii', 'replace')}: {rel}")
            return None
        payload = data[pos + 8 : stop]
        if tag == b"IHDR":
            if length != 13:
                errors.append(f"invalid IHDR length: {rel}")
                return None
            width, height, depth, color_type, comp, filt, interlace = struct.unpack(">IIBBBBB", payload)
            if (
                width < 320
                or height < 200
                or depth != 8
                or color_type not in (2, 6)
                or (comp, filt, interlace) != (0, 0, 0)
            ):
                errors.append(f"unsupported PNG IHDR parameters ({width}x{height}): {rel}")
                return None
        elif tag == b"sRGB":
            if payload != b"\x00":
                errors.append(f"unexpected sRGB rendering intent: {rel}")
                return None
        elif tag == b"IDAT":
            if length == 0:
                errors.append(f"empty IDAT chunk: {rel}")
                return None
            idat_bytes += length
        elif tag == b"IEND":
            if length != 0 or stop + 4 != len(data):
                errors.append(f"malformed IEND chunk or trailing bytes: {rel}")
                return None
        tags.append(tag)
        pos = stop + 4
    if len(tags) < 4 or tags[:2] != [b"IHDR", b"sRGB"] or tags[-1] != b"IEND" or idat_bytes == 0:
        errors.append(f"invalid PNG chunk order: {rel}")
        return None
    if any(t != b"IDAT" for t in tags[2:-1]):
        errors.append(f"unexpected non-IDAT chunk between sRGB and IEND: {rel}")
        return None
    return {
        "width": width,
        "height": height,
        "bytes": len(data),
        "sha256": sha256(data).hexdigest(),
    }


def parse_platform_matrix(text: str, errors: list[str]) -> dict[str, dict[str, str]]:
    rows: dict[str, dict[str, str]] = {}
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped.startswith("|") or not stripped.endswith("|"):
            continue
        cells = [cell.strip() for cell in stripped.strip("|").split("|")]
        if len(cells) != 5 or cells[0] in ("Target", "---"):
            continue
        if all(set(c) <= {"-", ":", " "} for c in cells):
            continue
        rows[cells[0]] = {
            "intended": cells[1],
            "build": cells[2],
            "device": cells[3],
            "next_gate": cells[4],
        }
    for required in ("macOS Intel", "macOS Apple Silicon", "Windows 11 x64", "Linux"):
        if required not in rows:
            errors.append(f"missing target row in docs/platform-support.md: {required}")
    return rows


def extract_report_json(text: str, errors: list[str]) -> dict | None:
    heading = "## Machine-readable candidate verdict"
    idx = text.find(heading)
    if idx < 0:
        errors.append(f"missing section {heading!r} in docs/release/preview-report.md")
        return None
    tail = text[idx + len(heading) :]
    next_heading = re.search(r"(?m)^## ", tail)
    section = tail[: next_heading.start()] if next_heading else tail
    blocks = re.findall(r"```json\s*\n(.*?)\n```", section, flags=re.DOTALL)
    if len(blocks) != 1:
        errors.append("preview-report.md must contain exactly one fenced json verdict block")
        return None
    try:
        parsed = json.loads(blocks[0], object_pairs_hook=unique_object)
    except (json.JSONDecodeError, ValueError) as exc:
        errors.append(f"invalid JSON in preview-report.md verdict block: {exc}")
        return None
    if not isinstance(parsed, dict):
        errors.append("preview-report.md verdict block must be a JSON object")
        return None
    return parsed


def check_workspace(root: Path, errors: list[str]) -> tuple[str, list[str]]:
    version = ""
    found_features: list[str] = []
    cargo_path = root / "Cargo.toml"
    if not cargo_path.is_file():
        errors.append("missing Cargo.toml")
        return version, found_features
    try:
        root_toml = tomllib.loads(cargo_path.read_text(encoding="utf-8"))
    except (OSError, tomllib.TOMLDecodeError) as exc:
        errors.append(f"invalid Cargo.toml: {exc}")
        return version, found_features

    ws = root_toml.get("workspace")
    if not isinstance(ws, dict):
        errors.append("Cargo.toml missing [workspace] table")
        return version, found_features

    if ws.get("resolver") != "2":
        errors.append("workspace.resolver must be '2'")
    ws_pkg = ws.get("package", {})
    version = str(ws_pkg.get("version", "")) if isinstance(ws_pkg, dict) else ""
    if version != "0.1.0-dev":
        errors.append(f"R01 workspace version must remain '0.1.0-dev', found {version!r}")
    if not isinstance(ws_pkg, dict) or ws_pkg.get("publish") is not False:
        errors.append("workspace.package.publish must be false")

    members = ws.get("members")
    defaults = ws.get("default-members")
    if not isinstance(members, list) or set(members) != set(EXPECTED_MEMBERS):
        errors.append(f"unexpected workspace.members: {members!r}")
    if not isinstance(defaults, list) or set(defaults) != EXPECTED_DEFAULT_MEMBERS:
        errors.append(f"unexpected workspace.default-members: {defaults!r}")

    for folder, expected_name in EXPECTED_MEMBERS.items():
        manifest_path = root / folder / "Cargo.toml"
        if not manifest_path.is_file():
            errors.append(f"missing member manifest: {folder}/Cargo.toml")
            continue
        try:
            data = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, tomllib.TOMLDecodeError) as exc:
            errors.append(f"invalid manifest {folder}/Cargo.toml: {exc}")
            continue
        pkg = data.get("package", {})
        if not isinstance(pkg, dict):
            errors.append(f"missing [package] in {folder}/Cargo.toml")
            continue
        if pkg.get("name") != expected_name:
            errors.append(f"unexpected package name in {folder}/Cargo.toml: {pkg.get('name')!r}")
        if pkg.get("version") != {"workspace": True}:
            errors.append(f"{folder}/Cargo.toml must inherit version.workspace = true")
        if pkg.get("publish") not in (False, {"workspace": True}):
            errors.append(f"{folder}/Cargo.toml must keep publish = false or publish.workspace = true")
        features = data.get("features", {})
        if isinstance(features, dict):
            for feat in sorted(features):
                if feat.lower() in UNAPPROVED_FEATURES:
                    errors.append(f"unapproved feature {feat!r} declared in {folder}/Cargo.toml")
                    found_features.append(f"{folder}:{feat}")
            if folder == "crates/capture-artifact":
                if features.get("default") != ["directory"] or features.get("directory") != ["dep:sha2"]:
                    errors.append("unexpected feature table in crates/capture-artifact/Cargo.toml")

    for rel in REQUIRED_BASELINE_FILES:
        read_nonempty_text(root / rel, rel, errors)

    return version, found_features


def check_schema(root: Path, errors: list[str]) -> tuple[str, bool]:
    schema_dir = root / "docs/protocol/schema"
    schema_path = schema_dir / "capture-artifact-0.1.json"
    protocol_version = ""
    frozen = False
    if schema_dir.is_dir():
        for entry in sorted(schema_dir.glob("*.json")):
            if entry.name != "capture-artifact-0.1.json":
                errors.append(f"unexpected schema file before R03 freeze: docs/protocol/schema/{entry.name}")
                if "1.0" in entry.name:
                    frozen = True
    text = read_nonempty_text(schema_path, "docs/protocol/schema/capture-artifact-0.1.json", errors)
    if text:
        try:
            doc = json.loads(text, object_pairs_hook=unique_object)
        except (json.JSONDecodeError, ValueError) as exc:
            errors.append(f"invalid schema JSON: {exc}")
            return protocol_version, frozen
        props = doc.get("properties", {}) if isinstance(doc, dict) else {}
        fmt = props.get("format", {}).get("const") if isinstance(props, dict) else None
        ver = props.get("format_version", {}).get("const") if isinstance(props, dict) else None
        if fmt != "capture-artifact":
            errors.append(f"unexpected schema format const: {fmt!r}")
        if ver != "0.1":
            errors.append(f"unexpected schema format_version const: {ver!r}")
        else:
            protocol_version = "0.1"
    return protocol_version, frozen


def evaluate(root: Path = Path("."), env: Mapping[str, str] | None = None) -> dict:
    root = Path(root).resolve()
    env_map = os.environ if env is None else env
    errors: list[str] = []

    candidate = ""
    try:
        candidate = git_head(root)
    except (OSError, subprocess.CalledProcessError, ValueError) as exc:
        errors.append(f"failed to resolve git HEAD: {exc}")

    if "CANDIDATE_SHA" in env_map:
        requested = env_map["CANDIDATE_SHA"]
        if not SHA_RE.fullmatch(requested):
            errors.append(f"invalid CANDIDATE_SHA format: {requested!r}")
        elif candidate and requested != candidate:
            errors.append(f"CANDIDATE_SHA ({requested}) does not match HEAD ({candidate})")

    version, _ = check_workspace(root, errors)
    protocol_version, schema_has_1_0 = check_schema(root, errors)

    docs_text: dict[str, str] = {}
    for rel in REQUIRED_R01_DOCS:
        content = read_nonempty_text(root / rel, rel, errors)
        if content:
            docs_text[rel] = content
            if PLACEHOLDER_RE.search(content):
                errors.append(f"unfilled placeholder line in {rel}")

    readme_en = docs_text.get("README.md", "")
    for token in (
        "docs/README.zh-CN.md",
        "docs/platform-support.md",
        "docs/release/preview-report.md",
        "docs/screenshots/macos-capture.png",
        "docs/screenshots/macos-pin.png",
        "0.1.0-dev",
    ):
        if readme_en and token not in readme_en:
            errors.append(f"README.md missing required link or marker: {token}")

    readme_zh = docs_text.get("docs/README.zh-CN.md", "")
    for token in (
        "../README.md",
        "platform-support.md",
        "release/preview-report.md",
        "screenshots/macos-capture.png",
        "screenshots/macos-pin.png",
        "0.1.0-dev",
    ):
        if readme_zh and token not in readme_zh:
            errors.append(f"docs/README.zh-CN.md missing required link or marker: {token}")

    matrix = parse_platform_matrix(docs_text.get("docs/platform-support.md", ""), errors)
    win_unverified = (
        not (root / "hosts/windows/Cargo.toml").is_file()
        or "unverified" in matrix.get("Windows 11 x64", {}).get("device", "").lower()
    )
    linux_unverified = (
        not (root / "hosts/linux/Cargo.toml").is_file()
        or "unverified" in matrix.get("Linux", {}).get("device", "").lower()
    )
    arm_gui_unverified = "unverified" in matrix.get("macOS Apple Silicon", {}).get("device", "").lower()
    intel_verified = (
        (root / "hosts/macos").is_dir()
        and (root / "crates/capture-ffi/Cargo.toml").is_file()
        and "unverified" not in matrix.get("macOS Intel", {}).get("device", "").lower()
        and bool(matrix.get("macOS Intel", {}).get("device"))
    )

    screenshots: dict[str, dict] = {}
    shots_dir = root / "docs/screenshots"
    if not shots_dir.is_dir():
        errors.append("missing docs/screenshots directory")
    else:
        for png in sorted(shots_dir.glob("*.png")):
            rel = png.relative_to(root).as_posix()
            name = png.name.lower()
            if win_unverified and name.startswith("windows"):
                errors.append(f"unverified Windows screenshot must not be present: {rel}")
            if linux_unverified and name.startswith("linux"):
                errors.append(f"unverified Linux screenshot must not be present: {rel}")
            info = inspect_png(png, rel, errors)
            if info is not None:
                screenshots[rel] = info
    for req_shot in REQUIRED_MACOS_SCREENSHOTS:
        if req_shot not in screenshots:
            if not any(req_shot in e for e in errors):
                errors.append(f"missing required screenshot: {req_shot}")

    report_text = docs_text.get("docs/release/preview-report.md", "")
    for heading in REQUIRED_REPORT_HEADINGS:
        if report_text and heading not in report_text:
            errors.append(f"docs/release/preview-report.md missing heading: {heading}")

    verdict = extract_report_json(report_text, errors) if report_text else None
    scope = ""
    full_platform_status = "NO-GO"
    binary_release_status = "NO-GO"
    protocol_frozen = schema_has_1_0
    targets: dict[str, str] = {}

    if verdict is not None:
        if verdict.get("report_schema") != "sightparcel-preview-report-v1":
            errors.append(f"unexpected report_schema: {verdict.get('report_schema')!r}")
        scope = str(verdict.get("approved_scope", ""))
        if scope != "macos-intel-source-preview":
            errors.append(f"unsupported approved_scope for R01: {scope!r}")
        if verdict.get("workspace_version") != "0.1.0-dev":
            errors.append(f"report workspace_version mismatch: {verdict.get('workspace_version')!r}")
        if verdict.get("artifact_format_version") != "0.1":
            errors.append(
                f"report artifact_format_version mismatch: {verdict.get('artifact_format_version')!r}"
            )
        if verdict.get("artifact_format_frozen") is not False:
            errors.append("CaptureArtifact 0.1 must not be marked frozen in R01")
            protocol_frozen = True

        bundled = verdict.get("bundled_optional_features")
        if bundled != []:
            errors.append(f"unapproved optional features claimed in R01: {bundled!r}")

        full_platform_status = str(verdict.get("full_platform_verdict", ""))
        binary_release_status = str(verdict.get("binary_distribution_verdict", ""))
        if (win_unverified or linux_unverified or arm_gui_unverified) and full_platform_status != "NO-GO":
            errors.append("full_platform_verdict must be NO-GO while any platform remains unverified")
        if binary_release_status != "NO-GO":
            errors.append("binary_distribution_verdict must be NO-GO in R01 source preview")

        raw_targets = verdict.get("targets")
        if not isinstance(raw_targets, dict) or set(raw_targets) != set(EXPECTED_TARGETS):
            errors.append(f"report targets must contain exact keys {list(EXPECTED_TARGETS)}")
        else:
            targets = {k: str(v) for k, v in raw_targets.items()}
            for key, val in targets.items():
                if val not in ("GO", "NO-GO"):
                    errors.append(f"invalid verdict {val!r} for target {key}")
            if targets.get("headless_rust_and_cli_source") != "GO":
                errors.append("headless_rust_and_cli_source must be GO for approved source preview")
            if targets.get("macos_x86_64_source") != "GO" or not intel_verified:
                errors.append("macos_x86_64_source requires verified macOS Intel evidence and GO verdict")
            if arm_gui_unverified and targets.get("macos_aarch64_source_gui") != "NO-GO":
                errors.append("macos_aarch64_source_gui must be NO-GO while Apple Silicon GUI is unverified")
            if win_unverified and targets.get("windows_x86_64_source") != "NO-GO":
                errors.append("windows_x86_64_source must be NO-GO while Windows host is unverified")
            if linux_unverified and targets.get("linux_source") != "NO-GO":
                errors.append("linux_source must be NO-GO while Linux host is unverified")
            for bin_key in ("macos_x86_64_binary", "macos_aarch64_binary", "windows_x86_64_binary"):
                if targets.get(bin_key) != "NO-GO":
                    errors.append(f"{bin_key} must be NO-GO in R01 source preview")

    status = "GO" if not errors else "NO-GO"
    return {
        "candidate": candidate,
        "status": status,
        "scope": scope,
        "version": version,
        "protocol_version": protocol_version,
        "protocol_frozen": protocol_frozen,
        "full_platform_status": full_platform_status,
        "binary_release_status": binary_release_status,
        "targets": targets,
        "screenshots": screenshots,
        "errors": errors,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, default=Path("."), help="repository root (default: .)")
    args = parser.parse_args(argv)
    report = evaluate(args.root)
    print(json.dumps(report, indent=2, sort_keys=True))
    return 0 if report["status"] == "GO" else 1


if __name__ == "__main__":
    raise SystemExit(main())
