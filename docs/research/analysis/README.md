# Experiment analysis

`analyze.py` turns the raw data of the sampling experiment into its tables and figure. It follows sections 5 to 8 of the [methodology](../experiment-methodology.md). It was written before any evaluation data existed. So far it has run on invented data and on a short trial session from the Mac (ten 4-second runs), which only checks the format.

```sh
python3 -m pip install numpy matplotlib
python3 analyze.py <data directory> --out <output directory>
python3 -m unittest test_analyze.py
```

The output has two directories. `main` uses the repeat of every disturbed run, and `first-attempts` uses only first attempts. Each holds `results.md`, one CSV file per table and the figure. To try the script on other data, name the stages, for example `--stages trial`.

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

A run whose replay differs from the live run stops the analysis. The sustained run (L1) and the process-counter experiment (C1) are not covered yet.
