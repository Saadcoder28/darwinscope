#!/usr/bin/env python3
"""Compares Time Profiler and DarwinScope with what workload S4 logged about itself.

Follows sections 5 and 6 of ../native-tools-plan.md. Experiments/README.md describes the data.

    python3 compare_native.py <directory of the stage> --out <directory>

Needs NumPy. Reads the data and changes nothing in it.
"""
import argparse
import json
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

import numpy as np

from analyze import METHOD, SECOND, cell_text, read_run, write_table

MILLISECOND = SECOND // 1000
TOOL, FIXED, ADAPTIVE, NONE = "Time Profiler", "DarwinScope, fixed rate", "DarwinScope, adaptive", "no profiler"
CONDITIONS = [TOOL, FIXED, ADAPTIVE, NONE]


# Reading ------------------------------------------------------------------------------------------

def read_export(path, functions):
    """Time, weight and function of every sample in an export from xctrace.

    Times count from an unknown start. A function is the position of the nearest timed function on
    the stack, or len(functions) if there is none. An element that occurs again is written once and
    then referred to by its ID."""
    position = {name: i for i, name in enumerate(functions)}
    known, times, weights, found = {}, [], [], []
    nearest = {}    # by backtrace

    def resolve(element):
        return known[element.get("ref")] if element.get("ref") else element

    for _, element in ET.iterparse(path):
        if element.get("id"):
            known[element.get("id")] = element
        if element.tag != "row":
            continue
        cells = {cell.tag: resolve(cell) for cell in element}
        times.append(int(cells["sample-time"].text))
        weights.append(int(cells["weight"].text))
        stack = cells.get("tagged-backtrace")
        if stack is None:
            found.append(len(functions))
            continue
        if stack.get("id") not in nearest:
            # The innermost function comes first.
            names = (resolve(frame).get("name") for frame in stack.iter("frame"))
            nearest[stack.get("id")] = next((position[n] for n in names if n in position), len(functions))
        found.append(nearest[stack.get("id")])
    return np.array(times), np.array(weights, float), np.array(found)


def condition_name(run):
    condition = run["run"]["condition"]
    if condition.get("tool") == "time-profiler":
        return TOOL
    return {METHOD: ADAPTIVE, "fixed-segments": FIXED, None: NONE}[condition.get("policy")]


def is_usable(run):
    """The same rule as the runner's. It looks at no share."""
    tool = run.get("tool")
    return not run["isDisturbed"] and (tool is None or (
        tool["coversMeasuredPart"] and tool.get("samples", 0) >= 0.9 * tool.get("expectedSamples", 0)))


def read_stage(directory):
    """One run per planned run: the repeat if there is one. Skips JSON files without a log."""
    runs = {}
    # By length, so that a repeat comes after the run it replaces.
    for path in sorted(directory.glob("*.json"), key=lambda p: (len(p.name), p.name)):
        if path.with_suffix(".log").exists():
            runs[path.name[:-len(".json")].removesuffix("-repeat")] = path
    return [(path, read_run(path)) for path in runs.values()]


# The program's own account ------------------------------------------------------------------------

def stretches(log, field):
    """Start, end and amount per function between one total in the log and the next."""
    found = []
    for phase in log["phases"]:
        time, amount = phase["begin"], np.zeros(len(log["functions"]))
        for total in phase["totals"]:
            found.append((time, total["time"], total[field] - amount))
            time, amount = total["time"], total[field]
    return found


def amount_between(log, field, start, stop):
    """Amount per function in a period. Stretches that reach beyond it count in proportion."""
    amount = np.zeros(len(log["functions"]))
    for a, b, change in stretches(log, field):
        inside = min(b, stop) - max(a, start)
        if inside > 0:
            amount += change * inside / (b - a)
    return amount


def shares(amounts):
    return amounts / amounts.sum()


def recording_start(times, found, log, notified):
    """Uptime at which the export's times are zero.

    xctrace does not say, and its notification comes late. So this tries every millisecond within
    2 s of it and keeps the one at which the samples fit the log best, stretch by stretch."""
    parts = [(a, b, np.append(shares(cpu), 0)) for a, b, cpu in stretches(log, "cpu") if cpu.sum() > 0]
    counts = np.zeros((len(times) + 1, len(log["functions"]) + 1))
    counts[np.arange(1, len(times) + 1), found] = 1
    counts = counts.cumsum(0)
    begins, ends = np.array([p[0] for p in parts]), np.array([p[1] for p in parts])
    truth = np.array([p[2] for p in parts])

    def misfit(start):
        seen = counts[np.searchsorted(times, ends - start)] - counts[np.searchsorted(times, begins - start)]
        n = seen.sum(1, keepdims=True)
        return np.abs(seen - n * truth).sum() / max(n.sum(), 1)

    return min((notified + ms * MILLISECOND for ms in range(-2000, 2001)), key=misfit)


# Metrics of one run -------------------------------------------------------------------------------

