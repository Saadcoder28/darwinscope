# Adaptive call-stack sampling on macOS: research report

Status: 2026-12-26. This report gives the whole study in one place. The [evaluation report](evaluation-report.md) has every result, the [methodology](experiment-methodology.md) the rules fixed in advance, and the [algorithm document](related-work-and-algorithm.md) the full review of earlier work.

## Summary

A sampling profiler stops a program many times a second and notes which function is running. More samples give a more precise profile and cost more. This study asks whether a profiler can spend a fixed cost better by **sampling fast after the program changes its behavior and slowly while it stays the same**.

At equal cost, compared with fixed-rate sampling that uses the same change detection:

- **Profile error was 29.9% lower** on a program with clear phases (95% interval 22.9% to 32.5%).
- **It was 14.0% lower** on a program that runs real algorithms (8.7% to 23.3%).
- **There was no gain on a program that never changes**, where the difference was too uncertain to call.
- The profiler used about 0.1% of one core.

The success criteria were fixed before any evaluation data was collected. One of three hypotheses failed. The technique builds on earlier work and is not new. All test programs are our own, and everything ran on one Mac.

## 1. Question

1. At equal cost, does the adaptive method give more accurate profiles than a fixed rate with the same change detection?
2. How many real changes can be seen in the counters that macOS gives to ordinary programs, and how fast?
3. Is it worth reading the CPU counters of processes adaptively too?

An unprivileged macOS program can read the instructions and cycles of its own user's processes at little cost. Their ratio, instructions per cycle, tends to shift when a program starts doing something else. That makes it a possible signal for when to sample more.

## 2. Related work

