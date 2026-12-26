# Experiment analysis

`analyze.py` turns the raw data of the sampling experiment into its tables and figure. It follows sections 5 to 8 of the [methodology](../experiment-methodology.md). It was written before any evaluation data existed and was not changed for it. The results are in the [evaluation report](../evaluation-report.md).

```sh
python3 -m pip install numpy matplotlib
python3 analyze.py <data directory> --out <output directory>
python3 -m unittest test_analyze.py
```

The output has two directories. `main` uses the repeat of every disturbed run, and `first-attempts` uses only first attempts. Each holds `results.md`, one CSV file per table and the figure. To try the script on other data, name the stages, for example `--stages trial`.

## Comparison with Time Profiler

`compare_native.py` follows the [plan](../native-tools-plan.md) and needs only NumPy:

```sh
python3 compare_native.py <data directory>/native --out <output directory>
python3 -m unittest test_compare_native.py
```

It writes one row per run and a summary with the median and range. A run that does not count by the runner's rule is marked and left out of the summary. Slowdown compares the work done at one fixed cost per unit, taken from the run without a profiler on the same seed.

## Choices the methodology leaves open

| Point | Choice |
| --- | --- |
| Comparison | Error of one policy divided by error of the other on the same seed, minus 1. The result is the median over seeds |
| Interval | 95% percentile bootstrap of the median, 10,000 resamples, fixed seed |
| H1 | Met if, on both S1 and S4, the median is -10% or lower and the interval ends below zero |
| p-values | Exact two-sided sign-flip test on log ratios. H1 is judged by its interval, and the other eight comparisons share one Holm correction |
| No serious harm, overhead and slowdown | Judged on the median. The interval is shown where there is one |
| Budget correction | When it applies, the baseline's error comes from its three budgets on the same seed. If the cost lies outside them, the criterion counts as not decided |
| True shares | CPU time from the last total logged in each phase. Windows of a phase that ended before its first total are left out and counted |
| Changes near the end | Changes in the last 2 s are left out, because their detection may come after the run |
| Visible change | Instructions per cycle, over the whole phase, moved by more than 20% |
| Memory pressure | Reported for each condition: runs and share of time at warning level or above, and the most swap in use. It decides nothing. Runs recorded without it count as unknown |
| Memory growth (L1) | Difference of two medians from one run. A run shorter than an hour decides nothing |
| Counter error (C1) | The first 10 s are left out. Every policy may use the last reading, so that each has an estimate up to the end |
| Bursts cut off by the end (C1) | Assumed to go on at the average pace of that process's finished bursts |
| Reads of the square-root split (C1) | Chosen only from the readings it takes itself, as in the simulation, with the same cost for every process |

`check_h1.py` recomputes the primary result (H1) from the raw files as a cross-check. It shares no code with `analyze.py`.

A run whose replay differs from the live run stops the analysis.

The one-hour run (L1), the process-counter replay (C1) and the counter cost (H3) are read from `sustained/`, `bursts/` and `counter-cost/` if they exist. Short trials from the Mac (1 minute, 30 seconds and 20 seconds) have been through this part, which only checks the format.
