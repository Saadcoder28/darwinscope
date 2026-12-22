"""Expected outcome of the planned experiment, from the synthetic model in stack_sim.py.

NOT a macOS measurement. One simulated thread stands for one 2-minute run. Uses what the
pre-pilot checks measured on the Mac: the share of phase changes hidden from the counters, the
number of functions, and about 790 samples per second when 1000 are asked for.

The minimum rate of the adaptive policies is a share of the budget. Choose it with one seed and
judge it with another:

    python3 expected_outcome.py --seed 61000 --budgets 50 --shares 0.2 0.4 0.6 0.8
    python3 expected_outcome.py --seed 70000 --budgets 25 50 100 --shares 0 0.5

A share of 0 stands for the first design, a minimum of 10 samples per second at every budget.
"""
import argparse
from multiprocessing import Pool

import numpy as np
import stack_sim as s

BASE, ABLATION, METHOD = "fixed, segments", "target, stacks only", "target, counters"
WORKLOADS = {"S1": (20, 0.0, s.MIXED), "S2": (20, 1.0, s.MIXED),
             "S3": (20, 0.0, s.ALIKE), "S4": (5, 0.39, s.MIXED)}


def chance_of_meeting_target(ratio, rng):
    """Repeats the experiment: 10 runs, median at least 10% lower, 95% interval below zero."""
    met = 0
    for _ in range(1000):
        runs = rng.choice(ratio, 10)
        medians = np.median(rng.choice(runs, (500, 10)), axis=1)
        met += np.median(runs) <= 0.9 and np.percentile(medians, 97.5) < 1
    return met / 1000


def cell(job):
    name, budget, shares, runs, seed = job
    s.K, hidden, kind = WORKLOADS[name]
    s.FMAX, s.BUDGET, s.FMIN = 790.0, budget, 10.0
    load = s.workload(np.random.default_rng(seed), kind, runs, hidden)
    base, _ = s.run(*load, BASE, s.calibrate(kind, hidden, BASE, 60), seed + 1000, per_thread=True)
    rows = []
    for share in shares:
        s.FMIN = share * budget or 10.0
        for policy in (ABLATION, METHOD):
            knob = s.calibrate(kind, hidden, policy, 60)
            error, spent = s.run(*load, policy, knob, seed + 1000, per_thread=True)
            ratio = error / base
            chance = chance_of_meeting_target(ratio, np.random.default_rng(7))
            rows.append(f'{name},{budget:.0f},{s.FMIN:.1f},"{policy}",{np.median(ratio):.3f},'
                        f"{(ratio < 1).mean():.2f},{chance:.2f},{spent:.1f}")
    return rows


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=300)
    ap.add_argument("--seed", type=int, default=70000)
    ap.add_argument("--budgets", type=float, nargs="+", default=[25, 50, 100])
    ap.add_argument("--shares", type=float, nargs="+", default=[0, 0.5])
    a = ap.parse_args()
    print("workload,budget_samples_per_s,minimum_rate,policy,median_ratio_vs_baseline,"
          "share_of_runs_better,chance_10_runs_meet_target,samples_per_s")
    with Pool() as pool:
        jobs = [(w, b, a.shares, a.runs, a.seed) for w in WORKLOADS for b in a.budgets]
        for rows in pool.imap(cell, jobs):
            print("\n".join(rows), flush=True)


if __name__ == "__main__":
    main()
