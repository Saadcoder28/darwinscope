#!/usr/bin/env python3
"""Tests of analyze.py on small cases with known answers and on invented data in the real format.

    python3 -m unittest test_analyze.py        (from this directory)
"""
import json
import math
import tempfile
import unittest
from pathlib import Path

import numpy as np

import analyze as a

S = a.SECOND
NAMES = ["f0", "f1", "f2", "f3"]


def write_run(directory, name, workload, policy, budget, seed, noise, cost=0.001, speed=1.0,
              seconds=20, warm_up=2, disturbed=False, repeat=False):
    """An invented run. The estimate is the truth plus an error of exactly `noise` in L1 distance."""
    rng = np.random.default_rng(seed)
    start = 1_000 * S
    steady = workload == "S3"
    begins = [start] if steady else [start + int(t * S) for t in np.arange(0, seconds + warm_up, 4)]
    shares = [rng.dirichlet(np.ones(4)) * 0.6 + 0.1 for _ in begins]
    unit = np.array([10.0, 20.0, 30.0, 40.0])
    log = ["functions " + " ".join(NAMES), "clock 20.0", "unit " + " ".join(f"{u:.2f}" for u in unit)]
    stop = start + (warm_up + seconds) * S
    for i, (begin, share) in enumerate(zip(begins, shares)):
        log.append(f"begin {i} {begin} " + " ".join(f"{x * 1e6:.0f}" for x in share))
        end = begins[i + 1] if i + 1 < len(begins) else stop
        for t in range(begin + S, end + 1, S):
            cpu = share * (t - begin)
            event = "end" if t == end and end != stop else "total"
            log.append(f"{event} {i} {t} " + " ".join(f"{x:.0f}" for x in cpu) + " " +
                       " ".join(f"{x:.0f}" for x in cpu * speed / unit) + " 100")
    (directory / f"{name}.log").write_text("\n".join(log) + "\ntotal 99 12")   # cut off, as after a kill

    record = {"run": {"id": name, "block": 1, "seed": seed, "isRepeat": repeat,
                      "condition": {"workload": workload, "budget": budget}},
              "measuredFrom": start + warm_up * S, "measuredSeconds": seconds, "isDisturbed": disturbed,
              "functions": ["?", "f2", "f0", "f1", "f3"],
              "readings": [{"uptimeNanoseconds": start + i * S, "footprintBytes": 5_000_000 + i} for i in range(20)]}
    if policy:
        record["run"]["condition"]["policy"] = policy
        record.update(configuration={"kind": policy}, profilerShare=cost, replayMatches=True)
        windows, estimates = [], []
        for i in range((warm_up + seconds) * 20):
            end = start + (i + 1) * S // 20
            phase = max(j for j, b in enumerate(begins) if b <= end)
            window = {"endUptimeNanoseconds": end, "durationNanoseconds": S // 20, "cycles": 1000,
                      "instructions": 3000 if phase % 2 else 1000, "samples": [{"function": 1}]}
            if phase and end - begins[phase] == S // 4:
                window["change"] = "counters"
            windows.append(window)
            share = shares[phase].copy()
            share[0] += noise / 2
            share[1] -= noise / 2
            estimates.append([0, share[2], share[0], share[1], share[3]])
        (directory / f"{name}.windows.jsonl").write_text("\n".join(map(json.dumps, windows)) + "\n")
        (directory / f"{name}.estimates.jsonl").write_text("\n".join(map(json.dumps, estimates)) + "\n")
    (directory / f"{name}.json").write_text(json.dumps(record))


def write_experiment(root, method_error=0.08, method_cost=0.001):
    first, second = root / "first", root / "second"
    first.mkdir()
    second.mkdir()
    for seed in range(1001, 1011):
        wobble = 1 + 0.02 * math.sin(seed)
        for w in a.WORKLOADS:
            for policy, error in ((a.WINDOW, 0.15), (a.BASE, 0.10), (a.ABLATION, 0.12), (a.METHOD, method_error * wobble)):
                cost = method_cost if policy == a.METHOD else 0.001
                write_run(first, f"first-{seed}-{w}-{policy}", w, policy, 50, seed, error, cost, speed=0.99)
        write_run(first, f"first-{seed}-S3-unsampled", "S3", None, 0, seed, 0)
        for w in ("S1", "S4"):
            for budget, scale in ((25, 2 ** 0.5), (100, 2 ** -0.5)):
                for policy, error in ((a.BASE, 0.10), (a.METHOD, method_error)):
                    write_run(second, f"second-{seed}-{w}-{policy}-{budget}", w, policy, budget, seed,
                              error * scale, 0.001 * budget / 50)


