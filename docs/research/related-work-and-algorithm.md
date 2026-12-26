# Related work and algorithm choice

Status: 2026-12-26. Workstream: research. Sections 4 to 7 record the design and its simulations from before the experiments. The [evaluation report](evaluation-report.md) has the measured results.

## 1. Summary

- **Main study: adaptive call-stack sampling.** Sample a thread's stacks quickly until its profile is precise enough, then slow down. Start again when cheap kernel counters show that its behavior changed.
- **Secondary experiment: process counters.** They looked so cheap to read that adaptive sampling should save almost nothing. They turned out to cost far more, and the adaptive scheme that was tested did not help (section 7).
- **The idea is not new.** Sembrant et al. (2011) already lowered the sampling rate in stable program phases and raised it at changes, in software, on Linux (section 3). The defensible contribution is narrower: use only the coarse counters that macOS gives to ordinary processes as the trigger, aim for a stated profile precision, and measure the real cost and the missed changes on Apple Silicon.
- **Targets** are only test programs and synthetic workloads built in this repository.
- **Evidence:** the [evaluation](evaluation-report.md) measured 29.9% lower error on S1 and 14.0% on S4 than fixed-rate sampling with the same change detection, at equal cost. Before that, there were only synthetic simulations. In them, the first design lowered error by 12% to 21% when most changes were visible in counters, and gave no gain when none were. A higher minimum rate gave 13% to 25% on models of the four planned workloads (section 6).

## 2. Existing macOS tools

