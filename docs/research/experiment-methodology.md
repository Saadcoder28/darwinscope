# Experiment methodology

Status: draft 4, 2026-12-22. Workstream: research. Freeze sections 2 to 6 in Git **before** collecting any evaluation data. Record later changes with a date and reason.

## 1. Scope

- **Main study:** adaptive call-stack sampling.
- **Secondary experiment:** adaptive sampling of process counters. Small, and expected to be negative.

**Rules for targets**

- Stack sampling targets only test programs and synthetic workloads built in this repository. The profiler launches them itself and refuses any other target.
- Never read the memory of personal applications, browsers or any other process.
- Recorded traces contain test processes only. System-wide load is stored as totals, without process names.
- Ask the owner before any step that needs administrator approval. System Integrity Protection stays on.

**How the profiler gets access.** Each test program sends its own task port to the profiler at startup, before the first workload phase begins. The profiler then samples it from outside, so overhead figures describe an external profiler. This needed no administrator prompt in a check with a C program (V17 in the [feasibility document](../api-feasibility.md), section 8). It must still be confirmed for each workload generator, including any written in Swift, before data collection.

The report must state that targets cooperate in this way. The results therefore say nothing about access to programs that do not.

## 2. Hypotheses

- **H1 (primary).** At equal profiler CPU cost, counter-triggered, confidence-targeted sampling has lower function-profile error than fixed-rate sampling with the same change detection.
- **H2.** Removing the counter trigger makes it worse.
- **H3 (secondary).** Reading all process counters at 10 Hz costs less than 0.5% of one core, which leaves adaptive counter sampling nothing useful to save.

## 3. Workloads

Six generators. Each takes a seed and logs every phase change with `mach_absolute_time`.

| ID | Workload | Purpose |
| --- | --- | --- |
| S1 | Phases with different function mixes **and** different instructions per cycle | Changes visible to counters |
| S2 | Phases with different function mixes but similar instructions per cycle | Changes hidden from counters |
| S3 | One steady phase | Should not be harmed |
| S4 | A small program with real algorithms, such as sort, compress and hash, in changing order | Realism, still our own code |
| C1 | 50 of our processes with random bursts, 5 active at a time | Secondary counter experiment |
| L1 | S4 for 60 minutes | Sustained behavior |

S2 is there because the simulation predicts no gain when counters miss every change.

S1 to S4 and L1 never sleep, block or wait for input. The profiler counts samples and not CPU time, so the two agree only while the thread is running.

**Ground truth.** Each generator times its own functions with `CLOCK_THREAD_CPUTIME_ID` at phase and block boundaries, not at every call. Measure the cost of that timing, and keep it below 1%.

**Matching samples to ground truth.** The timers include everything a timed function calls. A sample therefore counts for the nearest *timed* function on its stack, not simply for the innermost function. Samples with no timed function go into an "unattributed" class, which counts as error. Report its share. In a first check with a debug build, 5 of 10,000 stacks lacked the caller of the innermost function. That matters only when the innermost function is an untimed helper.

## 4. Policies

| Policy | Role |
| --- | --- |
| Fixed rate, 1 s window | Common practice |
| Fixed rate, with change detection | Main baseline |
| Confidence target, stack test only | Ablation for H2 |
| Confidence target, counter trigger | The method |

- Run each at three matched budgets, to draw an error-versus-cost curve.
- Randomize the gaps in all of them.
- The counter trigger uses instructions per cycle only, with the same threshold in both policies that use it. The [algorithm document](related-work-and-algorithm.md), section 4, gives the reasons.
- Tune on separate seeds, with equal effort for each policy. Never tune on evaluation seeds.
- A published policy, from Sembrant et al. or Atys, is optional and added only if the core study is finished. Without it, the report must not claim to beat published methods.
- C1 compares fixed rates of 50, 100 and 1000 ms with a square-root split, by offline replay.

## 5. Metrics