class Matching(unittest.TestCase):
    def kinds(self, changes, detections, last=100):
        hits, counted = a.match_detections([c * S for c in changes], [(int(t * S), k) for t, k in detections], 0, last * S)
        return hits, [k for k, _ in counted]

    def test_first_detection_after_a_change_is_the_hit(self):
        hits, kinds = self.kinds([10], [(10.5, "counters"), (10.6, "stacks"), (12, "stacks")])
        self.assertEqual(hits, [(0.5, "counters")])
        self.assertEqual(kinds, ["hit", "repeat", "false"])

    def test_too_late_or_after_the_next_change_is_a_miss(self):
        self.assertEqual(self.kinds([10], [(12.1, "stacks")])[0], [None])
        hits, kinds = self.kinds([10, 11], [(11.2, "stacks")])
        self.assertEqual(hits, [None, (0.2, "stacks")])
        self.assertEqual(kinds, ["hit"])

    def test_detection_before_any_change_is_false(self):
        self.assertEqual(self.kinds([10], [(9.95, "counters")]), ([None], ["false"]))

    def test_changes_near_the_end_are_left_out(self):
        self.assertEqual(self.kinds([98.5], [])[0], [])


class Statistics(unittest.TestCase):
    def test_sign_flip(self):
        self.assertAlmostEqual(a.sign_flip_p([0.8] * 10), 2 / 1024)
        self.assertAlmostEqual(a.sign_flip_p([0.8, 1 / 0.8]), 1)

    def test_holm(self):
        got = a.holm([0.01, 0.04, float("nan"), 0.03])
        self.assertAlmostEqual(got[0], 0.03)
        self.assertAlmostEqual(got[1], 0.06)
        self.assertAlmostEqual(got[3], 0.06)
        self.assertTrue(math.isnan(got[2]))

    def test_interpolation_on_log_scales(self):
        points = [(1, 0.4), (4, 0.2)]
        self.assertAlmostEqual(a.interpolated_error(points, 2), 0.4 / 2 ** 0.5)
        self.assertTrue(math.isnan(a.interpolated_error(points, 5)))

    def test_interval_contains_the_median(self):
        median, low, high = a.median_interval(np.arange(10))
        self.assertEqual(median, 4.5)
        self.assertTrue(low < median < high)


class MemoryPressure(unittest.TestCase):
    def test_share_counts_only_measured_seconds(self):
        run = {"readings": [{"uptimeNanoseconds": t * S, "memoryPressureLevel": level, "swapUsedBytes": t * 1_000_000}
                            for t, level in ((1, 4), (2, 1), (3, 2), (4, 4), (5, 1), (6, 2))]}
        self.assertEqual(a.memory_pressure(run, 1 * S, 5 * S), (0.5, 0.005))

    def test_older_runs_are_unknown_and_not_free_of_pressure(self):
        run = {"readings": [{"uptimeNanoseconds": 2 * S, "footprintBytes": 1}]}
        self.assertTrue(all(math.isnan(x) for x in a.memory_pressure(run, 0, 5 * S)))
        with tempfile.TemporaryDirectory() as folder:
            write_run(Path(folder), "old", "S1", a.BASE, 50, 1, 0.1)
            write_run(Path(folder), "new", "S1", a.BASE, 50, 2, 0.1)
            path = Path(folder) / "new.json"
            record = json.loads(path.read_text())
            for i, reading in enumerate(record["readings"]):
                reading.update(memoryPressureLevel=2 if i % 2 else 1, swapUsedBytes=3_000_000)
            path.write_text(json.dumps(record))
            rows = a.pressure_rows(a.Results([a.measure(a.read_run(Path(folder) / f"{n}.json")) for n in ("old", "new")]))
        self.assertEqual(len(rows), 1)
        self.assertEqual((rows[0]["runs"], rows[0]["runs_with_readings"], rows[0]["runs_under_pressure"]), (2, 1, 1))
        self.assertAlmostEqual(rows[0]["time_under_pressure_percent"], 100 * 9 / 17)


