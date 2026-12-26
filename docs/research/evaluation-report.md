# Evaluation of adaptive stack sampling

Status: results of the evaluation defined in the [experiment methodology](experiment-methodology.md), 2026-12-26. Workstream: research.

## 1. Summary

**At equal profiling cost, the adaptive method gave a more accurate profile than fixed-rate sampling on both deciding workloads.** The baseline samples at a fixed rate and uses the same change detection.

| Criterion, fixed in advance | Result | Verdict |
| --- | --- | --- |
| H1: error at least 10% lower on S1 and S4, 95% interval below zero | S1: 29.9% lower (22.9% to 32.5%). S4: 14.0% lower (8.7% to 23.3%), corrected for cost | **Met** |
| No serious harm on S2: error at most 10% higher | 15.5% lower (12.0% to 17.5%) | Met |
| No serious harm on S3: error at most 10% higher | 2.5% higher (10.4% lower to 11.8% higher) | Met on the median, but the interval goes past the limit |
| Profiler overhead on S4 at most 2% of one core | 0.10% | Met |
| Target slowdown on S3 at most 2% | None found: -0.6% (-1.3% to 0.1%) | Met |
| One-hour run: memory grows by at most 1 MB | 0.21 MB, one run | Met |
| H3: reading all process counters at 10 Hz costs less than 0.5% of one core | 2.79% | **Not met** |

