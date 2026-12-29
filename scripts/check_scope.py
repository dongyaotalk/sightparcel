"""Compare literal Issue paths with Git's NUL-delimited change records."""

import argparse
from pathlib import Path
import re
import subprocess

POLICY = {
    "AGENTS.md", "WORKFLOW.md", "LICENSE", "deny.toml", "rust-toolchain.toml",
    "scripts/ci_plan.py", "scripts/check_scope.py", "scripts/check_pr_contract.py",
    "scripts/check.sh", "scripts/check.ps1",
    "scripts/tests/test_policy.py", "scripts/tests/test_contract.py",
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def protected(path):
    return path.startswith(".github/") or path in POLICY


def literal(path):
    require(isinstance(path, str) and len(path) <= 512, "invalid file path")
    for part in path.split("/"):
        require(re.fullmatch(r"[A-Za-z0-9_.-]+", part)
                and not part.endswith(".") and ".." not in part
                and not part.startswith("-") and part.lower() != ".git"
                and part.lower() not in {"todo", "tbd", "placeholder", "path-to-file"},
                "expected an exact repository-relative file")
    require(not path.lower().startswith(("path/to/", "your/path/")), "placeholder path")
    return path


def allowlist(lines, governance=False):
    files = [literal(line) for line in lines]
    require(files and len(set(files)) == len(files), "empty or duplicate scope")
    require(len(set(p.lower() for p in files)) == len(files), "case collision")
    require(all(protected(p) == governance for p in files),
            "policy and ordinary changes require separate tasks")
    return set(files)


def git(*args, root="."):
    return subprocess.check_output(["git", "-C", str(root), *args])


def revision(ref):
    return git("rev-parse", "--verify", "--end-of-options", ref + "^{commit}").decode().strip()


def parse_diff(raw):
    fields = raw.decode("utf-8").split("\0")
    require(fields.pop() == "", "incomplete git record")
    records = []
    items = iter(fields)
    for status in items:
        require(re.fullmatch(r"[AMDT]|[RC]\d{1,3}", status), "unexpected git status")
        old = literal(next(items, None)) if status[0] in "RC" else None
        records.append((literal(next(items, None)), old))
    return records


def changes(base, head=None):
    args = ["diff", "--no-ext-diff", "--name-status", "-z", "-M", "-C",
            "--find-copies-harder", base]
    if head:
        args.append(head)
    records = parse_diff(git(*args, "--"))
    if not head:
        names = git("ls-files", "--others", "--exclude-standard", "-z")
        records += [(literal(p), None) for p in names.decode().split("\0") if p]
    return records


def paths(records):
    return {path for pair in records for path in pair if path is not None}


def check(allowed, records):
    require(records, "empty change")
    extra = paths(records) - allowed
    require(not extra, "outside task scope: " + ", ".join(sorted(extra)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, help="one approved path per line")
    parser.add_argument("--base", default="origin/main")
    parser.add_argument("--head", help="compare a commit instead of the working tree")
    parser.add_argument("--governance", action="store_true", help="local preview only")
    args = parser.parse_args()
    files = allowlist(args.files.read_text(encoding="utf-8").splitlines(), args.governance)
    require(not any(Path(p).is_dir() for p in files), "directory in scope")
    records = changes(revision(args.base), revision(args.head) if args.head else None)
    check(files, records)
    print(f"Scope OK ({len(paths(records))} paths)")


if __name__ == "__main__":
    main()
