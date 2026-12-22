#!/usr/bin/env python3
"""Synthetic check of adaptive call-stack sampling policies.

NOT a macOS measurement. Threads, function profiles and counters are invented.

Each thread runs through phases. A phase has a function-time distribution and
an instructions-per-cycle (IPC) level. Cheap counters reveal IPC every 50 ms
with noise; some phase changes leave IPC unchanged, so counters miss them.
A stack sample draws one function from the current distribution.

Policies differ in how fast they sample and in when they discard old samples.
Error is the L1 distance between the current estimate and the true current
distribution (0 to 2), averaged over time and threads. Every policy is
calibrated on separate seeds to spend the same number of samples.

Usage: python3 stack_sim.py [--seeds 30]
"""
import argparse
import numpy as np

W = 0.05                  # control window, seconds
T = 120.0                 # seconds per run
K = 20                    # functions per thread
FMIN, FMAX = 10.0, 1000.0 # samples per second per thread
BUDGET = 50.0             # mean samples per second per thread
MIXED, ALIKE = "mixed phases", "one steady phase"


def workload(rng, kind, n, hidden):
    steps = int(T / W)
    p = np.zeros((n, steps, K))
    ipc = np.zeros((n, steps))
    for i in range(n):
        t, level = 0, rng.uniform(0.5, 4)
        while t < steps:
            if kind == ALIKE:
                length, conc = steps, 0.3
            else:
                length = max(4, int(2.0 * np.exp(rng.normal(0, 1.2)) / W))
                conc = 10 ** rng.uniform(-1.5, 0)
            if t and rng.random() > hidden:
                level = rng.uniform(0.5, 4)
            p[i, t:t + length] = rng.dirichlet(np.full(K, conc))
            ipc[i, t:t + length] = level
            t += length
    return p, ipc * (1 + rng.normal(0, 0.05, ipc.shape))


def l1(counts, truth):
    n = counts.sum(1, keepdims=True)
    est = np.where(n > 0, counts / np.maximum(n, 1), 1 / K)
    return np.abs(est - truth).sum(1)


def changed(a, b, na, nb):
    """Two-sample chi-square test, with a high bar to limit false resets."""
    tot = a + b
    ra = np.sqrt(nb / np.maximum(na, 1))[:, None]
    rb = np.sqrt(na / np.maximum(nb, 1))[:, None]
    stat = ((ra * a - rb * b) ** 2 / np.maximum(tot, 1)).sum(1)
    df = np.maximum((tot > 0).sum(1) - 1, 1)
    return stat > df + 6 * np.sqrt(2 * df)


def run(p, ipc, policy, knob, seed, per_thread=False):
    """knob: rate scale, or target sample count for 'target' policies."""
    rng = np.random.default_rng(seed)
    n, steps, _ = p.shape
    segmented = policy != "fixed, 1 s window"
    use_counters = policy in ("fixed, segments", "target, counters", "spread, segments")
    seg = np.zeros((n, K))
    hist = np.zeros((20, n, K))                 # last 1 s of samples
    ref = ipc[:, 0].copy()
    f = np.full(n, min(knob, FMAX) if not policy.startswith("target") else FMAX)
    err = spent = 0.0
    for t in range(steps):
        # Reset before sampling when the counters moved. Uses this window's
        # counters, so detection lags a change by at most one window.
        if use_counters:
            moved = np.abs(ipc[:, t] / ref - 1) > 0.2
            seg[moved] = 0
            hist[:, moved] = 0
            ref = np.where(moved, ipc[:, t], 0.9 * ref + 0.1 * ipc[:, t])
        if policy.startswith("target"):
            f = np.where(seg.sum(1) < knob, FMAX, FMIN)
        elif policy == "spread, segments":
            m = seg.sum(1, keepdims=True)
            q = (seg + 0.5 / K) / (m + 0.5)
            f = np.clip(knob * np.sqrt(1 - (q ** 2).sum(1)), FMIN, FMAX)
        k = rng.poisson(f * W)
        s = np.stack([rng.multinomial(k[i], p[i, t]) for i in range(n)])
        spent += k.sum()
        hist[t % 20] = s
        recent = hist.sum(0)
        if segmented:
            seg += s
            # Stack-based change test, for changes the counters cannot see.
            old = seg - recent
            no, nr = old.sum(1), recent.sum(1)
            ok = (no >= 20) & (nr >= 8)
            if ok.any() and t % 4 == 0:
                cut = ok & changed(old, recent, no, nr)
                seg[cut] = recent[cut]
            est = seg
        else:
            est = recent
        err += l1(est, p[:, t])
    err = err / steps
    return err if per_thread else err.mean(), spent / (T * n)


POLICIES = ["fixed, 1 s window", "fixed, segments",
            "spread, segments", "target, stacks only", "target, counters"]


def calibrate(kind, hidden, policy, n):
    """Find the knob that spends BUDGET, on seeds never used for scoring."""
    loads = [workload(np.random.default_rng(s), kind, n, hidden) for s in range(3)]
    lo, hi = (0.5, 6e3)
    for _ in range(12):
        mid = np.sqrt(lo * hi)
        spend = np.mean([run(*w, policy, mid, 50 + j)[1] for j, w in enumerate(loads)])
        lo, hi = (mid, hi) if spend < BUDGET else (lo, mid)
    return np.sqrt(lo * hi)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--seeds", type=int, default=30)
    ap.add_argument("--threads", type=int, default=8)
    a = ap.parse_args()
    boot = np.random.default_rng(7)
    print("scenario,hidden_changes,policy,l1_error,ratio_vs_fixed_segments,ci_low,ci_high,samples_per_s")
    for kind, hidden in [(MIXED, 0.0), (MIXED, 0.3), (MIXED, 1.0), (ALIKE, 0.0)]:
        res, sp = {}, {}
        loads = [workload(np.random.default_rng(20000 + s), kind, a.threads, hidden)
                 for s in range(a.seeds)]
        for pol in POLICIES:
            knob = calibrate(kind, hidden, pol, a.threads)
            out = [run(*w, pol, knob, 30000 + j) for j, w in enumerate(loads)]
            res[pol] = np.array([o[0] for o in out])
            sp[pol] = np.mean([o[1] for o in out])
        base = np.log(res["fixed, segments"])
        for pol in POLICIES:
            r = np.log(res[pol]) - base
            bs = [boot.choice(r, len(r)).mean() for _ in range(2000)]
            lo, hi = np.exp(np.percentile(bs, [2.5, 97.5]))
            print(f'{kind},{hidden},"{pol}",{res[pol].mean():.3f},{np.exp(r.mean()):.3f},{lo:.3f},{hi:.3f},{sp[pol]:.1f}', flush=True)


if __name__ == "__main__":
    main()
