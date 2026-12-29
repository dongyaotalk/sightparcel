import csv
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bench_capture as bench


def trial(n, **values):
    # Synthetic microseconds. The overlay and external read deltas both equal n.
    row = dict(
        trial_id=f"t{n}", device="mac01", platform="macos-x64", build="synthetic",
        resolution="1920x1080", temperature="warm", scene="static", trigger="hotkey",
        action="copy", formats="png", expected="success", status="success", reason="",
        readback="ok", t_launch=None, t_ready=None, t_trigger=100, t_frame=101,
        t_visible=100 + n, t_interactive=140, t_confirm=200, t_png=201,
        t_dibv5=None, t_commit=201, t_read=200 + n, t_paste=250,
    )
    return {**row, **values}


def stopped(n, status="timeout", **values):
    row = trial(n, status=status, reason="no_frame", readback="not_run")
    return {**row, **dict.fromkeys((*bench.CAPTURE[1:], *bench.OUTPUT)), **values}


def run_cli(path):
    return subprocess.run([sys.executable, "-I", "-S", bench.__file__, path],
                          text=True, capture_output=True, check=False)


class BenchmarkTests(unittest.TestCase):
    def test_30_successes_nearest_rank(self):
        summary = bench.summarize([trial(n) for n in range(30, 0, -1)])["normal"][0]
        self.assertEqual((summary["successes"], summary["trials"], summary["failures"]), (30, 30, 0))
        self.assertEqual(summary["completion_rate"], 1)
        expected = {"min": 1, "p50": 15, "p95": 29, "max": 30}
        self.assertEqual(summary["latency_us"]["overlay"], expected)
        self.assertEqual(summary["latency_us"]["external_read"], expected)

    def test_27_of_30_cli_csv_and_json(self):
        records = [trial(n) if n <= 27 else stopped(n) for n in range(1, 31)]
        with tempfile.TemporaryDirectory() as folder:
            j, c = Path(folder) / "trials.json", Path(folder) / "trials.csv"
            j.write_text(json.dumps(records), encoding="utf-8")
            with c.open("w", encoding="utf-8", newline="") as stream:
                writer = csv.DictWriter(stream, fieldnames=bench.FIELDS)
                writer.writeheader()
                writer.writerows(records)
            for path in (c, j):
                result = run_cli(path)
                self.assertEqual(result.returncode, 0, result.stderr)
                report = json.loads(result.stdout)
                self.assertEqual(report, bench.summarize(records))
                group, = report["normal"]
                self.assertEqual((group["successes"], group["trials"], group["failures"]), (27, 30, 3))
                self.assertEqual(group["completion_rate"], 0.9)
                self.assertEqual(group["statuses"], {"success": 27, "timeout": 3})
                self.assertEqual(group["reasons"], {"no_frame": 3})
                self.assertEqual(group["latency_us"]["overlay"]["p95"], 26)

    def test_all_failed(self):
        group, = bench.summarize([stopped(i) for i in range(30)])["normal"]
        self.assertEqual(group["failures"], 30)
        self.assertEqual(group["completion_rate"], 0)
        self.assertIsNone(group["latency_us"])

    def test_partial_and_external_failures_stay_in_denominator(self):
        dual = dict(formats="png+dibv5", t_dibv5=202, t_commit=203)
        failed = dict(t_paste=None, t_read=None)
        records = [
            trial(7, **dual), trial(8, **{**dual, "t_dibv5": 201, "t_png": 202}),
            trial(9, **dual, **failed, status="partial", reason="dib_failed", readback="not_run"),
            trial(10, **dual, **failed, status="read_failed", reason="pixels", readback="failed"),
            trial(11, **dual, t_paste=None, status="paste_failed", reason="target_rejected"),
        ]
        group, = bench.summarize(records)["normal"]
        self.assertEqual((group["successes"], group["failures"]), (2, 3))
        self.assertEqual(group["latency_us"]["external_read"]["max"], 8)
        self.assertEqual(group["latency_us"]["dibv5_ready"]["min"], 1)

    def test_planned_trials_are_separate_and_must_match(self):
        records = [
            stopped(1, "cancelled", reason="unexpected"),
            stopped(2, "cancelled", expected="cancelled", reason="escape"),
            stopped(3, "denied", expected="denied", reason="revoked"),
            stopped(4, "error", expected="fault:error:busy", reason="busy"),
            stopped(5, "error", expected="fault:error:busy", reason="wrong_error"),
            trial(6, expected="cancelled"),
        ]
        result = bench.summarize(records)
        normal, = result["normal"]
        self.assertEqual((normal["trials"], normal["failures"]), (1, 1))
        rates = {g["expected"]: g["expected_rate"] for g in result["planned"]}
        self.assertEqual(rates, {"cancelled": 0.5, "denied": 1, "fault:error:busy": 0.5})
        self.assertTrue(all("latency_us" not in g for g in result["planned"]))

    def test_dimensions_and_save_are_not_pooled(self):
        records = [trial(1), trial(2, scene="dynamic"), trial(3, resolution="3840x2160"),
                   trial(4, temperature="cold", t_launch=1, t_ready=51), trial(5, device="mac02"),
                   trial(6, platform="windows-x64"), trial(7, build="B0"), trial(8, trigger="menu"),
                   trial(9, action="save", t_paste=None)]
        groups = bench.summarize(records)["normal"]
        self.assertEqual(len(groups), len(records))
        cold, = [g for g in groups if g["temperature"] == "cold"]
        self.assertEqual(cold["latency_us"]["startup"]["p50"], 50)
        save, = [g for g in groups if g["action"] == "save"]
        self.assertNotIn("paste", save["latency_us"])

    def test_duplicate_id_even_across_groups(self):
        self.assertRaises(ValueError, bench.summarize, [trial(1), trial(1, scene="dynamic")])

    def test_required_stages_and_results(self):
        for field in bench.FIELDS:
            row = trial(5)
            del row[field]
            self.assertRaises(ValueError, bench.summarize, [row])
        for field in (*bench.CAPTURE, "t_png", "t_commit", "t_read", "t_paste"):
            self.assertRaises(ValueError, bench.summarize, [trial(5, **{field: None})])
        for row in (trial(5, temperature="cold"), trial(5, formats="png+dibv5"),
                    trial(5, status="unknown"), trial(5, readback="not_run"),
                    trial(5, action="save"), trial(5, status="denied", reason="late"),
                    stopped(6, reason=""), stopped(6, t_visible=200)):
            self.assertRaises(ValueError, bench.summarize, [row])

    def test_clock_reversal_and_invalid_times(self):
        for value in (-1, 99, 141, 2**63, "nan", 100.5, True, "1e3"):
            self.assertRaises(ValueError, bench.summarize, [trial(5, t_visible=value)])
        self.assertRaises(ValueError, bench.summarize, [trial(5, formats="png+dibv5", t_dibv5=202)])
        self.assertRaises(ValueError, bench.summarize, [stopped(5, t_frame=99)])

    def test_cli_rejects_malformed_input_without_partial_output(self):
        header = ",".join(bench.FIELDS)
        valid = json.dumps(trial(5))
        with tempfile.TemporaryDirectory() as folder:
            for suffix, data in (
                ("csv", "device,device\nx,y"), ("csv", header + "\nshort,row"),
                ("json", "[]"), ("json", "{}"), ("json", f"[{valid},null]"),
                ("json", '[{"status":"success",' + valid[1:] + "]"),
            ):
                path = Path(folder) / ("bad." + suffix)
                path.write_text(data, encoding="utf-8")
                result = run_cli(path)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, "")
                self.assertNotIn("Traceback", result.stderr)