In a [separate comparison](#9-comparison-with-time-profiler), Apple's Time Profiler and DarwinScope both came close to the true totals of S4.

What this does not show:

- **It is not a new technique.** It builds on Sembrant et al. (2011), and it was not compared with their method or any other published one.
- **It covers only our own test programs**, with one thread and shallow stacks, on one Mac.
- **The saving is small in absolute terms here.** Every policy at the middle budget cost about 0.1% of one core.

## 2. What was compared

The profiler stops a test program for a moment, reads its call stack and lets it go on. The share of samples in a function estimates its share of CPU time. The **error** is the sum of the absolute differences between estimated and true shares, averaged over the 50 ms windows of a run. It is 0 for a perfect profile and 2 for a completely wrong one.

| Policy | What it does |
| --- | --- |
| Fixed rate, 1 s window | Uses the samples of the last second |
| **Fixed rate, change detection** (baseline) | Collects samples until the program's behavior changes, then starts again |
| Adaptive, stack test only (ablation) | Samples fast until it has enough samples, then slowly. Notices changes from the stacks alone |
| **Adaptive, counter trigger** (method) | The same, and also starts again when instructions per cycle move by more than 20% |

| Workload | Behavior |
| --- | --- |
| S1 | Changes that the counters show |
| S2 | Changes that the counters miss |
| S3 | No changes |
| S4 | Real algorithms, such as sorting and compression, in changing order. The counters showed 61% of its changes |

## 3. Data

- **250 runs of 130 s**, on seeds 1001 to 1010: 170 at the middle budget (50 samples per second) and 80 at 25 and 100. A one-hour run, three process-counter runs and a cost measurement follow.
- **Apple M6, macOS 27.2.1**, build `a8139c9`, on 25 and 26 December 2026. The Mac was on mains power, locked and unused, with the display off.
- **No run was disturbed, repeated or left out.** Every replay of a policy matched its live run.
- **Errors were computed only after both passes were complete and checked.** The analysis script had not changed since 22 December.
- [`check_h1.py`](analysis/check_h1.py) recomputes the H1 result from the raw files without using code from the main script, and agrees with it.

## 4. Main result

![Error against cost](results/error-against-cost.png)

Error of the method relative to the baseline at the middle budget, as the median over ten seeds:

| Workload | Difference | 95% interval | Lower error in | Cost against the baseline |
| --- | --- | --- | --- | --- |
| S1 | -29.9% | -32.5% to -22.9% | 10 of 10 | +1.5% |
| S4, at equal cost | -14.0% | -23.3% to -8.7% | 9 of 10 | -5.9% |
| S2 | -15.5% | -17.5% to -12.0% | 10 of 10 | +0.8% |
| S3 | +2.5% | -10.4% to +11.8% | 4 of 10 | -5.0% |

**The correction on S4 was planned.** The method cost 5.9% less than the baseline there. The methodology says that beyond 5%, the method is compared with the baseline's error at the same cost, taken from the baseline's three budgets. Without the correction, the difference is -10.0%. S1 was within 5%, so it was not corrected.

At 25 and 100 samples per second the method's median error was also lower. On S4 at 25 the gain was small: 0.211 against 0.215, at 9.6% less cost. These budgets decide nothing.

## 5. Where the gain comes from

**H2 is supported: the counter trigger is what makes the method work on S1 and S4.** With the trigger, error was 48% lower than without it on S1, and 34% lower on S4 (both p = 0.016 after Holm correction). The variant without it had *higher* median error than the baseline on both.

| Middle budget, median error | S1 | S2 | S3 | S4 |
| --- | --- | --- | --- | --- |
| Fixed rate, 1 s window | 0.433 | 0.439 | 0.308 | 0.292 |
| Fixed rate, change detection | 0.236 | 0.380 | 0.088 | 0.158 |
| Adaptive, stack test only | 0.325 | 0.320 | 0.084 | 0.257 |
| Adaptive, counter trigger | 0.168 | 0.333 | 0.082 | 0.142 |

- **S1:** the counters noticed every change, typically within 34 ms. The stack test alone missed 13% and typically took 368 ms.
- **S2:** the counters see nothing, so the trigger adds nothing. The gain comes from sampling fast at first, and the variant without the trigger did as well.
- **S4:** the method missed 8% of changes and the baseline 9%.
- **S3:** the method had no measurable advantage. It cost 5% less than the baseline, which works against it.

## 6. Against the simulation

Expected before the evaluation, from the [simulation](related-work-and-algorithm.md#revised-minimum-rate):

| Workload | Simulated | Measured |
| --- | --- | --- |
| S1 | -25% | -30% |
| S2 | -13% | -15% |
| S3 | -15% | **+3%** |
| S4 | -16% | -14% |

The simulation was wrong about S3. The reason has not been investigated.

## 7. One-hour run

| Minutes | Error | Profiler CPU, share of one core | Memory |
| --- | --- | --- | --- |
| 0 to 10 | 0.133 | 0.102% | 3.33 MB |
| 10 to 20 | 0.137 | 0.097% | 3.46 MB |
| 20 to 30 | 0.150 | 0.101% | 3.52 MB |
| 30 to 40 | 0.115 | 0.097% | 3.57 MB |
| 40 to 50 | 0.139 | 0.095% | 3.57 MB |
| 50 to 60 | 0.156 | 0.102% | 3.59 MB |

Cost stayed level. Memory rose a little and then levelled off. One run can reveal a leak, but not how much results vary.

## 8. Process counters

**H3 was wrong.** Reading the counters of 562 processes 10 times a second took 2.79% of one core, more than five times the limit. Listing the processes once a second took another 0.48%. A trial before the freeze had already suggested this.

So reads are worth saving, but the adaptive scheme that was tested does not help. With the same number of reads, spreading them unevenly by the square-root rule gave **6% to 8% more error** than reading every process every 100 ms:

| Seed | Every 50 ms | Every 100 ms | Every second | Square-root rule |
| --- | --- | --- | --- | --- |
| 8001 | 0.0039 | 0.0081 | 0.0553 | 0.0087 |
| 8002 | 0.0029 | 0.0077 | 0.0532 | 0.0081 |
| 8003 | 0.0041 | 0.0094 | 0.0622 | 0.0102 |

These are three runs of one workload, and they rule out only this scheme.

## 9. Comparison with Time Profiler

This asks a different question from the rest of the report: over a whole run, how close does each tool's total come to the CPU time that the program logged? It says nothing about following changes, which is what the adaptive method is for. There was no pass or fail. The [plan](native-tools-plan.md) and the analysis script were fixed before the first run.

20 runs of S4 on 26 December 2026: four conditions on five new seeds, same Mac and macOS version as above, build `18f8ca8`, Xcode 27.3. None was disturbed or repeated. The table shows the median and, in brackets, the range over five runs.

| | Time Profiler | DarwinScope, 1000 per second | DarwinScope, adaptive |
| --- | --- | --- | --- |
| Error, from 0 to 2 | 0.010 (0.008 to 0.014) | 0.003 (0.002 to 0.006) | 0.022 (0.012 to 0.037) |
| Largest difference in one function, percentage points | 0.40 (0.31 to 0.57) | 0.10 (0.06 to 0.19) | 0.88 (0.47 to 1.72) |
| Samples in no timed function | 0.45% (0.38% to 0.70%) | 0.03% (0.02% to 0.04%) | 0.01% (0% to 0.18%) |
| Samples in 120 s | 119,900 | 115,400 | 5,600 (3,500 to 5,900) |
| Slowdown of the program | 0.3% (-0.9% to 0.7%) | 1.4% (1.2% to 2.0%) | 0.7% (-0.3% to 1.7%) |

**All three totals were close to the truth.** No function was off by more than 1.7 percentage points in any run.

**At about the same rate, DarwinScope's error was lower than Time Profiler's in all five runs, but this is not a fair win:**

- Most of Time Profiler's error comes from samples that name a small library routine, such as a dictionary lookup, but not the function that called it. The comparison counts them as unattributed. The routine itself is reported correctly.
- DarwinScope had the same problem on this very program, and was changed to avoid it before the evaluation ([feasibility document](../api-feasibility.md), section 5). Time Profiler never had that chance.
- Time Profiler works on any program and records much more.

**Time Profiler disturbed the program less** at that rate. DarwinScope stops the thread for each sample, which cost the program about 1.4% of its speed.

**The adaptive method came within 0.5 to 1.7 percentage points with about 5% of the samples.** Fewer samples mean a larger error in a total, as expected.

**Costs cannot be compared.** DarwinScope's sampling thread used 1.50% of one core at 1000 samples per second and 0.10% with the adaptive method. The `xctrace` process used 0.02% while recording, but system services and the kernel do much of its work. The load of the whole Mac varied too much between runs to show the difference.

**What limits this comparison**

- **CPU Profiler is missing.** Apple recommends it over Time Profiler as more accurate. It could not record, because macOS refused it the processor's hardware counters, and no way around that was tried.
- **The recording's clock had to be aligned** with the program's log, because it started 0.65 to 0.69 s before `xctrace` reported the recording. Without this step, Time Profiler's median error would be 0.015.
- **Memory pressure was at warning level** in all of two runs (adaptive and no profiler, seed 1101) and part of two more (no profiler, seed 1102, and Time Profiler, seed 1103). Slowdown on seeds 1101 and 1102 is measured against such runs, so it is less certain.
- Five runs of one program on one Mac.

## 10. Limitations

- **One Mac, one chip, one macOS version.**
- **Our own workloads.** They cooperate by handing over access, never wait or sleep, and may favor the method without our intending it.
- **Tuned for each workload.** A real profiler does not know its workload in advance, so these results show what the method can do, not what it does untuned.
- **Two tuned values missed the 5% cost limit**, both on S3. The methodology, section 11, explains why they stayed.
- **Conditions were not perfectly controlled.** Other apps were left open during tuning. For the evaluation, nobody confirmed that all of them were closed. System load briefly reached 61% in one run, but the test programs always kept at least 97% of a core.
- **Deep stacks and many threads were not tested.** A sample costs more there, so adapting could matter more.
- **Of Apple's tools, only Time Profiler was compared** (section 9), and on one workload.

## 11. Reproducing the results

Every table comes from [`results/`](results), written by [`analyze.py`](analysis/analyze.py):

```sh
git fetch origin 23538fc6179b77ed353b821e75d800221abeb7b8
mkdir data
for part in first second experiments; do
  git show 23538fc6179b77ed353b821e75d800221abeb7b8:evaluation/$part.tar.gz | tar xz -C data
done
python3 docs/research/analysis/analyze.py data --out out
python3 docs/research/analysis/check_h1.py data
```

The raw data is on the branch `engine/evaluation-data`, which holds data only and is never merged:

| File in `evaluation/` | SHA-256 |
| --- | --- |
| `first.tar.gz` | `3201c4e0c5db0e9e70d7be000d0a32cf49617ce7c7c39545c08629c558768b30` |
| `second.tar.gz` | `b2c596116e8c8d29fd68536409d47c182924a223ee9703c7d10e0dfcb630d56f` |
| `experiments.tar.gz` | `b2ddb3b953bf8e47d556517fe4e90edea66627b126b01e96cce4f0aabff4cc5c` |

The comparison with Time Profiler is on the branch `engine/native-data`, also data only:

```sh
git fetch origin e19040a5163d60acd58933b50346021b3be9510e
git archive e19040a5163d60acd58933b50346021b3be9510e native | tar x
python3 docs/research/analysis/compare_native.py native --out out-native
```

To collect new data, follow [Running the experiments](../../Experiments/README.md).
