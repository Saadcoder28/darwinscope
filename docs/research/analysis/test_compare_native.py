#!/usr/bin/env python3
"""Tests of compare_native.py on invented data in the real format.

    python3 -m unittest test_compare_native.py        (from this directory)
"""
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np

import compare_native as c
from analyze import read_log

S = c.SECOND
LAUNCH = 5_000 * S
NAMES = ["algorithm_sort", "algorithm_hash"]
# Share of algorithm_sort in each phase of 10 s. Measured from 20 s to 60 s, it averages 0.45.
PHASES = [0.9, 0.4, 0.7, 0.1, 0.8, 0.2, 0.6]


def write_log(path, speed=1.0):
    lines = ["functions " + " ".join(NAMES), "clock 20", "unit 100 50"]
    for i, share in enumerate(PHASES):
        begin = LAUNCH + i * 10 * S
        lines.append(f"begin {i} {begin} 0 0")
        for second in range(1, 11):
            cpu = np.array([share, 1 - share]) * second * S
            units = cpu * speed / [100, 50]
            lines.append(f"{'end' if second == 10 else 'total'} {i} {begin + second * S} "
                         + " ".join(f"{x:.0f}" for x in [*cpu, *units]) + " 1")
    path.write_text("\n".join(lines) + "\n")


def write_run(directory, name, condition, seed=1101, load=0.1, speed=1.0, **more):
    write_log(directory / f"{name}.log", speed)
    record = {"run": {"id": name, "seed": seed, "condition": {"workload": "S4", "budget": 0} | condition},
              "measuredFrom": LAUNCH + 20 * S, "measuredSeconds": 40, "isDisturbed": False, "functions": ["?"],
              "readings": [{"uptimeNanoseconds": LAUNCH + i * S, "systemLoad": load} for i in range(70)]} | more
    (directory / f"{name}.json").write_text(json.dumps(record))


def write_export(path, zero):
    """One sample per ms, with the right share in each 100 ms. `zero` is the uptime of time 0.

    The first backtrace of each function is spelled out, and later ones refer to it."""
    rows, written = [], set()
    for ms in range(1, 69_000):
        phase = (zero - LAUNCH + ms * c.MILLISECOND) // (10 * S)
        if phase >= len(PHASES):
            break
        name = NAMES[0] if ms % 100 < 100 * PHASES[phase] else NAMES[1]
        stack = f'<tagged-backtrace ref="{name}"/>'
        if name not in written:
            written.add(name)
            # The library routine inside is not a timed function.
            stack = (f'<tagged-backtrace id="{name}"><frame id="lib-{name}" name="memmove"/>'
                     f'<frame id="f-{name}" name="{name}"/><frame id="run-{name}" name="wl_run"/></tagged-backtrace>')
        weight = '<weight ref="w"/>' if rows else '<weight id="w">1000000</weight>'
        rows.append(f'<row><sample-time id="t{ms}">{ms * c.MILLISECOND}</sample-time>{weight}{stack}</row>')
    path.write_text("<trace-query-result><node>" + "\n".join(rows) + "</node></trace-query-result>")


TOOL_RECORD = {"recordingStartedAt": LAUNCH + 2 * S, "coversMeasuredPart": True, "samples": 68_000, "expectedSamples": 70_000,
               "cpu": [{"uptimeNanoseconds": LAUNCH + i * S, "cpuNanoseconds": i * S // 50} for i in range(70)]}


class CompareNative(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)

    def rows(self):
        rows = [c.measure(path, run, 12) for path, run in c.read_stage(self.directory)]
        c.add_comparisons(rows)
        return {r["condition"]: r for r in rows}

    def write_tool(self, zero=LAUNCH + 1_400 * c.MILLISECOND, **more):
        write_run(self.directory, "tool", {"tool": "time-profiler"}, tool=TOOL_RECORD | more, load=0.12, speed=0.98)
        write_export(self.directory / "tool.time-profile.xml", zero)

    def test_truth_counts_partial_seconds_in_proportion(self):
        write_log(self.directory / "x.log")
        log = read_log((self.directory / "x.log").read_text())
        cpu = c.amount_between(log, "cpu", LAUNCH + 9 * S + S // 2, LAUNCH + 12 * S)
        np.testing.assert_allclose(cpu, [0.5 * 0.9 * S + 2 * 0.4 * S, 0.5 * 0.1 * S + 2 * 0.6 * S])

    def test_the_start_of_the_recording_is_found(self):
        self.write_tool()
        row = self.rows()[c.TOOL]
        # Phases differ enough to place it, although the notification came 600 ms late.
        self.assertAlmostEqual(row["start_offset_ms"], -600, delta=60)
        self.assertLess(row["error"], 0.005)
        self.assertGreater(row["error_at_notification"], row["error"])
        self.assertAlmostEqual(row["samples"], 40_000, delta=1)
        self.assertEqual(row["unattributed_percent"], 0)

    def test_costs_are_compared_with_the_run_without_a_profiler(self):
        self.write_tool()
        write_run(self.directory, "none", {})
        row = self.rows()[c.TOOL]
        self.assertAlmostEqual(row["slowdown_percent"], 2, places=3)
        self.assertAlmostEqual(row["extra_system_cores"], 0.24)
        self.assertAlmostEqual(row["profiler_cpu_percent"], 2)

    def write_ours(self, policy, windows, estimates, name="ours", **more):
        write_run(self.directory, name, {"policy": policy, "budget": 50}, configuration={"kind": policy}, replayMatches=True,
                  profilerShare=0.001, **({"functions": ["?", *reversed(NAMES)]} | more))
        for kind, lines in (("windows", windows), ("estimates", estimates)):
            (self.directory / f"{name}.{kind}.jsonl").write_text("\n".join(map(json.dumps, lines)))

    def test_fixed_rate_counts_samples_and_adaptive_averages_estimates(self):
        # All samples say algorithm_hash or nothing. Every estimate says 45% algorithm_sort.
        windows = [{"endUptimeNanoseconds": LAUNCH + (i + 1) * S,
                    "samples": [{"uptimeNanoseconds": LAUNCH + i * S + j, "function": min(j, 1)} for j in range(4)]}
                   for i in range(70)]
        estimates = [[0, 0.55, 0.45]] * 70
        self.write_ours("fixed-segments", windows, estimates)
        self.write_ours("target-counters", windows, estimates, name="adaptive")
        rows = self.rows()
        self.assertEqual(rows[c.FIXED]["samples"], 160)
        self.assertAlmostEqual(rows[c.FIXED]["unattributed_percent"], 25)
        self.assertAlmostEqual(rows[c.FIXED]["error"], 0.45 + 0.2 + 0.25)
        self.assertEqual(rows[c.FIXED]["function"], "algorithm_sort")
        self.assertAlmostEqual(rows[c.FIXED]["largest_difference_points"], -45)
        self.assertAlmostEqual(rows[c.ADAPTIVE]["error"], 0)

    def test_a_repeat_replaces_the_run_and_unusable_runs_are_left_out(self):
        write_run(self.directory, "a", {}, isDisturbed=True)
        write_run(self.directory, "a-repeat", {})
        self.write_tool(samples=62_000)    # below 90% of one per ms
        rows = self.rows()
        self.assertTrue(rows[c.NONE]["usable"])
        self.assertFalse(rows[c.TOOL]["usable"])
        summary = {r["condition"]: r for r in c.summary_rows(list(rows.values()))}
        self.assertEqual((summary[c.NONE]["runs"], summary[c.TOOL]["runs"]), (1, 0))


if __name__ == "__main__":
    unittest.main()
