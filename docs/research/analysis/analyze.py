#!/usr/bin/env python3
"""Turns the raw data of the sampling experiment into every table and figure of the report.

Follows sections 5 to 8 of ../experiment-methodology.md. Experiments/README.md describes the data.

    python3 analyze.py <data directory> --out <directory> [--stages first second]

Needs NumPy, and Matplotlib for the figure. Reads the data and changes nothing in it.
"""
import argparse
import csv
import itertools
import json
import sys
from collections import defaultdict
from pathlib import Path

import numpy as np

WINDOW, BASE, ABLATION, METHOD = "fixed-window", "fixed-segments", "target-stacks", "target-counters"
WORKLOADS = ["S1", "S2", "S3", "S4"]
MIDDLE = 50.0
SECOND = 1_000_000_000
DETECTION_LIMIT = 2 * SECOND      # a later detection does not count for a change
REPEAT_LIMIT = SECOND // 5        # one change can fall across two windows
VISIBLE = 0.2                     # the shift in instructions per cycle that the trigger needs
RESAMPLES = 10_000


# Reading ------------------------------------------------------------------------------------------

def read_log(text):
    """The workload's own account. Skips a last line that was cut off."""
    log = {"functions": [], "unit": [], "clock": 0.0, "phases": []}
    for line in text[:text.rfind("\n") + 1].splitlines():
        event, *fields = line.split()
        n = len(log["functions"])
        if event == "functions":
            log["functions"] = fields
        elif event == "clock":
            log["clock"] = float(fields[0])
        elif event == "unit" and len(fields) == n:
            log["unit"] = np.array(fields, float)
        elif event == "begin" and len(fields) == n + 2:
            log["phases"].append({"begin": int(fields[1]), "totals": []})
        elif event in ("total", "end") and len(fields) == 2 * n + 3 and log["phases"]:
            log["phases"][-1]["totals"].append({
                "time": int(fields[1]), "cpu": np.array(fields[2:2 + n], float),
                "units": np.array(fields[2 + n:2 + 2 * n], float), "readings": int(fields[-1])})
    return log


def read_run(path):
    run = json.loads(path.read_text())
    stem = str(path)[:-len(".json")]
    run["log"] = read_log(Path(stem + ".log").read_text())
    if run.get("configuration"):
        if run.get("replayMatches") is not True:
            sys.exit(f"{path.name}: the replay does not match the live run. Do not use this data.")
        run["windows"] = [json.loads(x) for x in Path(stem + ".windows.jsonl").read_text().splitlines()]
        run["estimates"] = np.array([json.loads(x) for x in Path(stem + ".estimates.jsonl").read_text().splitlines()])
        if len(run["windows"]) != len(run["estimates"]):
            sys.exit(f"{path.name}: {len(run['windows'])} windows but {len(run['estimates'])} estimates")
    return run


def read_stage(directory, first_attempts):
    """One run per planned run: the repeat if there is one, or always the first attempt."""
    runs = {}
    for path in sorted(directory.glob("*.json")):
        if path.name.startswith("session-"):
            continue
        name = path.name[:-len(".json")]
        planned = name.removesuffix("-repeat")
        if (name == planned) == first_attempts or planned not in runs:
            runs[planned] = path
    return [read_run(path) for path in runs.values()]


# Metrics of one run -------------------------------------------------------------------------------

def true_shares(phase):
    """What each function really got in a phase, or None if it ended before the first total."""
    if not phase["totals"] or phase["totals"][-1]["cpu"].sum() == 0:
        return None
    cpu = phase["totals"][-1]["cpu"]
    return cpu / cpu.sum()


def window_errors(run):
    """End and L1 distance of every measured window, against the phase in force at its end.

    The distance is NaN where the truth is unknown."""
    log = run["log"]
    n = len(log["functions"])
    column = {name: i for i, name in enumerate(log["functions"])}
    # Column n is for samples in no timed function. Its true share is zero.
    order = [column.get(name, n) for name in run["functions"]]
    estimates = np.zeros((len(run["windows"]), n + 1))
    for source, target in enumerate(order):
        estimates[:, target] += run["estimates"][:, source]
    empty = estimates.sum(1) == 0
    estimates[empty, :n] = 1 / n

    ends = np.array([w["endUptimeNanoseconds"] for w in run["windows"]])
    begins = np.array([p["begin"] for p in log["phases"]])
    truths = [true_shares(p) for p in log["phases"]]
    in_force = np.searchsorted(begins, ends, side="right") - 1
    first = run["measuredFrom"]
    last = first + run["measuredSeconds"] * SECOND
    measured = np.flatnonzero((ends > first) & (ends <= last))
    errors = np.full(len(measured), np.nan)
    for j, i in enumerate(measured):
        truth = truths[in_force[i]] if in_force[i] >= 0 else None
        if truth is not None:
            errors[j] = np.abs(estimates[i] - np.append(truth, 0)).sum()
    return ends[measured], errors