| Metric | Definition |
| --- | --- |
| Function-profile error (primary) | L1 distance between estimated and true function shares, averaged over time |
| Profiler CPU overhead | Profiler CPU time divided by wall time, one core = 100% |
| Target slowdown | Change in completion time of a fixed amount of work, with and without profiling |
| Detection latency | Phase change to detection, median and p95 |
| Missed and false detections | Per minute, and as a share of true changes |
| Memory | Profiler physical footprint, median and peak |

**Matching detections to changes.** A true change counts as detected by the first detection within 2 s after it and before the next change. Otherwise it is missed. A further detection within 200 ms of another is a repeat, because one change can fall across two 50 ms windows. Every other detection is false. Report repeats separately, and report results by trigger (counters or stacks).

## 6. Success criteria

These thresholds are judgment calls, fixed in advance.

| Criterion | Target |
| --- | --- |
| H1 | At a matched budget, error at least 10% lower on both S1 and S4, with the 95% interval below zero difference |
| No serious harm | Error no more than 10% higher on S2 and S3 |
| Profiler overhead | At most 2% of one core on S4 at the middle budget |
| Target slowdown | At most 2% on S3 at the middle budget |
| Sustained run | No upward memory trend over 60 minutes on L1 |

The 10% target is below the 12% to 21% gain in simulation, because real counters will be noisier and budgets cannot be tuned in advance. An error reduction of 10% is worth roughly 20% fewer samples, since error falls with the square root of the sample count.

Missing a target is a result to report, not a reason to change the target.

## 7. Procedure

**Before the pilot:**

- Measure the cost of one sample under the conditions below, by stack depth. The first figure is a median of 11.9 µs of profiler CPU for one thread and about 4 frames, from a single run with the Mac in normal use.
- Check whether sampling disturbs its own trigger. Run S3 at 10 and at 1000 samples per second and compare instructions per cycle. A difference near 20% would cause false triggers.
- Count counter-triggered changes on S3, where every one is false. Moving between core types is a likely cause. Give all generators the same quality-of-service class.

These checks and all tuning use separate seeds, and happen before the freeze. All of them, and every experiment, run on the Mac: GitHub's virtual machines report zero instructions and cycles, so the counter trigger never fires there.

**For each run:**

1. Record Mac model, chip, core counts, memory, macOS build, compiler version, commit and power state.
2. Use mains power, with Low Power Mode off and other apps closed. Note what could not be controlled.
3. Use release builds with no debugger attached.
4. Before each run, wait for a nominal thermal state and for system CPU to stay below 5% for 30 s.
5. Discard a 10 s warm-up, then measure for 2 minutes.
6. Do 10 runs per condition, in random order within blocks. First run a pilot of 3 to check the noise.
7. Never drop a run silently. List exclusions and reasons.

**Size.** The main study is 4 workloads × 4 policies × 3 budgets × 10 runs = 480 runs, about 16 hours of measurement plus waiting. If the pilot shows low noise, cut to 5 runs. The first pass uses the middle budget only: 160 runs, about 5.5 hours.

## 8. Analysis

- Compare policies in pairs on the same seed.
- Report the median paired difference with a bootstrap 95% interval.
- H1 is the one primary test. Report the others as supporting evidence, with Holm correction.
- Publish raw data, seeds and one script that rebuilds every table and figure.

## 9. Comparison with native tools

Run `xctrace` Time Profiler and CPU Profiler on S4 only, once Xcode is installed. Compare their function shares with the generator's ground truth, and report their overhead beside ours.

- They are a reference, not ground truth.
- They collect much more than DarwinScope does, so "lower overhead than Instruments" would be misleading.
- Recording may bring up a permission prompt. Ask the owner first.

## 10. Threats to validity

- One Mac, one chip, one macOS version.
- Every workload is ours, so results may not carry over to real applications. This follows from the target rules, and the report must say it.
- The workloads could be designed, even unintentionally, to favor the method. S2 is the check, and freezing this document first is the mitigation.
- Suspending a thread to sample it changes its timing, and may change its instructions per cycle.
- The Mac has three types of core. A thread that moves between them can change its instructions per cycle without changing its behavior.
- Programs that wait or sleep are not covered.
