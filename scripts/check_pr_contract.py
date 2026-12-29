"""Validate an open PR using only the base policy, Git objects and GitHub JSON."""

import argparse
from datetime import datetime
import hashlib
import json
import os
import re
import subprocess

from check_scope import allowlist, changes, check, git, literal, require, revision

REPO = "dongyaotalk/sightparcel"
OWNER = REPO.split("/")[0]
ISSUE = ("Task ID", "Owner", "Branch", "Dependencies", "Allowed write files",
         "Problem and evidence", "Acceptance criteria", "Required checks", "Out of scope")
PR = ("Task ID", "Owner", "Branch", "Evidence", "Tests and limitations", "Licenses")
CLOSING = re.compile(r"Closes #([1-9]\d{0,9})", re.ASCII)


def sections(body, expected):
    require(isinstance(body, str), "missing body")
    fields = {}
    for line in body.splitlines():
        if line.startswith("### "):
            name = line[4:]
            require(name in expected and name not in fields, "unknown or repeated heading")
            fields[name] = []
        elif line.strip():
            require(fields and not line.lstrip().startswith(("#", "<!--")), "unexpected markup")
            fields[name].append(line)
    require(tuple(fields) == expected, "missing or misplaced headings")
    result = {k: "\n".join(v) for k, v in fields.items()}
    for value in result.values():
        require(value and not re.search(r"(?i)^(?:todo|tbd|placeholder|\.{3}|<.*>)$", value.strip()),
                "unfilled field")
    return result


def closing(body):
    lines = body.splitlines()
    match = lines and CLOSING.fullmatch(lines[0])
    require(match and len(re.findall(
        r"(?im)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\s+(?:\S+)?#\d+", body)) == 1,
        "first line must close one task")
    return int(match[1])


def api(endpoint, pages=False):
    args = ["gh", "api", f"repos/{REPO}/{endpoint}"]
    if pages:
        args += ["--paginate", "--slurp"]
    data = json.loads(subprocess.check_output(args))
    if pages:
        require(isinstance(data, list) and data and all(isinstance(p, list) for p in data),
                "malformed pagination")
        return [entry for page in data for entry in page]
    require(isinstance(data, dict), "malformed GitHub object")
    return data


def file_records(files, count):
    require(type(count) is int and count > 0 and len(files) == count, "partial API file list")
    records = []
    for item in files:
        status = item["status"]
        require(status in {"added", "removed", "modified", "renamed", "copied", "changed"},
                "unknown file status")
        old = item.get("previous_filename")
        require((old is not None) == (status in ("renamed", "copied")), "bad rename record")
        records.append((literal(item["filename"]), literal(old) if old is not None else None))
    require(len({name for name, _ in records}) == count, "duplicate API file")
    return records


def contract(pr, issue, files, local, base, head, governance=False):
    number = closing(pr["body"])
    require(pr["state"] == issue["state"] == "open" and "pull_request" not in issue
            and issue["number"] == number, "wrong or closed task")
    require(datetime.fromisoformat(issue["created_at"]) < datetime.fromisoformat(pr["created_at"]),
            "task must predate the PR")
    require("claimed" in {label["name"] for label in issue["labels"]}, "task is unclaimed")
    require(pr["base"]["repo"]["full_name"] == pr["head"]["repo"]["full_name"] == REPO
            and pr["base"]["ref"] == "main" and pr["base"]["sha"] == base
            and pr["head"]["sha"] == head, "wrong repository or stale base/head")
    task = sections(issue["body"], ISSUE)
    proposal = sections("\n".join(pr["body"].splitlines()[1:]), PR)
    for key in ("Task ID", "Owner", "Branch"):
        require(task[key] == proposal[key], f"{key} differs")
    require(re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", task["Task ID"]), "invalid Task ID")
    require(task["Owner"] == "@" + pr["user"]["login"]
            and pr["user"]["login"] in {u["login"] for u in issue["assignees"]}, "wrong owner")
    require(task["Branch"] == pr["head"]["ref"] != "main"
            and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._/-]*", task["Branch"]), "wrong branch")
    require(re.search(r"\bmerge-check\b", task["Required checks"]), "missing merge-check")
    if task["Task ID"] == "evidence-baseline":
        require(re.search(r"\bB00\b", task["Dependencies"]), "missing bootstrap dependency")
    if governance:
        require(task["Task ID"].startswith("governance-"), "separate governance task required")
    allowed = allowlist(task["Allowed write files"].splitlines(), governance)
    remote = file_records(files, pr["changed_files"])
    require({p for p, _ in local} == {p for p, _ in remote}, "API and Git disagree")
    check(allowed, local + remote)
    return allowed


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("number", nargs="?", type=int, help="local PR number")
    n = parser.parse_args().number
    if n is None:
        require(os.environ["GITHUB_REPOSITORY"] == REPO, "unexpected repository")
        with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as stream:
            event = json.load(stream)
        n = event["number"]
        base, head = (event["pull_request"][side]["sha"] for side in ("base", "head"))
        merge = os.environ["GITHUB_SHA"]
        require(revision("HEAD") == merge
                and git("show", "-s", "--format=%P", merge).decode().split() == [base, head],
                "checkout is not this test merge")
    else:
        require(not os.getenv("GITHUB_ACTIONS"), "CI requires the event payload")
        base, head, merge = revision("origin/main"), revision("HEAD"), None
    require(type(n) is int and n > 0, "invalid PR number")
    require(git("merge-base", base, head).decode().strip() == base, "update branch from main")
    require(api("branches/main")["commit"]["sha"] == base, "main has moved")
    pr = api(f"pulls/{n}")
    require(pr["number"] == n, "wrong pull request")
    number = closing(pr["body"])
    issue = api(f"issues/{number}")
    governance = "governance-approved" in {label["name"] for label in issue["labels"]}
    if governance:
        events = api(f"issues/{number}/events?per_page=100", pages=True)
        labels = [e for e in events if e["event"] in ("labeled", "unlabeled")
                  and e["label"]["name"] == "governance-approved"]
        require(labels and labels[-1]["event"] == "labeled"
                and labels[-1]["actor"]["login"] == OWNER, "owner authorization required")
    files = api(f"pulls/{n}/files?per_page=100", pages=True)
    allowed = contract(pr, issue, files, changes(base, head), base, head, governance)
    for ref in (base, head):
        dirs = git("ls-tree", "-d", "-r", "--name-only", "-z", ref).decode().split("\0")
        require(not allowed.intersection(dirs), "directory in scope")
    if merge:
        check(allowed, changes(base, merge))
    digest = hashlib.sha256(issue["body"].encode()).hexdigest()
    print(f"Issue #{number} body sha256={digest} B={base} H={head} M={merge}")


if __name__ == "__main__":
    main()