def mean_known(values):
    values = np.asarray(values, float)
    known = values[~np.isnan(values)]
    return float(known.mean()) if len(known) else float("nan")


def match_detections(changes, detections, first, last):
    """Sorts detections into hits, repeats and false ones.

    changes: times of true changes. detections: (time, trigger), both in order. Matching uses the
    whole run, but only the measured part is counted. Changes in the last 2 s are left out, because
    their detection may come after the end.
    """
    kinds = [None] * len(detections)
    hits = []
    for i, change in enumerate(changes):
        limit = change + DETECTION_LIMIT
        if i + 1 < len(changes):
            limit = min(limit, changes[i + 1])
        found = next((j for j, (t, _) in enumerate(detections) if change <= t < limit or
                      (t == limit == change + DETECTION_LIMIT)), None)
        if found is not None:
            kinds[found] = "hit"
        if first <= change <= last - DETECTION_LIMIT:
            hits.append(None if found is None else
                        ((detections[found][0] - change) / SECOND, detections[found][1]))
    for j, (time, _) in enumerate(detections):
        if kinds[j] is None:
            near = j > 0 and time - detections[j - 1][0] <= REPEAT_LIMIT
            kinds[j] = "repeat" if near else "false"
    counted = [(k, trigger) for k, (t, trigger) in zip(kinds, detections) if first < t <= last]
    return hits, counted


def ipc_shifts(run):
    """Relative change in instructions per cycle at each true change, from windows inside phases."""
    levels = []
    for phase in run["log"]["phases"]:
        end = phase["totals"][-1]["time"] if phase["totals"] else phase["begin"]
        inside = [w for w in run["windows"] if w["endUptimeNanoseconds"] <= end and
                  w["endUptimeNanoseconds"] - w["durationNanoseconds"] >= phase["begin"]]
        cycles = sum(w["cycles"] for w in inside)
        levels.append(sum(w["instructions"] for w in inside) / cycles if cycles else None)
    return [abs(b / a - 1) if a and b else None for a, b in itertools.pairwise(levels)]


def memory_pressure(run, first, last):
    """Share of the once-a-second readings with the whole Mac under memory pressure, and the most
    swap in use in MB. NaN for runs recorded without them."""
    inside = [r for r in run["readings"] if first < r["uptimeNanoseconds"] <= last]
    levels = [r["memoryPressureLevel"] for r in inside if r.get("memoryPressureLevel") is not None]
    swap = [r["swapUsedBytes"] for r in inside if r.get("swapUsedBytes") is not None]
    return (float(np.mean(np.array(levels) > 1)) if levels else float("nan"),
            max(swap) / 1e6 if swap else float("nan"))