class WholeRun(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def load(self, **options):
        write_run(self.root, "x", "S1", a.METHOD, 50, 5, 0.1, **options)
        return a.read_run(self.root / "x.json")

    def test_error_is_exact(self):
        row = a.measure(self.load())
        self.assertAlmostEqual(row["error"], 0.1, places=6)
        self.assertEqual(row["windows_without_truth"], 0)

    def test_no_samples_yet_means_equal_shares(self):
        run = self.load()
        run["estimates"][:] = 0
        expected = np.mean([np.abs(a.true_shares(p) - 0.25).sum() for p in run["log"]["phases"]])
        self.assertAlmostEqual(a.measure(run)["error"], expected, delta=0.1)

    def test_unattributed_samples_count_as_error(self):
        run = self.load()
        run["estimates"][:] = [1, 0, 0, 0, 0]
        self.assertAlmostEqual(a.measure(run)["error"], 2)

    def test_changes_latency_and_visibility(self):
        row = a.measure(self.load())
        self.assertEqual((row["missed"], row["false_counters"], row["repeat_counters"]), (0, 0, 0))
        self.assertTrue(row["changes"] >= 4)
        self.assertTrue(all(abs(x - 0.25) < 1e-6 for x in row["latencies"]))
        self.assertTrue(all(s > a.VISIBLE for s in row["ipc_shifts"]))

    def test_a_replay_that_differs_stops_the_analysis(self):
        self.load()
        record = json.loads((self.root / "x.json").read_text())
        record["replayMatches"] = False
        (self.root / "x.json").write_text(json.dumps(record))
        with self.assertRaises(SystemExit):
            a.read_run(self.root / "x.json")

    def test_a_repeat_replaces_the_first_attempt_only_in_the_main_analysis(self):
        write_run(self.root, "r", "S1", a.BASE, 50, 5, 0.5, disturbed=True)
        write_run(self.root, "r-repeat", "S1", a.BASE, 50, 5, 0.1, repeat=True)
        self.assertEqual([r["run"]["id"] for r in a.read_stage(self.root, False)], ["r-repeat"])
        self.assertEqual([r["run"]["id"] for r in a.read_stage(self.root, True)], ["r"])


class Sustained(unittest.TestCase):
    def run_with_memory(self, last):
        return {"measuredFrom": 0, "measuredSeconds": 3600, "readings": [
            {"uptimeNanoseconds": t * S, "footprintBytes": 9_000_000 if t < 100 else 3_000_000 if t < 3000 else last}
            for t in range(1, 3601)]}

    def test_growth_ignores_the_first_minutes(self):
        self.assertAlmostEqual(a.memory_growth(self.run_with_memory(3_000_000)), 0)
        self.assertAlmostEqual(a.memory_growth(self.run_with_memory(5_500_000)), 2.5)

    def test_a_short_trial_decides_nothing(self):
        self.assertTrue(math.isnan(a.memory_growth({"measuredFrom": 0, "measuredSeconds": 420, "readings": []})))

    def test_table_has_one_row_per_stretch(self):
        with tempfile.TemporaryDirectory() as folder:
            write_run(Path(folder), "x", "S4", a.METHOD, 50, 7, 0.1, cost=0.002)
            run = a.read_run(Path(folder) / "x.json")
        run["targetShares"] = [1.0] * 15 + [0.5] * 5
        for window in run["windows"]:
            window["profilerNanoseconds"] = window["durationNanoseconds"] // 100
        rows = a.sustained_rows(run, stretch=10)
        self.assertEqual([r["disturbed_seconds"] for r in rows], [0, 5])
        self.assertAlmostEqual(rows[0]["error"], 0.1, places=6)
        self.assertAlmostEqual(rows[1]["profiler_cpu_percent"], 1)


class Counters(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.write(9101)

    def write(self, seed, processes=50, seconds=130):
        """Exact counters for bursty processes, as the methodology defines them."""
        rng = np.random.default_rng(seed)
        rounds = int(seconds / a.ROUND) + 1
        at = 1000 + np.arange(rounds) * a.ROUND
        lines, cpu = [], []
        for i in range(processes):
            mean = 0.2 * 25 ** rng.random()
            lines.append(f"process {i} {100 + i} {mean * 1e9:.0f}")
            t, used, active = 1000.0, 0.001, rng.random() < 0.1
            x, y = [t], [used]
            while t < at[-1]:
                length = rng.exponential(mean * (1 if active else 9))
                if active:
                    lines.append(f"burst {i} {t * 1e9:.0f} {used * 1e9:.0f}")
                    used += length
                    if t + length < at[-1]:
                        lines.append(f"pause {i} {(t + length) * 1e9:.0f} {used * 1e9:.0f}")
                t += length
                x.append(t)
                y.append(used)
                active = not active
            cpu.append(np.interp(at, x, y))
        cpu = np.array(cpu).T
        (self.root / f"C1-{seed}.log").write_text("\n".join(lines) + "\n")
        (self.root / f"C1-{seed}.reads.jsonl").write_text("\n".join(json.dumps(
            {"uptimeNanoseconds": [int(t * 1e9)] * processes, "cpuNanoseconds": [int(c * 1e9) for c in row]})
            for t, row in zip(at, cpu)) + "\n")
        (self.root / f"C1-{seed}.quiet.json").write_text("[]")

    def test_error_falls_with_more_reads_and_vanishes_at_every_round(self):
        rows = {r["policy"]: r for r in a.counter_rows(self.root)}
        self.assertLess(rows["every 50 ms"]["error"], 0.001)
        self.assertLess(rows["every 100 ms"]["error"], rows["every 1000 ms"]["error"])
        self.assertAlmostEqual(rows["every 100 ms"]["reads_per_process_per_s"], 10, delta=0.05)

    def test_the_split_spends_what_the_100_ms_policy_spends(self):
        rows = {r["policy"]: r for r in a.counter_rows(self.root)}
        self.assertAlmostEqual(rows["square-root split"]["reads_per_process_per_s"], 10, delta=0.5)

    def test_every_process_is_read_at_least_every_5_seconds(self):
        times, cpu, _ = a.read_bursts(self.root, 9101)
        taken = a.split_reads(times, cpu, 10)
        for i in range(taken.shape[1]):
            self.assertLessEqual(np.diff(np.flatnonzero(taken[:, i])).max(), 100)

    def test_an_open_burst_goes_on_at_the_usual_pace(self):
        events = [("burst", 1, 0.0), ("pause", 3, 1.0), ("burst", 5, 1.0)]
        self.assertEqual(a.true_cpu(events, 9), ([1, 3, 5, 9], [0.0, 1.0, 1.0, 3.0]))

    def test_h3_is_judged_by_reading_alone(self):
        data = self.root / "data"
        (data / "counter-cost").mkdir(parents=True)
        for reading, expected in ((0.004, "met"), (0.036, "NOT MET")):
            (data / "counter-cost" / "cost.json").write_text(json.dumps(
                {"processes": 422, "wallNanoseconds": 60 * S, "readingNanoseconds": int(60 * S * reading),
                 "listingNanoseconds": int(60 * S * 0.005)}))
            criteria, _ = a.secondary_report(data, self.root)
            self.assertEqual([r["result"] for r in criteria], ["not decided", expected])


class WholeExperiment(unittest.TestCase):
    def analyze(self, **options):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            write_experiment(root, **options)
            runs = a.read_stage(root / "first", False) + a.read_stage(root / "second", False)
            results = a.report(root / "out", runs, "Test")
            self.assertTrue((root / "out" / "error-against-cost.png").stat().st_size > 1000)
            self.assertIn("Success criteria", (root / "out" / "results.md").read_text())
            slowdown = a.slowdown_rows(runs)
        return results, slowdown, {r["criterion"][:2]: r["result"] for r in a.criteria_rows(results, slowdown)}

    def test_a_clear_gain_meets_the_target(self):
        results, slowdown, verdicts = self.analyze()
        self.assertEqual(verdicts["H1"], "met")
        self.assertAlmostEqual(results.compare("S1", a.METHOD, a.BASE)["median_difference"], -0.2, delta=0.02)
        self.assertAlmostEqual(slowdown[0]["median_slowdown"], 0.01, places=3)
        self.assertLess(results.compare("S1", a.METHOD, a.ABLATION)["median_difference"], -0.3)

    def test_missing_conditions_are_left_out(self):
        with tempfile.TemporaryDirectory() as folder:
            root = Path(folder)
            for seed in (1, 2):
                for policy in (a.BASE, a.METHOD):
                    write_run(root, f"{seed}-{policy}", "S1", policy, 50, seed, 0.1)
            results = a.report(root / "out", a.read_stage(root, False), "Test")
        self.assertEqual(len(a.summary_rows(results)), 2)
        verdicts = [r["result"] for r in a.criteria_rows(results, [])]
        self.assertEqual(set(verdicts), {"not decided"})

    def test_a_small_gain_does_not(self):
        self.assertEqual(self.analyze(method_error=0.095)[2]["H1"], "NOT MET")

    def test_a_gain_that_was_paid_for_does_not(self):
        # Twice the cost and 1/sqrt(2) of the error lies exactly on the baseline's curve.
        results, _, verdicts = self.analyze(method_error=0.10 / 2 ** 0.5, method_cost=0.002)
        comparison = results.compare("S1", a.METHOD, a.BASE)
        self.assertTrue(comparison["adjusted_for_cost"])
        self.assertAlmostEqual(comparison["median_difference"], 0, delta=0.02)
        self.assertEqual(verdicts["H1"], "NOT MET")


if __name__ == "__main__":
    unittest.main()
