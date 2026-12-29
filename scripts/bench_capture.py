"""Summarize pre-recorded capture trials. No capture or input automation."""

import argparse
from collections import Counter, defaultdict
import csv
import json
from pathlib import Path
import re

GROUP = ("device", "platform", "build", "resolution", "temperature", "scene",
         "trigger", "action", "formats", "expected")
START = ("t_launch", "t_ready")
CAPTURE = ("t_trigger", "t_frame", "t_visible", "t_interactive", "t_confirm")
OUTPUT = ("t_png", "t_dibv5", "t_commit", "t_read", "t_paste")
TIMES = START + CAPTURE + OUTPUT
FIELDS = ("trial_id", *GROUP, "status", "reason", "readback", *TIMES)
STATUSES = {"success", "cancelled", "denied", "partial", "timeout", "read_failed",
            "paste_failed", "error", "crash"}
ENUMS = {
    "temperature": {"cold", "warm"}, "scene": {"static", "dynamic"},
    "trigger": {"hotkey", "menu"}, "action": {"copy", "save"},
    "formats": {"png", "png+dibv5"}, "status": STATUSES,
    "readback": {"ok", "failed", "not_run"},
}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique_object(pairs):
    require(len(dict(pairs)) == len(pairs), "duplicate JSON field")
    return dict(pairs)


def load(path):
    with path.open(encoding="utf-8", newline="") as stream:
        if path.suffix.lower() == ".json":
            records = json.load(stream, object_pairs_hook=unique_object)
            require(isinstance(records, list), "expected a JSON array")
            return records
        require(path.suffix.lower() == ".csv", "expected a CSV or JSON file")
        reader = csv.reader(stream, strict=True)
        header = next(reader, [])
        require(len(header) == len(FIELDS) and set(header) == set(FIELDS), "invalid CSV header")
        return [dict(zip(header, row, strict=True)) for row in reader]


def timestamp(value):
    if value is None or value == "":
        return None
    if isinstance(value, str) and re.fullmatch("[0-9]{1,19}", value):
        value = int(value)
    require(type(value) is int and 0 <= value < 2**63, "invalid monotonic microseconds")
    return value


def validate(row):
    require(isinstance(row, dict) and row.keys() == set(FIELDS), "missing or unknown field")
    for name in ("trial_id", "device", "platform", "build"):
        require(isinstance(row[name], str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,95}",
                                                           row[name]), f"invalid {name}")
    require(isinstance(row["resolution"], str) and re.fullmatch(
        "[1-9][0-9]{0,4}x[1-9][0-9]{0,4}", row["resolution"]), "invalid resolution")
    for name, choices in ENUMS.items():
        require(isinstance(row[name], str) and row[name] in choices, f"invalid {name}")
    status, reason, expected = row["status"], row["reason"], row["expected"]
    if status == "success":
        require(reason in ("", None), "successful trial has an error")
    else:
        require(isinstance(reason, str) and re.fullmatch("[a-z][a-z0-9_-]{0,63}", reason),
                "failure requires a reason code")
    require(isinstance(expected, str) and (expected in ("success", "cancelled", "denied")
            or re.fullmatch("fault:(error|partial|timeout|read_failed|paste_failed):[a-z][a-z0-9_-]{0,63}",
                            expected)), "invalid planned outcome")

    t = {key: timestamp(row[key]) for key in TIMES}
    copy = row["action"] == "copy"
    dual = row["formats"] == "png+dibv5"
    cold = row["temperature"] == "cold"
    require(copy or not dual, "file output must be PNG")
    require(dual or t["t_dibv5"] is None, "unexpected DIBV5 timestamp")
    require(copy or (t["t_paste"] is None and status not in ("partial", "paste_failed")),
            "invalid save outcome")
    require(status != "partial" or dual, "partial output requires two formats")
    require(cold or all(t[key] is None for key in START), "warm trial has launch times")
    require(t["t_trigger"] is not None, "missing trigger")

    # Formats may complete in either order, but both must precede a commit.
    ready = [t["t_png"]] + ([t["t_dibv5"]] if dual else [])
    stages = [t[key] for key in ((*START, *CAPTURE) if cold else CAPTURE)]
    stages += sorted(ready, key=lambda v: (v is None, v))
    stages += [t["t_commit"], t["t_read"]]
    if copy:
        stages.append(t["t_paste"])
    for start, end in zip(stages, stages[1:]):
        require(end is None or (start is not None and start <= end),
                "missing intermediate stage or clock reversal")

    require((t["t_read"] is not None) == (row["readback"] == "ok"), "readback mismatch")
    require((status == "read_failed") == (row["readback"] == "failed"), "read failure mismatch")
    if status == "success":
        require(all(value is not None for value in stages), "incomplete successful trial")
    else:
        require(t["t_paste"] is None, "failed trial claims a successful paste")
        if status in ("cancelled", "denied"):
            require(t["t_commit"] is None, "unexpected commit after cancellation or denial")
        if status in ("partial", "read_failed"):
            require(t["t_commit"] is not None, "missing commit")
        if status == "paste_failed":
            require(t["t_read"] is not None, "missing external read")
        else:
            require(t["t_read"] is None or (copy and status in ("timeout", "crash", "error")),
                    "unexpected successful read")
    return t