def measure(run):
    condition = run["run"]["condition"]
    row = {"id": run["run"]["id"], "seed": run["run"]["seed"], "workload": condition["workload"],
           "policy": condition.get("policy"), "budget": condition["budget"],
           "is_repeat": run["run"]["isRepeat"], "disturbed": run["isDisturbed"]}
    first, seconds = run["measuredFrom"], run["measuredSeconds"]
    last = first + seconds * SECOND
    memory = [r["footprintBytes"] for r in run["readings"] if first < r["uptimeNanoseconds"] <= last]
    row["memory_median_mb"] = np.median(memory) / 1e6 if memory else float("nan")
    row["memory_peak_mb"] = max(memory) / 1e6 if memory else float("nan")
    row["pressure_share"], row["swap_peak_mb"] = memory_pressure(run, first, last)
    clock = [(sum(p["totals"][-1]["readings"] for p in run["log"]["phases"] if p["totals"]) * run["log"]["clock"]),
             sum(p["totals"][-1]["cpu"].sum() for p in run["log"]["phases"] if p["totals"])]
    row["clock_share"] = clock[0] / clock[1] if clock[1] else float("nan")
    if not run.get("configuration"):
        return row

    _, errors = window_errors(run)
    row["error"], row["windows_without_truth"] = mean_known(errors), int(np.isnan(errors).sum())
    row["profiler_share"] = run["profilerShare"]
    samples = [s["function"] for w in run["windows"] for s in w["samples"]]
    row["samples"] = len(samples)
    row["unattributed_share"] = samples.count(0) / len(samples) if samples else float("nan")
    changes = [p["begin"] for p in run["log"]["phases"][1:]]
    detections = [(w["endUptimeNanoseconds"], w["change"]) for w in run["windows"] if w.get("change")]
    hits, counted = match_detections(changes, detections, first, last)
    row["changes"] = len(hits)
    row["missed"] = sum(h is None for h in hits)
    row["latencies"] = [h[0] for h in hits if h]
    row["hits_by_counters"] = sum(h is not None and h[1] == "counters" for h in hits)
    for kind in ("false", "repeat"):
        for trigger in ("counters", "stacks"):
            row[f"{kind}_{trigger}"] = counted.count((kind, trigger))
    row["minutes"] = seconds / 60
    row["ipc_shifts"] = [s for s, change in zip(ipc_shifts(run), changes)
                         if s is not None and first <= change <= last]
    return row


def work_rate(run, unit_cost):
    """Work done per second in the measured part of a steady run, at one fixed cost per unit."""
    totals = [t for t in run["log"]["phases"][0]["totals"] if t["time"] >= run["measuredFrom"]]
    if len(totals) < 2:
        return float("nan")
    a, b = totals[0], totals[-1]
    return float((b["units"] - a["units"]) @ unit_cost / (b["time"] - a["time"]))


# Statistics ---------------------------------------------------------------------------------------

def median_interval(values, seed=1):
    """Median with a 95% percentile bootstrap interval."""
    values = np.asarray(values, float)
    if len(values) == 0 or np.isnan(values).any():
        return float("nan"), float("nan"), float("nan")
    picks = np.random.default_rng(seed).choice(values, (RESAMPLES, len(values)))
    low, high = np.percentile(np.median(picks, axis=1), [2.5, 97.5])
    return float(np.median(values)), float(low), float(high)


def sign_flip_p(ratios):
    """Exact two-sided test of paired log ratios: how often random signs give as large a sum."""
    logs = np.log(np.asarray(ratios, float))
    if len(logs) == 0 or np.isnan(logs).any() or len(logs) > 20:
        return float("nan")
    signs = np.array(list(itertools.product((-1, 1), repeat=len(logs))))
    return float((np.abs(signs @ logs) >= abs(logs.sum()) - 1e-12).mean())


def holm(p_values):
    """Holm's correction. Values that could not be computed stay that way."""
    order = sorted((p, i) for i, p in enumerate(p_values) if not np.isnan(p))
    adjusted, highest = [float("nan")] * len(p_values), 0.0
    for rank, (p, i) in enumerate(order):
        highest = max(highest, min(1.0, p * (len(order) - rank)))
        adjusted[i] = highest
    return adjusted


def interpolated_error(points, cost):
    """The baseline's error at a cost, on log scales. NaN outside the costs that were measured."""
    points = sorted(points)
    x, y = np.log([p[0] for p in points]), np.log([p[1] for p in points])
    if len(points) < 2 or not x[0] <= np.log(cost) <= x[-1]:
        return float("nan")
    return float(np.exp(np.interp(np.log(cost), x, y)))


# Results ------------------------------------------------------------------------------------------

