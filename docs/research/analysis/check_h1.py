#!/usr/bin/env python3
"""Recomputes the primary result (H1) from the raw files, as a check on analyze.py.

    python3 check_h1.py <data directory>

Shares no code with analyze.py and needs only the standard library.
"""
import json
import math
import statistics
import sys
from bisect import bisect_right
from pathlib import Path

METHOD, BASE = "target-counters", "fixed-segments"
SEEDS = range(1001, 1011)


def phases(log):
    """Start and CPU time per function of every phase, from the workload's own log."""
    names, found = [], []
    for line in log.read_text().splitlines():
        event, *fields = line.split()
        if event == "functions":
            names = fields
        elif event == "begin":
            found.append([int(fields[1]), None])
        elif event in ("total", "end") and len(fields) == 2 * len(names) + 3:
            found[-1][1] = dict(zip(names, map(float, fields[2:2 + len(names)])))
    return found


def error_and_cost(path):
    run, stem = json.loads(path.read_text()), str(path)[:-len(".json")]
    truth = phases(Path(stem + ".log"))
    begins = [begin for begin, _ in truth]
    start = run["measuredFrom"]
    stop = start + run["measuredSeconds"] * 10**9
    errors = []
    with open(stem + ".windows.jsonl") as windows, open(stem + ".estimates.jsonl") as estimates:
        for window, line in zip(windows, estimates, strict=True):
            end = json.loads(window)["endUptimeNanoseconds"]
            if not start < end <= stop:
                continue
            cpu = truth[bisect_right(begins, end) - 1][1]
            if not cpu or not sum(cpu.values()):
                continue
            estimate = json.loads(line)
            if not sum(estimate):    # no sample yet: assume equal shares
                estimate = [0] + [1 / len(cpu)] * len(cpu)
            total = sum(cpu.values())
            errors.append(sum(abs(share - cpu.get(name, 0) / total)
                              for name, share in zip(run["functions"], estimate)))
    return statistics.fmean(errors), run["profilerShare"]


def at_cost(points, cost):
    """The baseline's error at a cost, on log scales between its budgets."""
    for (cost1, error1), (cost2, error2) in zip(points, points[1:]):
        if cost1 <= cost <= cost2:
            part = math.log(cost / cost1) / math.log(cost2 / cost1)
            return error1 * (error2 / error1) ** part
    sys.exit("The cost lies outside the baseline's budgets.")


def main():
    data = Path(sys.argv[1])
    runs = {}
    for stage in ("first", "second"):
        for path in data.glob(f"{stage}/{stage}-*.json"):
            if path.stem.endswith("-unsampled"):
                continue
            plan = json.loads(path.read_text())["run"]
            condition = plan["condition"]
            if condition["workload"] in ("S1", "S4") and condition["policy"] in (METHOD, BASE):
                key = condition["workload"], condition["policy"], condition["budget"], plan["seed"]
                runs[key] = error_and_cost(path)
    for workload in ("S1", "S4"):
        plain, equal = [], []
        for seed in SEEDS:
            error, cost = runs[workload, METHOD, 50, seed]
            points = sorted(runs[workload, BASE, budget, seed][::-1] for budget in (25, 50, 100))
            plain.append(error / runs[workload, BASE, 50, seed][0] - 1)
            equal.append(error / at_cost(points, cost) - 1)
        for name, changes in (("as measured", plain), ("at equal cost", equal)):
            print(f"{workload} {name}: median {statistics.median(changes):+.1%}, "
                  f"lower error in {sum(c < 0 for c in changes)} of {len(changes)}")


if __name__ == "__main__":
    main()
