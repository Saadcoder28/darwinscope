#!/usr/bin/env python3
"""Synthetic check of sampling policies for cumulative CPU counters.

NOT a macOS measurement. All signals and costs are made up; the only purpose
is to test the algebra and expose failure modes before building the engine.

Each process has a CPU rate x_i(t) on a 10 ms grid. A sample reads the
cumulative integral, so a policy reconstructs x_i as its exact mean between
consecutive samples. Error is time-averaged squared error over all processes.
All policies get the same budget: cost units spent per second.

Usage: python3 allocation_sim.py [--seeds 20]
"""
import argparse
import numpy as np

DT = 0.01            # ground-truth grid, seconds
T = 300.0            # seconds per run
TICK = 0.05          # scheduler tick, also the shortest interval
DMAX = 5.0           # longest interval: the exploration floor
WARM = 20.0          # seconds excluded from scoring


def make_signals(rng, scenario, n):
    """Return rates [n, steps] and per-sample costs [n]."""
    steps = int(T / DT)
    x = np.zeros((n, steps))
    cost = np.exp(rng.normal(0, 0.7, n))
    for i in range(n):
        if scenario == "homogeneous":
            lam, amp = 0.2, 0.5
        else:
            lam = 10 ** rng.uniform(-2.5, 0.3)     # level changes per second
            amp = 10 ** rng.uniform(-2, 0)
        if scenario == "periodic":                 # 40 ms bursts, 200 ms period
            if i < n // 5:
                phase = rng.uniform(0, 0.2)
                t = np.arange(steps) * DT + phase
                x[i] = np.where((t % 0.2) < 0.04, 1.0, 0.0)
                continue
        change = rng.random(steps) < lam * DT
        seg = np.cumsum(change)
        x[i] = rng.uniform(0, amp, seg[-1] + 1)[seg]
        if scenario == "shift":                    # active set swaps halfway
            half = steps // 2
            if i % 2:
                x[i, :half] *= 0.02
            else:
                x[i, half:] *= 0.02
    return x, cost


def rate_for_budget(score, cost, budget, lo, hi):
    """f_i = k*score_i clipped to [lo, hi], with k set so sum(c*f) = budget."""
    a, b = 0.0, 1e12
    for _ in range(100):
        k = (a + b) / 2 if b < 1e12 else (a * 2 + 1e-6)
        spend = np.sum(cost * np.clip(k * score, lo, hi))
        if spend > budget:
            b = k
        else:
            a = k
    return np.clip(a * score, lo, hi)


def run(x, cost, budget, policy):
    n, steps = x.shape
    cum = np.concatenate([np.zeros((n, 1)), np.cumsum(x, axis=1)], axis=1) * DT
    per = int(round(TICK / DT))
    ticks = steps // per
    lo, hi = 1 / DMAX, 1 / TICK
    last = np.zeros(n, int)                        # last sample, grid index
    prev_mean = np.full(n, np.nan)
    prev_d = np.full(n, np.nan)
    var = np.full(n, 0.05)                         # estimated variation rate
    interval = np.full(n, 1.0)                     # for AIMD
    err = np.zeros(n)
    csq = np.concatenate([np.zeros((n, 1)), np.cumsum(x ** 2, axis=1)], axis=1) * DT
    warm = int(WARM / DT)
    spent = 0.0
    credit = np.zeros(n)
    f = rate_for_budget(np.ones(n), cost, budget, lo, hi)
    if policy == "oracle":
        # True variation rate: sum of squared level changes per second.
        v = np.sum(np.diff(x, axis=1) ** 2, axis=1) / T
        f = rate_for_budget(np.sqrt(v / cost) + 1e-9, cost, budget, lo, hi)
    scale = 1.0
    for k in range(1, ticks + 1):
        now = k * per
        credit += f * TICK
        due = (credit >= 1.0) | ((now - last) * DT >= DMAX)
        idx = np.nonzero(due)[0]
        if len(idx) == 0:
            continue
        credit[idx] = np.maximum(credit[idx] - 1.0, 0) % 1.0
        d = (now - last[idx]) * DT
        m = (cum[idx, now] - cum[idx, last[idx]]) / d
        a = np.maximum(last[idx], warm)
        ok = now > a
        w = (now - a) * DT
        s1 = cum[idx, now] - cum[idx, np.minimum(a, now)]
        s2 = csq[idx, now] - csq[idx, np.minimum(a, now)]
        err[idx] += np.where(ok, s2 - 2 * m * s1 + m * m * w, 0)
        if now > warm:
            spent += cost[idx].sum()
        have = ~np.isnan(prev_mean[idx])
        if policy == "sqrt":
            j = idx[have]
            est = 3 * (m[have] - prev_mean[j]) ** 2 / (d[have] + prev_d[j])
            g = 1 - np.exp(-(d[have]) / 10.0)      # 10 s memory
            var[j] += g * (est - var[j])
        elif policy == "aimd":
            j = idx[have]
            moved = np.abs(m[have] - prev_mean[j]) > 0.05
            interval[j] = np.where(moved, interval[j] / 2, interval[j] + 0.1)
            interval[j] = np.clip(interval[j], TICK, DMAX)
        prev_mean[idx], prev_d[idx], last[idx] = m, d, now
        if k % 20 == 0 or policy == "aimd":
            if policy == "sqrt":
                f = rate_for_budget(np.sqrt(var / cost) + 1e-6, cost, budget, lo, hi)
            elif policy == "aimd":                 # same budget, scaled to fit
                f = rate_for_budget(1 / interval, cost, budget, lo, hi)
    dur = T - WARM
    return err.sum() / dur / n, spent / dur


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=20)
    ap.add_argument("--n", type=int, default=60)
    ap.add_argument("--rate", type=float, default=1.0,
                    help="mean samples/s per process that the budget allows")
    a = ap.parse_args()
    pols = ["uniform", "aimd", "sqrt", "oracle"]
    print("scenario,policy,mse_ratio_vs_uniform,ci_low,ci_high,spend_vs_budget")
    for sc in ["heterogeneous", "homogeneous", "shift", "periodic"]:
        res = {p: [] for p in pols}
        sp = {p: [] for p in pols}
        for s in range(a.seeds):
            x, c = make_signals(np.random.default_rng(1000 + s), sc, a.n)
            B = a.rate * c.sum()
            for p in pols:
                e, u = run(x, c, B, p)
                res[p].append(e)
                sp[p].append(u / B)
        base = np.log(np.array(res["uniform"]))
        boot = np.random.default_rng(7)
        for p in pols:
            r = np.log(np.array(res[p])) - base
            bs = [boot.choice(r, len(r)).mean() for _ in range(2000)]
            lo, hi = np.exp(np.percentile(bs, [2.5, 97.5]))
            print(f"{sc},{p},{np.exp(r.mean()):.3f},{lo:.3f},{hi:.3f},{np.mean(sp[p]):.3f}")


if __name__ == "__main__":
    main()