class Results:
    def __init__(self, rows):
        self.rows = rows
        cells = defaultdict(dict)
        for row in rows:
            cells[row["workload"], row["policy"], row["budget"]][row["seed"]] = row
        self.cells = dict(cells)

    def cell(self, workload, policy, budget=MIDDLE):
        """Runs of one condition by seed. Empty if it was not run."""
        return self.cells.get((workload, policy, budget), {})

    def pairs(self, workload, policy, other, budget=MIDDLE):
        a, b = self.cell(workload, policy, budget), self.cell(workload, other, budget)
        return [(a[seed], b[seed]) for seed in sorted(a.keys() & b.keys())]

    def cost_mismatch(self, workload, policy, budget=MIDDLE):
        """Median profiler CPU of a policy relative to the baseline's: 0.05 for 5% more."""
        a, b = (list(self.cell(workload, p, budget).values()) for p in (policy, BASE))
        if not a or not b:
            return float("nan")
        return float(np.median([r["profiler_share"] for r in a]) / np.median([r["profiler_share"] for r in b]) - 1)

    def compare(self, workload, policy, other):
        """Error of a policy relative to another on the same seeds, at the middle budget."""
        pairs = self.pairs(workload, policy, other)
        ratios = [a["error"] / b["error"] for a, b in pairs]
        mismatch = self.cost_mismatch(workload, policy)
        adjusted = other == BASE and policy == METHOD and workload in ("S1", "S4") and abs(mismatch) > 0.05
        if adjusted:
            ratios = []
            for a, _ in pairs:
                points = [(row["profiler_share"], row["error"]) for (w, p, _), cell in self.cells.items()
                          if (w, p) == (workload, BASE) for row in [cell.get(a["seed"])] if row]
                ratios.append(a["error"] / interpolated_error(points, a["profiler_share"]))
        median, low, high = median_interval([r - 1 for r in ratios])
        return {"workload": workload, "policy": policy, "compared_with": other, "pairs": len(ratios),
                "median_difference": median, "ci_low": low, "ci_high": high, "p": sign_flip_p(ratios),
                "cost_mismatch": mismatch, "adjusted_for_cost": adjusted}


def summary_rows(results):
    table = []
    for (workload, policy, budget), cell in sorted(results.cells.items(), key=lambda x: str(x[0])):
        rows = list(cell.values())
        if policy is None:
            continue
        latencies = [x for r in rows for x in r["latencies"]]
        changes, minutes = sum(r["changes"] for r in rows), sum(r["minutes"] for r in rows)
        table.append({
            "workload": workload, "policy": policy, "budget": budget, "runs": len(rows),
            "error_median": np.median([r["error"] for r in rows]),
            "profiler_cpu_percent": 100 * np.median([r["profiler_share"] for r in rows]),
            "samples_per_run": np.median([r["samples"] for r in rows]),
            "unattributed_percent": 100 * np.median([r["unattributed_share"] for r in rows]),
            "true_changes": changes,
            "missed_percent": 100 * sum(r["missed"] for r in rows) / changes if changes else float("nan"),
            "hits_by_counters": sum(r["hits_by_counters"] for r in rows),
            "latency_median_s": np.median(latencies) if latencies else float("nan"),
            "latency_p95_s": np.percentile(latencies, 95) if latencies else float("nan"),
            "false_counters_per_min": sum(r["false_counters"] for r in rows) / minutes,
            "false_stacks_per_min": sum(r["false_stacks"] for r in rows) / minutes,
            "repeats_per_min": sum(r["repeat_counters"] + r["repeat_stacks"] for r in rows) / minutes,
            "memory_median_mb": np.median([r["memory_median_mb"] for r in rows]),
            "memory_peak_mb": max(r["memory_peak_mb"] for r in rows),
            "windows_without_truth": sum(r["windows_without_truth"] for r in rows),
            "disturbed_runs": sum(r["disturbed"] for r in rows)})
    return table


def pressure_rows(results):
    """The state of the Mac for each condition. It decides nothing."""
    table = []
    for (workload, policy, budget), cell in sorted(results.cells.items(), key=lambda x: str(x[0])):
        known = [r for r in cell.values() if not np.isnan(r["pressure_share"])]
        if known:
            table.append({"workload": workload, "policy": policy or "not sampled", "budget": budget,
                          "runs": len(cell), "runs_with_readings": len(known),
                          "runs_under_pressure": sum(r["pressure_share"] > 0 for r in known),
                          "time_under_pressure_percent": 100 * np.mean([r["pressure_share"] for r in known]),
                          "swap_peak_mb": np.nanmax([r["swap_peak_mb"] for r in known])})
    return table


def visibility_rows(results):
    table = []
    for workload in WORKLOADS:
        shifts = [s for r in results.rows if r["workload"] == workload and r["policy"] for s in r["ipc_shifts"]]
        if shifts:
            table.append({"workload": workload, "changes_in_all_runs": len(shifts),
                          "moved_over_20_percent": np.mean(np.array(shifts) > VISIBLE),
                          "median_shift": np.median(shifts)})
    return table