def measure(path, run, cores):
    log, start = run["log"], run["measuredFrom"]
    stop = start + run["measuredSeconds"] * SECOND
    n = len(log["functions"])
    name = condition_name(run)
    row = {"seed": run["run"]["seed"], "condition": name, "usable": is_usable(run)}
    truth = np.append(shares(amount_between(log, "cpu", start, stop)), 0)

    if name == TOOL:
        times, weights, found = read_export(str(path)[:-len(".json")] + ".time-profile.xml", log["functions"])
        notified = run["tool"]["recordingStartedAt"]
        zero = recording_start(times, found, log, notified)
        row["start_offset_ms"] = (zero - notified) / MILLISECOND
        inside = (times + zero >= start) & (times + zero < stop)
        amounts = np.bincount(found[inside], weights[inside], n + 1)
        row["samples"] = int(inside.sum())
        # How much the result depends on finding the start.
        inside = (times + notified >= start) & (times + notified < stop)
        plain = shares(np.bincount(found[inside], weights[inside], n + 1))
        row["error_at_notification"] = float(np.abs(plain - truth).sum())
    elif name != NONE:
        order = [log["functions"].index(f) if f in log["functions"] else n for f in run["functions"]]
        taken = np.array([order[s["function"]] for w in run["windows"] for s in w["samples"]
                          if start <= s["uptimeNanoseconds"] < stop], int)
        row["samples"] = len(taken)
        amounts = np.bincount(taken, minlength=n + 1).astype(float)
        if name == ADAPTIVE:
            ends = np.array([w["endUptimeNanoseconds"] for w in run["windows"]])
            amounts = np.zeros(n + 1)
            for source, share in enumerate(run["estimates"][(ends > start) & (ends <= stop)].mean(0)):
                amounts[order[source]] += share
    if name != NONE:
        difference = shares(amounts) - truth
        worst = int(np.argmax(np.abs(difference[:n])))
        row["error"] = float(np.abs(difference).sum())
        row["largest_difference_points"] = 100 * float(difference[worst])
        row["function"] = log["functions"][worst]
        row["unattributed_percent"] = 100 * float(shares(amounts)[n])

    row["profiler_cpu_percent"] = 100 * profiler_share(run, start, stop)
    loads = [r["systemLoad"] for r in run["readings"] if start < r["uptimeNanoseconds"] <= stop]
    row["system_cores"] = cores * float(np.mean(loads)) if loads else float("nan")
    row["units"] = amount_between(log, "units", start, stop)
    row["unit_ns"] = log["unit"]
    return row


def profiler_share(run, start, stop):
    """CPU time of the profiler over wall time. For xctrace only its own process, while recording."""
    if not run.get("tool"):
        return run.get("profilerShare") or float("nan")
    inside = [p for p in run["tool"]["cpu"] if start <= p["uptimeNanoseconds"] <= stop]
    if len(inside) < 2:
        return float("nan")
    a, b = inside[0], inside[-1]
    return (b["cpuNanoseconds"] - a["cpuNanoseconds"]) / (b["uptimeNanoseconds"] - a["uptimeNanoseconds"])


def add_comparisons(rows):
    """Slowdown and extra system load against the run without a profiler on the same seed."""
    plain = {r["seed"]: r for r in rows if r["condition"] == NONE and r["usable"]}
    for row in rows:
        other = plain.get(row["seed"])
        if other is None or row is other:
            continue
        # The same cost per unit on both sides, so that only the amount of work counts.
        row["slowdown_percent"] = 100 * (1 - row["units"] @ other["unit_ns"] / (other["units"] @ other["unit_ns"]))
        row["extra_system_cores"] = row["system_cores"] - other["system_cores"]


# Output -------------------------------------------------------------------------------------------

METRICS = ["error", "error_at_notification", "largest_difference_points", "unattributed_percent", "samples",
           "slowdown_percent", "profiler_cpu_percent", "extra_system_cores", "start_offset_ms"]


def summary_rows(rows):
    table = []
    for condition in CONDITIONS:
        cell = [r for r in rows if r["condition"] == condition and r["usable"]]
        line = {"condition": condition, "runs": len(cell)}
        for metric in METRICS:
            values = [r[metric] for r in cell if metric in r and not np.isnan(r[metric])]
            line[metric] = f"{np.median(values):.4g} ({min(values):.4g} to {max(values):.4g})" if values else ""
        table.append(line)
    return table


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("data", type=Path)
    parser.add_argument("--out", type=Path, required=True)
    arguments = parser.parse_args()
    sessions = [json.loads(p.read_text()) for p in sorted(arguments.data.glob("session-*.json"))]
    if len({(s["commit"], s["macOS"]) for s in sessions}) != 1:
        sys.exit("The runs do not all come from one build and one macOS version.")
    rows = [measure(path, run, int(sessions[0]["hw.physicalcpu"])) for path, run in read_stage(arguments.data)]
    rows.sort(key=lambda r: (r["seed"], CONDITIONS.index(r["condition"])))
    add_comparisons(rows)
    arguments.out.mkdir(parents=True, exist_ok=True)
    table = summary_rows(rows)
    columns = ["seed", "condition", "usable", "function"] + METRICS
    write_table(arguments.out, "native-runs", [{c: r.get(c, "") for c in columns} for r in rows])
    write_table(arguments.out, "native-summary", table)
    print("Median and range over the usable runs\n")
    for line in table:
        print("\n".join(f"{k}: {cell_text(v)}" for k, v in line.items() if v != ""), end="\n\n")


if __name__ == "__main__":
    main()
