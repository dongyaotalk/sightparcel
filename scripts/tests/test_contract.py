import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import check_pr_contract as contract
import check_scope as scope


def body(headings):
    fields = {
        "Task ID": "evidence-baseline", "Owner": "@dev", "Branch": "docs/evidence-baseline",
        "Dependencies": "B00 initial push and protection verified",
        "Allowed write files": "docs/roadmap.md", "Problem and evidence": "Missing baseline",
        "Acceptance criteria": "Reproducible fixtures", "Required checks": "P0 merge-check",
        "Out of scope": "Capture", "Evidence": "Fixture hashes", "Tests and limitations": "CI",
        "Licenses": "MIT",
    }
    return "\n\n".join(f"### {name}\n\n{fields[name]}" for name in headings)


class ContractTests(unittest.TestCase):
    def setUp(self):
        self.issue = {
            "number": 12, "state": "open", "created_at": "2026-12-01T00:00:00Z",
            "labels": [{"name": "claimed"}], "assignees": [{"login": "dev"}],
            "body": body(contract.ISSUE),
        }
        self.pr = {
            "state": "open", "user": {"login": "dev"}, "changed_files": 1,
            "created_at": "2026-12-02T00:00:00Z",
            "body": "Closes #12\n\n" + body(contract.PR),
            "base": {"ref": "main", "sha": "B", "repo": {"full_name": contract.REPO}},
            "head": {"ref": "docs/evidence-baseline", "sha": "H", "repo": {"full_name": contract.REPO}},
        }
        self.files = [{"status": "modified", "filename": "docs/roadmap.md"}]
        self.local = [("docs/roadmap.md", None)]

    def verify(self):
        return contract.contract(self.pr, self.issue, self.files, self.local, "B", "H")

    def test_bootstrap_dependency_has_no_pr(self):
        self.assertEqual(self.verify(), {"docs/roadmap.md"})
        self.issue["body"] = self.issue["body"].replace("B00", "missing")
        self.assertRaises(ValueError, self.verify)

    def test_closing_line_and_id(self):
        original = self.pr["body"]
        for replacement in ("", " Closes #12", "Closes #012", "Closes #13", "Closes #12\nFixes #34",
                            "`Closes #12`", "Closes #12 extra", "before\nCloses #12"):
            with self.subTest(replacement=replacement):
                self.pr["body"] = original.replace("Closes #12", replacement)
                self.assertRaises(ValueError, self.verify)
        self.pr["body"] = original.replace("evidence-baseline", "different", 1)
        self.assertRaises(ValueError, self.verify)

    def test_untrusted_text_is_data(self):
        self.pr["body"] += "\n$(exit 19) | ${{ github.token }} `echo no`"
        with patch("subprocess.check_output") as command:
            self.verify()
            command.assert_not_called()
        self.pr["body"] += "\n### Task ID\nanother"
        self.assertRaises(ValueError, self.verify)

    def test_missing_check_and_unclaimed_or_late_issue(self):
        for key, val in (("labels", []), ("state", "closed"), ("assignees", []),
                         ("created_at", self.pr["created_at"]),
                         ("body", self.issue["body"].replace("merge-check", "pending"))):
            with patch.dict(self.issue, {key: val}):
                self.assertRaises(ValueError, self.verify)

    def test_base_head_owner_and_branch_binding(self):
        for target, field, value in (
            ("base", "ref", "other"), ("base", "sha", "stale"), ("head", "sha", "old"),
            ("user", "login", "other"), ("head", "ref", "other"),
            ("head", "repo", {"full_name": "fork/sightparcel"}),
        ):
            with patch.dict(self.pr[target], {field: value}):
                self.assertRaises(ValueError, self.verify)

    def test_paths_are_literal(self):
        for name in ("", "docs/", "-", "/etc/file", "a/../x", "./b", "src//x", "src/*.rs", "a?b",
                     "d[x]", "C:/p", "a\\x", "a\nb", "a\x00b", ".git/config", "path/to/file",
                     "TODO", "<name>", "a/.hidden/.", "a/(x)", "a/;echo"):
            with self.subTest(name=name):
                self.assertRaises(ValueError, scope.literal, name)
        self.assertRaises(ValueError, scope.allowlist, ["a", "a"])
        self.assertRaises(ValueError, scope.allowlist, ["a", "A"])

    def test_governance_is_separate(self):
        for path in scope.POLICY | {".github/workflows/other.yml"}:
            self.assertRaises(ValueError, scope.allowlist, [path])
            self.assertEqual(scope.allowlist([path], governance=True), {path})
        self.assertRaises(ValueError, scope.allowlist, ["AGENTS.md", "README.md"], True)
        tools = ["scripts/" + p for p in ("bench_capture.py", "build_macos.sh", "check_schema.py",
                 "requirements-schema.txt", "check_release.py", "tests/test_schema.py")]
        self.assertEqual(scope.allowlist(tools), set(tools))

    def test_rename_and_copy_both_sides(self):
        for code, status in ((b"R100", "renamed"), (b"C095", "copied")):
            self.local = scope.parse_diff(code + b"\0prior.md\0docs/roadmap.md\0")
            self.files[0].update(status=status, previous_filename="prior.md")
            self.assertRaises(ValueError, self.verify)
        self.issue["body"] = self.issue["body"].replace("docs/roadmap.md", "docs/roadmap.md\nprior.md")
        self.verify()
        self.files[0]["previous_filename"] = "unexpected.md"
        self.assertRaises(ValueError, self.verify)

    def test_partial_or_inconsistent_files(self):
        self.assertRaises(ValueError, contract.file_records, self.files, 2)
        self.assertRaises(ValueError, contract.file_records, self.files * 2, 2)
        self.assertRaises(ValueError, scope.parse_diff, b"R100\0only-one\0")
        self.assertRaises(ValueError, scope.parse_diff, b"M\0truncated")
        self.files[0]["filename"] = "other.md"
        self.assertRaises(ValueError, self.verify)

    def test_pagination(self):
        pages = [self.files, [{"status": "added", "filename": "script.py"}]]
        with patch("subprocess.check_output", return_value=json.dumps(pages)) as call:
            self.assertEqual(len(contract.api("pulls/2/files", pages=True)), 2)
            self.assertIn("--paginate", call.call_args.args[0])
        for data in ("null", "{}", "[{}]", "[null]", "{"):
            with patch("subprocess.check_output", return_value=data):
                self.assertRaises(ValueError, contract.api, "pulls/2/files", True)