def slowdown_rows(runs):
    """Work per second on S3 with sampling at the middle budget, relative to the same seed without."""
    plain = {r["run"]["seed"]: r for r in runs
             if r["run"]["condition"]["workload"] == "S3" and not r["run"]["condition"].get("policy")}
    if not plain:
        return []
    unit_cost = np.median([r["log"]["unit"] for r in plain.values()], axis=0)
    table = []
    for policy in (WINDOW, BASE, ABLATION, METHOD):
        slowdowns = []
        for run in runs:
            c = run["run"]["condition"]
            other = plain.get(run["run"]["seed"])
            if (c["workload"], c.get("policy"), c["budget"]) == ("S3", policy, MIDDLE) and other:
                slowdowns.append(1 - work_rate(run, unit_cost) / work_rate(other, unit_cost))
        if slowdowns:
            median, low, high = median_interval(slowdowns)
            table.append({"policy": policy, "pairs": len(slowdowns), "median_slowdown": median,
                          "ci_low": low, "ci_high": high})
    return table


def verdict(known, met):
    return "not decided" if not known else "met" if met else "NOT MET"


def criteria_rows(results, slowdown, runs_expected=10):
    table = []

    def add(name, known, met, detail):
        table.append({"criterion": name, "result": verdict(known, met), "detail": detail})

    both = [results.compare(w, METHOD, BASE) for w in ("S1", "S4")]
    known = all(not np.isnan(c["median_difference"]) for c in both)
    add("H1: error at least 10% lower on S1 and S4, interval below zero", known,
        known and all(c["median_difference"] <= -0.10 and c["ci_high"] < 0 for c in both),
        "; ".join(describe(c) for c in both))
    for workload in ("S2", "S3"):
        c = results.compare(workload, METHOD, BASE)
        known = not np.isnan(c["median_difference"])
        add(f"No serious harm on {workload}: error at most 10% higher", known, known and c["median_difference"] <= 0.10, describe(c))
    shares = [r["profiler_share"] for r in results.cell("S4", METHOD).values()]
    add("Profiler overhead on S4 at most 2% of one core", bool(shares), bool(shares) and np.median(shares) <= 0.02,
        f"median {100 * np.median(shares):.3f}%" if shares else "")
    s = next((r for r in slowdown if r["policy"] == METHOD), None)
    known = s is not None and not np.isnan(s["median_slowdown"])
    add("Target slowdown on S3 at most 2%", known, known and s["median_slowdown"] <= 0.02,
        f"median {100 * s['median_slowdown']:.2f}% ({100 * s['ci_low']:.2f} to {100 * s['ci_high']:.2f})" if known else "")
    short = [c for c in both if c["pairs"] < runs_expected]
    if short:
        table[0]["detail"] += f". Fewer than {runs_expected} pairs, so this is not the planned test"
    return table


def describe(c):
    if not c["pairs"]:
        return f"{c['workload']}: not run"
    if np.isnan(c["median_difference"]):
        return f"{c['workload']}: cost differs by {100 * c['cost_mismatch']:+.1f}% and the baseline's other budgets do not cover it"
    text = f"{c['workload']} {100 * c['median_difference']:+.1f}% ({100 * c['ci_low']:+.1f} to {100 * c['ci_high']:+.1f}), {c['pairs']} pairs"
    if c["adjusted_for_cost"]:
        return text + f", adjusted for a cost difference of {100 * c['cost_mismatch']:+.1f}%"
    return text + f", cost {100 * c['cost_mismatch']:+.1f}%"


def comparison_rows(results):
    """H1 first and on its own. Everything else is supporting evidence, with Holm's correction."""
    primary = [results.compare(w, METHOD, BASE) for w in ("S1", "S4")]
    others = [results.compare(w, METHOD, ABLATION) for w in ("S1", "S4")]          # H2
    others += [results.compare(w, METHOD, BASE) for w in ("S2", "S3")]
    others += [results.compare(w, METHOD, WINDOW) for w in WORKLOADS]
    for row in primary:
        row["role"], row["p_holm"] = "H1", float("nan")
    for i, (row, p) in enumerate(zip(others, holm([r["p"] for r in others]))):
        row["role"], row["p_holm"] = "H2" if i < 2 else "supporting", p
    return [r for r in primary + others if r["pairs"]]


