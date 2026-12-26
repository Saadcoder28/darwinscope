#!/usr/bin/env python3
"""How often the stack test sees a change in a program that never changes.

NOT a macOS measurement. It copies the test in Sources/SamplingPolicies/SamplingPolicy.swift and
feeds it samples drawn at random from one fixed profile, at a fixed rate and without the counter
trigger. Needs only the standard library.

Usage: python3 false_alarms.py [--minutes 333]
"""
import argparse
import math
import random
from collections import Counter

PROFILES = {
    "2 functions, 75% and 25%": [0.75, 0.25],
    "5 equal functions": [1 / 5] * 5,
    "20 equal functions": [1 / 20] * 20,
}


def differs(old, new):
    old_count, new_count = sum(old.values()), sum(new.values())
    if old_count < 20 or new_count < 8:
        return False
    old_weight, new_weight = math.sqrt(new_count / old_count), math.sqrt(old_count / new_count)
    statistic, functions = 0.0, 0
    for f in set(old) | set(new):
        a, b = old.get(f, 0), new.get(f, 0)
        if a + b == 0:
            continue
        statistic += (old_weight * a - new_weight * b) ** 2 / (a + b)
        functions += 1
    degrees = max(functions - 1, 1)
    return statistic > degrees + 6 * math.sqrt(2 * degrees)


def alarms(profile, rate, minutes, seed=1):
    rng = random.Random(seed)
    segment, recent, count = Counter(), [], 0
    for window in range(int(minutes * 60 * 20)):
        samples, time = 0, rng.expovariate(rate)
        while time < 0.05:
            samples += 1
            time += rng.expovariate(rate)
        seen = rng.choices(range(len(profile)), profile, k=samples)
        recent = (recent + [seen])[-20:]
        segment.update(seen)
        if window % 4 == 0:
            new = Counter(f for w in recent for f in w)
            old = {f: n - new.get(f, 0) for f, n in segment.items()}
            if differs(old, new):
                segment = new
                count += 1
    return count


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--minutes", type=float, default=333)
    minutes = parser.parse_args().minutes
    print("false changes per hour")
    for name, profile in PROFILES.items():
        rates = [f"{rate}/s: {alarms(profile, rate, minutes) / minutes * 60:.1f}" for rate in (25, 50, 100)]
        print(f"  {name}: " + ", ".join(rates))


if __name__ == "__main__":
    main()