def durations(t):
    values = {
        "frame": t["t_frame"] - t["t_trigger"],
        "overlay": t["t_visible"] - t["t_trigger"],
        "interactive": t["t_interactive"] - t["t_trigger"],
        "png_ready": t["t_png"] - t["t_confirm"],
        "commit": t["t_commit"] - t["t_confirm"],
        "external_read": t["t_read"] - t["t_confirm"],
    }
    if t["t_launch"] is not None:
        values["startup"] = t["t_ready"] - t["t_launch"]
    if t["t_dibv5"] is not None:
        values["dibv5_ready"] = t["t_dibv5"] - t["t_confirm"]
    if t["t_paste"] is not None:
        values["paste"] = t["t_paste"] - t["t_confirm"]
    return values


def stats(samples):
    ordered = sorted(samples)

    def rank(percent):
        return ordered[(percent * len(ordered) + 99) // 100 - 1]

    return {"min": ordered[0], "p50": rank(50), "p95": rank(95), "max": ordered[-1]}


def summarize(records):
    groups = defaultdict(list)
    seen = set()
    for number, row in enumerate(records, 1):
        try:
            t = validate(row)
            require(row["trial_id"] not in seen, "duplicate trial_id")
        except ValueError as exc:
            raise ValueError(f"trial {number}: {exc}") from exc
        seen.add(row["trial_id"])
        groups[tuple(row[name] for name in GROUP)].append((row, t))
    require(seen, "no trials")

    result = {"normal": [], "planned": []}
    for key, entries in sorted(groups.items()):
        group = dict(zip(GROUP, key))
        counts = Counter(row["status"] for row, _ in entries)
        reasons = Counter(row["reason"] for row, _ in entries if row["status"] != "success")
        group.update(trials=len(entries), statuses=dict(counts), reasons=dict(reasons))
        expected = group["expected"]
        if expected != "success":
            matches = sum(expected in (row["status"], f"fault:{row['status']}:{row['reason']}")
                          for row, _ in entries)
            group.update(matched=matches, mismatched=len(entries) - matches,
                         expected_rate=matches / len(entries))
            result["planned"].append(group)
            continue

        samples = defaultdict(list)
        for row, t in entries:
            if row["status"] == "success":
                for metric, value in durations(t).items():
                    samples[metric].append(value)
        successes = counts["success"]
        group.update(successes=successes, failures=len(entries) - successes,
                     completion_rate=successes / len(entries),
                     latency_us={k: stats(v) for k, v in samples.items()} or None)
        result["normal"].append(group)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path, help="UTF-8 CSV or JSON trial array")
    args = parser.parse_args()
    try:
        report = summarize(load(args.input))
    except (ValueError, csv.Error, OSError) as exc:
        parser.error(str(exc))
    print(json.dumps(report, indent=2, sort_keys=True))


if __name__ == "__main__":
    main()