# The one-hour run (L1) ----------------------------------------------------------------------------

def sustained_rows(run, stretch=600):
    """Error, cost, disturbed seconds and memory in every 10 minutes of the run."""
    first, table = run["measuredFrom"], []
    ends, errors = window_errors(run)
    windows = [w for w in run["windows"] if w["endUptimeNanoseconds"] > first]
    window_ends = np.array([w["endUptimeNanoseconds"] for w in windows])
    cpu = np.array([w["profilerNanoseconds"] for w in windows], float)
    wall = np.array([w["durationNanoseconds"] for w in windows], float)
    for start in range(0, run["measuredSeconds"], stretch):
        low, high = first + start * SECOND, first + (start + stretch) * SECOND
        inside = (window_ends > low) & (window_ends <= high)
        table.append({
            "minutes": f"{start // 60} to {(start + stretch) // 60}",
            "error": mean_known(errors[(ends > low) & (ends <= high)]),
            "profiler_cpu_percent": 100 * cpu[inside].sum() / wall[inside].sum() if inside.any() else float("nan"),
            "disturbed_seconds": sum(x < 0.9 for x in run["targetShares"][start:start + stretch]),
            "memory_median_mb": median_memory(run, start, start + stretch),
            "time_under_pressure_percent": 100 * memory_pressure(run, low, high)[0]})
    return table


def median_memory(run, start, stop):
    first = run["measuredFrom"]
    values = [r["footprintBytes"] for r in run["readings"]
              if first + start * SECOND < r["uptimeNanoseconds"] <= first + stop * SECOND]
    return float(np.median(values)) / 1e6 if values else float("nan")


def memory_growth(run):
    """Median memory of the last 10 minutes minus that of minutes 5 to 15, in MB."""
    if run["measuredSeconds"] < 3600:
        return float("nan")
    return median_memory(run, run["measuredSeconds"] - 600, run["measuredSeconds"]) - median_memory(run, 300, 900)


# Process counters (C1 and H3) ---------------------------------------------------------------------

ROUND = 0.05                      # seconds between two readings of a process
SPLIT_LIMITS = (1 / 5.0, 1 / ROUND)


def read_bursts(directory, seed):
    """Readings [rounds, processes] and the bursts each process logged."""
    rounds = [json.loads(x) for x in (directory / f"C1-{seed}.reads.jsonl").read_text().splitlines()]
    times = np.array([x["uptimeNanoseconds"] for x in rounds], float) / 1e9
    cpu = np.array([x["cpuNanoseconds"] for x in rounds], float) / 1e9
    events = defaultdict(list)
    text = (directory / f"C1-{seed}.log").read_text()
    for line in text[:text.rfind("\n") + 1].splitlines():
        event, number, time, used = line.split()
        if event != "process":
            events[int(number)].append((event, int(time) / 1e9, int(used) / 1e9))
    return times, cpu, events


def true_cpu(events, end):
    """CPU time over time as logged: corners of a line that rises in bursts and is flat in between.

    A burst that was still going at the end is assumed to go on at the pace of the others."""
    if not events:
        return [0.0], [0.0]
    done = [(b[1] - a[1], b[2] - a[2]) for a, b in itertools.pairwise(events) if a[0] == "burst"]
    pace = sum(c for _, c in done) / sum(t for t, _ in done) if done else 1.0
    x, y = [e[1] for e in events], [e[2] for e in events]
    if events[-1][0] == "burst" and end > x[-1]:
        x.append(end)
        y.append(y[-1] + pace * (end - x[-2]))
    return x, y


def split_reads(times, cpu, reads_per_second):
    """Which readings the square-root split would have taken: the rule of ../sim/allocation_sim.py,
    with equal cost for every process. It sees only the readings it takes."""
    sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "sim"))
    from allocation_sim import rate_for_budget
    rounds, n = times.shape
    cost, budget = np.ones(n), n * reads_per_second
    taken = np.zeros((rounds, n), bool)
    taken[0] = True
    last = np.zeros(n, int)
    before, length = np.full(n, np.nan), np.full(n, np.nan)
    variation, credit = np.full(n, 0.05), np.zeros(n)
    rate = rate_for_budget(np.ones(n), cost, budget, *SPLIT_LIMITS)
    for k in range(1, rounds):
        credit += rate * ROUND
        due = np.flatnonzero((credit >= 1 - 1e-9) | ((k - last) * ROUND >= 1 / SPLIT_LIMITS[0]))
        credit[due] = np.maximum(credit[due] - 1, 0) % 1
        taken[k, due] = True
        d = times[k, due] - times[last[due], due]
        mean = (cpu[k, due] - cpu[last[due], due]) / d
        known = ~np.isnan(before[due])
        j = due[known]
        seen = 3 * (mean[known] - before[j]) ** 2 / (d[known] + length[j])
        variation[j] += (1 - np.exp(-d[known] / 10)) * (seen - variation[j])
        before[due], length[due], last[due] = mean, d, k
        if k % 20 == 0:
            rate = rate_for_budget(np.sqrt(variation) + 1e-6, cost, budget, *SPLIT_LIMITS)
    return taken