| Tool | Collection | Sampling policy | Relevance |
| --- | --- | --- | --- |
| Instruments, Time Profiler | Call stacks on a timer | Fixed | Apple says it can suffer aliasing when periodic work matches the timer ([WWDC25](https://developer.apple.com/videos/play/wwdc2025/308)) |
| Instruments, CPU Profiler | Call stacks per CPU, driven by its cycle counter | Follows clock frequency | Apple recommends it over Time Profiler for CPU work (same session) |
| Processor Trace | Every user-space branch | No sampling | M4 or later. Apple cites about 1% overhead (same session) |
| [samply](https://github.com/mstange/samply) | Suspend and unwind, 1000 Hz default | Fixed, but [skips the unwind when a thread used no CPU](https://docs.rs/crate/samply/0.13.1/source/src/mac/thread_profiler.rs) | A simple form of adaptation we should copy for stacks |
| [macmon](https://github.com/vladkens/macmon) | IOReport and SMC | Not checked | Power focus. Shows the fragility of private interfaces |
| [Stats](https://github.com/exelban/stats) | Menu bar metrics | Not checked | Its README says disabling costly modules can cut its CPU and power use by up to 50% in some cases |

I did not verify how Activity Monitor or `top` schedule their sampling. Measure them as baselines instead of describing their internals.

## 3. Adaptive monitoring research

| Work | Control signal | Decision | Gap relative to DarwinScope |
| --- | --- | --- | --- |
| AdaM ([Trihinas et al.](https://grid.ucy.ac.cy/assets/files/publications/pdfs/AdaM_final.pdf)) | Confidence in a moving estimate of the metric's change | Lengthen the interval while confident, else reset to minimum | Each metric alone, no shared budget |
| FAST and L-SIP, as described in the AdaM paper | FAST: PID controller with Kalman filter | Adjust the interval | Same. I have not read the originals |
| Volley ([Meng et al., ICDCS 2013](https://research.spec.org/icpe_proceedings/2013/p373.pdf)) | Likelihood of crossing an alert threshold | Sample more when a violation is likely | Needs a threshold. I could only reach summaries, which report up to 90% lower cost on 800 VMs |
| [Yaseen et al. 2021](https://arxiv.org/abs/2110.05554) | Nyquist-Shannon analysis | Pick a rate to match signal bandwidth | Bursty CPU load is not band-limited |
| CS-MON ([Huang thesis, 2015](https://core.ac.uk/download/190334391.pdf)) | Estimated sparsity | Compressive sampling | Recovery work happens at a separate station |
| [Mertz and Nunes 2023](https://arxiv.org/pdf/2305.01039) | Application response time | Change trace sampling rate | Needs instrumented applications |
| Atys ([Sun et al. 2025](https://arxiv.org/html/2506.15523v1)) | Shift in the hot-function distribution between windows | Multiply or divide stack-sampling frequency | Close work for stacks. One target at a time |
| Linux perf ([docs](https://docs.kernel.org/5.3/admin-guide/sysctl/kernel.html)) | Time spent handling samples | Lower the rate when a CPU limit is exceeded | Overhead-bounded, but does not weigh information gained |

**Phase-aware profiling is the closest prior work.**

- [Sherwood et al., ISCA 2003](https://cseweb.ucsd.edu/%7Ecalder/abstracts/ISCA-03-Phase.html) proposed a hardware design that classifies program phases from the share of instructions run in each code section.
- [Nagpurkar et al., "Efficient Remote Profiling for Resource-Constrained Devices"](https://sites.cs.ucsb.edu/~ckrintz/papers/remprofTACO.pdf) used such a tracker to profile a representative piece of each new phase. They report 50% to 75% less overhead than periodic or random sampling on embedded workloads, assuming a perfect phase predictor.
- [Sembrant et al., "Efficient Software-based Online Phase Classification"](https://scispace.com/pdf/efficient-software-based-online-phase-classification-3nh6u59hgy.pdf) (2011) is **the closest work I found**. It detects phases by sampling branches with Intel hardware counters. In stable phases it drops from 200 to as few as 25 samples per interval. It returns to 200 when a change is detected, and also when a predictor expects one. It reports about 1.7% overhead on average, against 2.5% at a constant 200.
- [Zhuang et al., 2006](https://www.research.ibm.com/publications/accurate-efficient-and-adaptive-calling-context-profiling) adaptively suppressed redundant call-context profiling.

**How DarwinScope differs from Sembrant et al.:**

| | Sembrant et al. | DarwinScope |
| --- | --- | --- |
| Goal | Recognize phases, including ones that return | An accurate profile of the current behavior |
| What is sampled | Branch addresses, through Intel's hardware sampling | Call stacks, by stopping a thread |
| When the rate drops | After the first interval of a phase has been classified | After a set number of samples, chosen for precision |
| When the rate rises | A change seen in the samples, or a predicted one | A change in instructions per cycle, or one seen in the stacks |
| Gaps between samples | Periodic | Random |
| What is compared | Overhead and classification quality at full and at varying rate | Profile error at equal cost |

DarwinScope does not predict changes and does not recognize a phase that returns, so it samples such a phase again from the start. The two were not compared by experiment.

This table rests on text extracted from the paper, not on reading the original pages. Check it against the paper before quoting it.

What was open before the experiments is whether counters available to an unprivileged macOS process detect changes well enough, at what real cost, and how much is lost when they miss one.

**Budget allocation across many sources** has been solved for web crawling. [Azar et al., PNAS 2018](https://www.erichorvitz.com/Crawl_1801519115.full.pdf) maximize freshness of many pages under a bandwidth limit. A [later paper](https://arxiv.org/html/2502.02430v3) adds noisy signals that a page changed, which resembles using counters as a trigger.

**Sampling accuracy.** [Mytkowicz et al., PLDI 2010](https://plv.colorado.edu/papers/profilers-pldi10.html) found that four Java profilers disagreed because they did not sample randomly. [Burchell et al. 2023](https://stefan-marr.de/downloads/mplr23-burchell-et-al-dont-trust-your-profiler.pdf) found disagreement persists between modern profilers. So stack sampling here must randomize its interval, and Instruments is a comparison, not ground truth.

[Google-Wide Profiling](https://research.google/pubs/pub36575/) (Ren et al., 2010) is the standard reference for low-overhead continuous profiling.

## 4. The method

**Name used in this repository:** counter-triggered, confidence-targeted sampling.

For each target thread:

1. **Sample fast** at the maximum rate after a start or a detected change.
2. **Stop when precise enough.** After *n* independent samples, a function with true time share *p* has standard error √(p(1−p)/n). Once *n* reaches a target N, drop to a minimum rate. That rate is half of what a fixed-rate profiler would use on the same budget (section 6).
3. **Watch a cheap counter** every 50 ms: instructions per cycle. A shift of more than 20% discards the old samples and returns to step 1.
4. **Check the stacks too.** The minimum-rate samples are tested against the stored profile, to catch changes that counters miss.

Other rules:

- Randomize the gaps between samples, to avoid aliasing with periodic work.
- Skip the stack walk when a thread used no CPU, as samply does. Not implemented: the test programs are busy all the time.
- Enforce a hard CPU budget outside the policy.

**Counter access.** Instructions and cycles are public per process, not per thread. The per-thread version is in a private header, so this study does not use it. A multithreaded target therefore gets one trigger for all its threads, which will blur changes. Test programs start single-threaded.

**Why instructions per cycle only.** An earlier draft also listed CPU time and context switches. They are left out, for these reasons:

- **Not tested.** The simulation in section 6 used instructions per cycle alone, so its results do not support any other trigger.
- **CPU time is too coarse here.** It can lag by up to 10.7 ms, which is about 21% of a 50 ms window. That alone could cross a 20% threshold. The test programs also never idle, so their CPU time should carry little information about a phase change. Instructions and cycles should lag together, which matters less for their ratio (not measured).
- **Context switches are affected by the profiler.** Suspending a running thread switches it out, so the count should rise with the sampling rate that it is meant to control. Load from other processes changes it too.

The cost is that changes which move only CPU time or context switches must be caught by the stack test. CPU time could matter for programs that wait, which this study does not cover. The profiler should record the target's CPU time in every window, beside instructions and cycles, so that this trigger can be studied later as exploratory work.

**Counter freshness.** Counters lagged by up to 10.7 ms on the development Mac, so a 50 ms window is close to the shortest sensible one.

## 5. Candidates for stack sampling

| Candidate | Decision | Reason |
| --- | --- | --- |
| Fixed rate, recent window | Baseline | Common practice |
| Fixed rate, with change detection | **Main baseline** | Separates the gain from detection from the gain of adapting the rate |
| Atys-style rate changes | Baseline if time allows | Closest recent software method |
| Square-root budget split across threads | Dropped | Only 1% to 4% better in simulation |
| Confidence target, stack test only | Ablation | Shows what the counters add |
| **Confidence target with counter trigger** | **Selected** | Best overall in simulation |

The square-root split was the first draft's choice. It minimizes total error when targets differ a lot, but the spread of function profiles does not differ enough between threads to matter.

## 6. Stack simulation

8 invented threads, 120 s, 30 seeds, about 50 samples per second per thread for every policy. Error is the L1 distance between the estimated and true function shares (0 to 2), averaged over time. Values are relative to a fixed rate with change detection, so lower is better. Brackets are 95% bootstrap intervals.

| Policy | All changes visible in counters | 30% hidden | All hidden | One steady phase |
| --- | --- | --- | --- | --- |
| Fixed, 1 s window | 1.68 | 1.48 | 1.13 | 3.55 |
| Fixed, with change detection | 1.00 | 1.00 | 1.00 | 1.00 |
| Square-root split | 0.99 | 0.99 | 0.99 | 0.96 |
| Confidence target, stack test only | 1.45 | 1.30 | 1.00 | 0.80 |
| **Confidence target, counter trigger** | **0.79 (0.78–0.80)** | **0.88 (0.87–0.90)** | 1.01 (0.99–1.02) | 0.85 (0.82–0.87) |

- **Change detection matters more than adapting the rate.** It accounts for most of the gain over a plain 1 s window.
- **The gain vanishes if counters miss every change.** How often real changes are visible is therefore the key unknown.
- **Without the counter trigger, the method can be worse than a fixed rate**, because it is sampling slowly when a change arrives.

Limits of this evidence:

- Signals are invented, with 5% counter noise. Each policy was tuned to spend the same budget in each scenario, which a real system cannot do in advance.
- An earlier version had a faulty change test that reset too often when samples were few. I replaced the test and scored again on new seeds. In that version the selected method was 17% better, 7% better, 8% worse and 37% worse across the four columns.
- Atys was not simulated faithfully, so no comparison with it is claimed.
- Actual samples per second ranged from 48.7 to 51.6, so budgets match within about 3%.

Code: [`sim/stack_sim.py`](sim/stack_sim.py). Raw output: [`sim/results-stack-synthetic.csv`](sim/results-stack-synthetic.csv).

### Revised minimum rate

The table above uses a minimum of 10 samples per second. Checks on the Mac then showed that about 40% of the phase changes in workload S4 are hidden from the counters. I simulated the planned experiment with that share, S4's five functions and the maximum rate that was really reached. **The first design gave no gain on S4.** At 10 samples per second, the stack test takes too long to notice a hidden change.

Raising the minimum rate fixes this, because hidden changes are found sooner. I compared minimum rates of 20%, 40%, 60% and 80% of the budget. Results were similar at 40% and 60% and mostly worse at the ends, so I chose half. The table shows new seeds, at 50 samples per second. Values are the median ratio to a fixed rate with change detection, over 300 simulated runs.

| Workload | Minimum 10 | Minimum 25 (half the budget) | Minimum 25, no counter trigger |
| --- | --- | --- | --- |
| S1, all changes visible | 0.78 | **0.75** | 1.25 |
| S2, all hidden | 1.01 | **0.87** | 0.86 |
| S3, one steady phase | 0.86 | **0.85** | 0.82 |
| S4, 39% hidden | 1.02 | **0.84** | 1.29 |

- The counter trigger matters on S1 and S4. On S2 and S3 it adds nothing, as expected.
- This was a design choice made after seeing pre-pilot data. No evaluation data existed.
- The limits listed above apply here too.

Code: [`sim/expected_outcome.py`](sim/expected_outcome.py). Raw output: [`sim/results-minimum-rate.csv`](sim/results-minimum-rate.csv) for the choice and [`sim/results-expected-outcome.csv`](sim/results-expected-outcome.csv) for the table, which also covers budgets of 25 and 100.

## 7. Secondary experiment: process counters

**Correction, 2026-12-22.** The estimate below is probably too low. In a 20-second trial, reading 422 processes 10 times a second took 3.6% of one core, about 8.5 µs per process. The estimate came from reading one process repeatedly, which may keep its data in the processor's caches. The [evaluation](evaluation-report.md#8-process-counters) later measured 2.79% of one core for 562 processes.

The first estimate was that reading every readable process is already cheap. On the development Mac (Apple M6, macOS 27.2.1, one run, normal use), listing 704 processes took 64 µs and `proc_pid_rusage` had a median of 0.29 µs. For 518 readable processes that is roughly 0.2 ms per sweep:

| Sweep rate | Estimated read cost, share of one core |
| --- | --- |
| 1 Hz | 0.02% |
| 10 Hz | 0.2% |
| 20 Hz | 0.4% |

Rates much above 20 Hz are of little use, because of counter freshness.

**Expected result when the study was designed:** negative. An earlier synthetic study ([`sim/allocation_sim.py`](sim/allocation_sim.py), [results](sim/results-synthetic.csv)) found that a square-root split of a fixed budget cut squared error by about 60% when processes varied a lot, and raised it by 4% when they were alike. That saving is worthless if the full sweep costs almost nothing, and may matter if it costs several percent.

The experiment is kept small: compare fixed rates with the square-root split on one bursty workload, and report cost and error. The square-root rule follows from error proportional to *v / f* under a cost limit. It is known theory, close to [Azar et al., PNAS 2018](https://www.erichorvitz.com/Crawl_1801519115.full.pdf) on web crawling.

## 8. Research questions

1. At equal cost, does counter-triggered, confidence-targeted sampling give more accurate function profiles than fixed-rate sampling with the same change detection?
2. What share of real profile changes is visible in unprivileged macOS counters, and how fast?
3. Is adaptive sampling of process counters worth its complexity? Expected answer at first: no. The trial in section 7 makes that less certain.

If question 1 comes out negative, report it. Question 2 is useful either way.

## 9. Before any novelty claim

- Check section 3 against the original pages of Sembrant et al., then follow its citations. Its rate policy may be the right published baseline.
- Search ACM DL and IEEE Xplore for counter-triggered profiling. So far this rests on web searches only.
- Record search terms and dates here.