| Work | What it does | Relation to this study |
| --- | --- | --- |
| [Sembrant et al., 2011](https://scispace.com/pdf/efficient-software-based-online-phase-classification-3nh6u59hgy.pdf) | Recognizes program phases from sampled branches, and samples less in stable phases | **Closest earlier work.** Same basic idea, on Linux with Intel's hardware sampling |
| [Atys, Sun et al., 2025](https://arxiv.org/html/2506.15523v1) | Raises or lowers the stack-sampling rate when the hot functions shift | Close work on stacks. Uses the samples themselves as the signal |
| [Sherwood et al., 2003](https://cseweb.ucsd.edu/%7Ecalder/abstracts/ISCA-03-Phase.html) and [Nagpurkar et al.](https://sites.cs.ucsb.edu/~ckrintz/papers/remprofTACO.pdf) | Detect phases with proposed hardware, and profile a representative part of each | Origin of profiling by phase |
| [Mytkowicz et al., 2010](https://plv.colorado.edu/papers/profilers-pldi10.html) | Shows that profilers disagree when they do not sample at random | Why the gaps between samples are random here |
| [samply](https://github.com/mstange/samply) and Apple's Time Profiler | Sample at a fixed rate | Common practice |

**What this study adds** is a measurement, not a new kind of algorithm: how well this works on macOS with only the counters that an unprivileged process can read, at equal cost, against programs that log their own true CPU times.

Two limits of the review: it rests on web searches and not on a systematic search of the literature, and the paper by Sembrant et al. was read as extracted text only.

## 3. Method

The profiler works in windows of 50 ms.

1. **Sample fast**, at up to 1000 samples per second, when a program starts or changes.
2. **Slow down when the profile is precise enough.** The uncertainty of a function's share falls with the square root of the number of samples, so a target number of samples stands for a target precision. After that, the rate drops to a minimum, which was half of the baseline's rate in the evaluation.
3. **Start again when the counters move.** A shift of more than 20% in instructions per cycle discards the old samples.
4. **Check the stacks as well.** A statistical test compares recent samples with earlier ones, to catch changes that the counters miss.

A limit outside the method caps the profiler's CPU use. The gaps between samples are random, so that sampling cannot fall in step with a periodic program.

**The policy is a pure function.** It gets the samples and counters of a window and returns the next rate. The same code runs live and on recorded data, and each run was replayed to check that both give the same decisions.

**Access.** Each test program hands its own task port to the profiler that launched it. This needs no administrator rights and gives no access to other programs.

## 4. Experiment

| Test program | Behavior | Purpose |
| --- | --- | --- |
| S1 | Changes that the counters show | Best case |
| S2 | Changes that the counters miss | Does the method fail there? |
| S3 | Never changes | Is anything lost? |
| S4 | Sorts, compresses, hashes, multiplies and counts, in changing order | Real algorithms |

- **Truth.** Each program measures the CPU time of its own functions.
- **Error.** The sum of the absolute differences between estimated and true shares, averaged over the 50 ms windows. It is 0 for a perfect profile and 2 for a completely wrong one.
- **Baseline.** A fixed rate with the same change detection. Comparing only with a plain one-second window would have credited adaptive sampling with what change detection achieves.
- **Equal cost.** Each method was tuned on separate seeds to use the CPU time of the baseline at 50 samples per second. Tuning looked only at cost, never at error.
- **Runs.** 250 runs of 130 s, with ten seeds per condition, in random order within blocks, on a locked and unused Mac. No run was disturbed, repeated or left out.
- **Fixed in advance.** Hypotheses, criteria and analysis were committed before the evaluation. Later changes are listed with dates and reasons in the methodology, section 11.

## 5. Results

### Accuracy at equal cost

| Program | Difference in error | 95% interval | Lower in |
| --- | --- | --- | --- |
| **S1** | **-29.9%** | -32.5% to -22.9% | 10 of 10 pairs |
| **S4** | **-14.0%** | -23.3% to -8.7% | 9 of 10 pairs |
| S2 | -15.5% | -17.5% to -12.0% | 10 of 10 pairs |
| S3 | +2.5% | -10.4% to +11.8% | 4 of 10 pairs |

![Profile error against profiler CPU for S1 and S4](results/error-against-cost.png)

**Hypothesis 1 is met:** at least 10% lower error on both S1 and S4. On S4 the method had cost 5.9% less than the baseline, so the comparison was corrected for cost by a rule fixed in advance. Without the correction the difference is -10.0%.

### What the counters contribute

**Hypothesis 2 is supported:** the counter signal is what makes the method work. Without it, the median error on S1 and S4 was higher than the baseline's. With it, error was 48% lower on S1 and 34% lower on S4 than without.

The counters showed every change in S1, typically within 34 ms. In S4, the realistic program, they showed 61% of the changes. The stack test found most of the others, and 8% were missed.

S2 improved although its changes never show in the counters. There the gain comes from sampling fast at the start and after each change that the stack test finds.

### Cost

| Measure | Result | Limit set in advance |
| --- | --- | --- |
| Profiler CPU on S4 | 0.10% of one core | 2% |
| Slowdown of the program on S3 | None found (-0.6%, interval -1.3% to 0.1%) | 2% |
| Memory growth over one hour | 0.21 MB, one run | 1 MB |

### Reading process counters

**Hypothesis 3 failed.** Reading the counters of 562 processes 10 times a second took 2.79% of one core. The limit was 0.5%. So saving reads would be worthwhile, but the scheme that was tested, a split by the square-root rule, had 6% to 8% *more* error than a fixed interval with the same number of reads.

### Comparison with Apple's Time Profiler

A separate experiment asked how close each tool comes to the true CPU times over a whole run of S4. The table shows medians of five runs.

| | Time Profiler | DarwinScope, 1000 per second | DarwinScope, adaptive |
| --- | --- | --- | --- |
| Largest error in one function, percentage points | 0.40 | 0.10 | 0.88 |
| Samples in 120 s | 119,900 | 115,400 | 5,600 |
| Slowdown of the program | 0.3% | 1.4% | 0.7% |

All three were close to the truth. **This does not show that DarwinScope is the better tool.** Its stack reading had been corrected on this very program, Time Profiler slowed the program less, and Time Profiler works on any program. The [evaluation report](evaluation-report.md#9-comparison-with-time-profiler) has the details.

## 6. What failed or surprised us

- **The first design did not hold up.** It slowed down to 10 samples per second. A check on the Mac showed that about 40% of S4's changes are invisible to the counters, and in simulation the design then gave no gain there. The minimum was raised to half of the baseline's rate before the design was frozen.
- **The simulation was wrong about S3.** It predicted 15% lower error. Measured was 2.5% higher, with an interval on both sides of zero. The reason has not been investigated.
- **An early version of the change test reset too often** when there were few samples. It was replaced, and the simulation scored again on new seeds.
- **The estimate behind hypothesis 3 was misleading.** It came from reading one process over and over. Reading many different processes took far longer for each.
- **Two of twelve tuned settings missed the cost target**, both on S3, whose cost varied from run to run. They were kept, because the rules allowed no further tuning.
- **CPU Profiler could not be compared.** Apple recommends it over Time Profiler, but macOS refused it the hardware counters. No way around that was tried.

Errors in the measuring tools themselves were found and fixed before the evaluation. The most important ones hid the caller of small library functions and made samples late while the display was off.

## 7. Limitations

- **One Mac, one chip, one macOS version.**
- **Our own programs.** They have one thread, shallow stacks and never wait. They might favor the method without our intending it.
- **Tuned for each program.** A real profiler does not know a program in advance. `dscope profile` uses one general setting, which was not evaluated.
- **A small saving in absolute terms.** At these sizes, sampling is cheap anyway. Deep stacks and many threads cost more per sample, so adapting could matter more there, but this was not tested.
- **No published method was tested.** The results say nothing about whether this method is better than that of Sembrant et al. or Atys.
- **Conditions were not perfect.** Nobody confirmed that all other apps were closed, and four of the 20 comparison runs saw memory pressure.

## 8. Conclusion

When a program's changes show in its counters, spending samples right after a change gives a clearly better profile for the same cost. When the counters miss some or all of the changes, a gain of about half that size remained. For a program that does not change, no advantage was found.

The next useful tests would be a program with deep stacks or many threads, one general setting for all programs, and a published method as an additional baseline.

## 9. Data and reproduction

All tables are in [`results/`](results), and the scripts are in [`analysis/`](analysis/README.md). The raw data is on branches of this repository that hold only data. The [evaluation report](evaluation-report.md#11-reproducing-the-results) gives the commands and checksums. The main result was recomputed by a [second script](analysis/check_h1.py) that shares no code with the first.