def counter_error(times, cpu, events, taken, warm_up=10.0):
    """Mean absolute error of the CPU rate in 50 ms steps, one core being 1."""
    start, end = times[0].max() + warm_up, times[-1].min()
    grid = np.arange(start, end, ROUND)
    errors = []
    for i in range(times.shape[1]):
        # A policy that skipped the last round still needs an estimate up to the end.
        use = taken[:, i].copy()
        use[-1] = True
        estimate = np.diff(np.interp(grid, times[use, i], cpu[use, i])) / ROUND
        truth = np.diff(np.interp(grid, *true_cpu(events.get(i, []), end))) / ROUND
        errors.append(np.abs(estimate - truth).mean())
    return float(np.mean(errors))


def counter_rows(directory):
    table = []
    for marker in sorted(directory.glob("C1-*.quiet.json")):
        seed = int(marker.name.split("-")[1].split(".")[0])
        times, cpu, events = read_bursts(directory, seed)
        every = np.arange(len(times))[:, None]
        policies = {f"every {round(1000 * ROUND * step)} ms": np.broadcast_to(every % step == 0, times.shape)
                    for step in (1, 2, 20)}
        policies["square-root split"] = split_reads(times, cpu, 1 / (2 * ROUND))
        seconds = times[-1].min() - times[0].max()
        errors = {name: counter_error(times, cpu, events, taken) for name, taken in policies.items()}
        for name, taken in policies.items():
            table.append({"seed": seed, "policy": name, "reads_per_process_per_s": taken[1:].sum() / times.shape[1] / seconds,
                          "error": errors[name], "relative_to_100_ms": errors[name] / errors["every 100 ms"] - 1})
    return table


def secondary_report(data, out):
    """L1, C1 and H3. Returns the criteria they decide and the text for the report."""
    criteria, text = [], []
    runs = read_stage(data / "sustained", True) if (data / "sustained").is_dir() else []
    growth = memory_growth(runs[0]) if runs else float("nan")
    known = not np.isnan(growth)
    criteria.append({"criterion": "Sustained run (L1): memory grows by at most 1 MB", "result": verdict(known, known and growth <= 1),
                     "detail": f"{growth:+.2f} MB, one run" if known else ""})
    if runs:
        text += ["## One-hour run (L1)\n", write_table(out, "sustained", sustained_rows(runs[0]))]
    path = data / "counter-cost" / "cost.json"
    cost = json.loads(path.read_text()) if path.exists() else None
    share = cost["readingNanoseconds"] / cost["wallNanoseconds"] if cost else float("nan")
    criteria.append({"criterion": "H3: reading all process counters at 10 Hz costs less than 0.5% of one core",
                     "result": verdict(cost is not None, share < 0.005),
                     "detail": f"{100 * share:.2f}% for {cost['processes']:.0f} processes, and "
                               f"{100 * cost['listingNanoseconds'] / cost['wallNanoseconds']:.2f}% for listing them" if cost else ""})
    if (data / "bursts").is_dir():
        text += ["## Process counters (C1)\n", write_table(out, "counters", counter_rows(data / "bursts")) or "No data.\n"]
    return criteria, text


# Output -------------------------------------------------------------------------------------------

def cell_text(value):
    if isinstance(value, (bool, np.bool_)):
        return "yes" if value else "no"
    if isinstance(value, (float, np.floating)):
        return "" if np.isnan(value) else f"{value:.4g}"
    return "" if value is None else str(value)


def write_table(out, name, rows):
    if not rows:
        return ""
    with open(out / f"{name}.csv", "w", newline="") as file:
        writer = csv.DictWriter(file, list(rows[0]))
        writer.writeheader()
        writer.writerows(rows)
    keys = list(rows[0])
    lines = ["| " + " | ".join(k.replace("_", " ") for k in keys) + " |", "| " + " | ".join("---" for _ in keys) + " |"]
    lines += ["| " + " | ".join(cell_text(r[k]) for k in keys) + " |" for r in rows]
    return "\n".join(lines) + "\n"


def draw_cost_curve(out, results):
    """Error against measured cost for the baseline and the method on S1 and S4."""
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    figure, axes = plt.subplots(1, 2, figsize=(9, 3.8), sharey=True)
    drawn = False
    for axis, workload in zip(axes, ("S1", "S4")):
        for policy, label, color, marker in ((BASE, "Fixed rate, change detection", "#5b6472", "o"),
                                             (METHOD, "Adaptive, counter trigger", "#0b6bcb", "s")):
            points = []
            for (w, p, _), cell in results.cells.items():
                if (w, p) == (workload, policy) and cell:
                    rows = list(cell.values())
                    points.append((100 * np.median([r["profiler_share"] for r in rows]),
                                   *median_interval([r["error"] for r in rows])))
            if points:
                x, y, low, high = np.array(sorted(points)).T
                axis.errorbar(x, y, [y - low, high - y], label=label, color=color, marker=marker, capsize=3)
                drawn = True
        axis.set(title=workload, xlabel="Profiler CPU, % of one core")
        axis.set_xlim(left=0)
        axis.grid(alpha=0.3)
    axes[0].set_ylabel("Profile error (L1, lower is better)")
    axes[0].set_ylim(bottom=0)
    if drawn:
        axes[0].legend(frameon=False)
        figure.tight_layout()
        figure.savefig(out / "error-against-cost.png", dpi=200)
    plt.close(figure)
    return drawn


def report(out, runs, title, data=None):
    out.mkdir(parents=True, exist_ok=True)
    rows = [measure(run) for run in runs]
    results = Results(rows)
    slowdown = slowdown_rows(runs)
    criteria, secondary = secondary_report(data, out) if data else ([], [])
    text = [f"# {title}\n", f"{len(runs)} runs, {sum(r['disturbed'] for r in rows)} of them disturbed.\n"]
    for heading, name, table in (
        ("Success criteria", "criteria", criteria_rows(results, slowdown) + criteria),
        ("Comparisons at the middle budget", "comparisons", comparison_rows(results)),
        ("Every condition", "conditions", summary_rows(results)),
        ("Changes visible in instructions per cycle", "visibility", visibility_rows(results)),
        ("Target slowdown", "slowdown", slowdown),
        ("Memory pressure on the Mac (decides nothing)", "pressure", pressure_rows(results)),
    ):
        text += [f"## {heading}\n", write_table(out, name, table) or "No data.\n"]
    text += secondary
    plain = [{k: v for k, v in r.items() if k not in ("latencies", "ipc_shifts")} for r in rows if r["policy"]]
    write_table(out, "runs", plain)
    listed = [r["id"] for r in rows if r["disturbed"]]
    text += ["## Disturbed runs\n", ("\n".join(f"- {x}" for x in listed) or "None.") + "\n"]
    slow_clock = [r["id"] for r in rows if r["clock_share"] >= 0.01]
    if slow_clock:
        text += ["## Runs where reading the clock took 1% or more\n", "\n".join(f"- {x}" for x in slow_clock) + "\n"]
    if draw_cost_curve(out, results):
        text.append("![Error against cost](error-against-cost.png)\n")
    (out / "results.md").write_text("\n".join(text))
    return results


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("data", type=Path)
    ap.add_argument("--out", type=Path, required=True)
    ap.add_argument("--stages", nargs="+", default=["first", "second"])
    a = ap.parse_args()
    for first_attempts, name, title in ((False, "main", "Results"),
                                        (True, "first-attempts", "Results with every first attempt")):
        runs = [r for s in a.stages if (a.data / s).is_dir() for r in read_stage(a.data / s, first_attempts)]
        if not runs:
            sys.exit(f"No runs of {', '.join(a.stages)} in {a.data}")
        report(a.out / name, runs, title, a.data)
    print((a.out / "main" / "results.md").read_text())


if __name__ == "__main__":
    main()
