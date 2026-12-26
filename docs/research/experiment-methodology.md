# Experiment methodology

Status: **frozen**, version 1, 2026-12-22. Workstream: research. Sections 2 to 8 are fixed from the merge of the pull request that set this status, before any evaluation data was collected. Record later changes in section 11 with a date and reason.

## 1. Scope

- **Main study:** adaptive call-stack sampling.
- **Secondary experiment:** adaptive sampling of process counters. Small. It was expected to be negative, and a trial has since made that less certain (H3).

**Rules for targets**

- Stack sampling targets only test programs and synthetic workloads built in this repository. The profiler launches them itself and refuses any other target.
- Never read the memory of personal applications, browsers or any other process.
- Recorded traces contain test processes only. System-wide load is stored as totals, without process names.
- Ask the owner before any step that needs administrator approval. System Integrity Protection stays on.

**How the profiler gets access.** Each test program sends its own task port to the profiler at startup, before the first workload phase begins. The profiler then samples it from outside, so overhead figures describe an external profiler. This needed no administrator prompt in a check with a C program (V17 in the [feasibility document](../api-feasibility.md), section 8). It must still be confirmed for each workload generator, including any written in Swift, before data collection.

The report must state that targets cooperate in this way. The results therefore say nothing about access to programs that do not.

## 2. Hypotheses

- **H1 (primary).** At equal profiler CPU cost, counter-triggered, confidence-targeted sampling has lower function-profile error than fixed-rate sampling with the same change detection.
- **H2.** Removing the counter trigger makes it worse on S1 and S4.
- **H3 (secondary).** Reading all process counters at 10 Hz costs less than 0.5% of one core, which leaves adaptive counter sampling nothing useful to save.

**H3 will probably turn out false.** It was written from a benchmark that read one process over and over, at 0.29 µs per read. A 20-second trial before the freeze read 422 different processes 10 times a second and took 3.6% of one core, or about 8.5 µs per process, with the Mac in normal use. H3 and its limit stay as they were first written, so that the result is judged against the original expectation. If H3 is false, C1 gains weight: it then shows whether spending the same number of reads unevenly would lower the error. It would still not show that adaptive counter sampling is worth its complexity.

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

S2 is there because its changes are hidden, so only the stack test can find them. S4 falls in between: about 40% of its changes moved instructions per cycle by less than the 20% that the trigger needs.

S1 to S4 and L1 never sleep, block or wait for input. The profiler counts samples and not CPU time, so the two agree only while the thread is running.

**Ground truth.** Each generator times its own functions with `CLOCK_THREAD_CPUTIME_ID` at phase and block boundaries, not at every call. Measure the cost of that timing, and keep it below 1%.

**Matching samples to ground truth.** The timers include everything a timed function calls. A sample therefore counts for the nearest *timed* function on its stack, not simply for the innermost function. Samples with no timed function go into an "unattributed" class, which counts as error. Report its share. In a first check with a debug build, 5 of 10,000 stacks lacked the caller of the innermost function. That matters only when the innermost function is an untimed helper.

**L1.** One run of the method at the middle budget, with the N tuned for S4, on seed 7001. One run can show a leak but not how results vary, and the report must say so. It makes no claim about error. Error, profiler CPU and disturbed seconds are reported for each 10-minute stretch, without a repeat.

**C1.** 50 single-threaded processes that switch between a burst and a pause.

- In a burst, a process computes without a break. In a pause, it sleeps.
- Each process has its own mean burst length, drawn once from 0.2 s to 5 s, evenly on a log scale. Its mean pause is nine times as long, so it is active 10% of the time and about 5 processes are active at once. That number varies.
- Burst and pause lengths are drawn from exponential distributions with those means. Each process starts in a burst with a probability of 10%.
- Every process logs the start and end of each burst, and its own CPU time at both.
- Three runs of 130 s on seeds 8001 to 8003, reading all 50 processes every 50 ms.

## 4. Policies

| Policy | Role |
| --- | --- |
| Fixed rate, 1 s window | Common practice |
| Fixed rate, with change detection | Main baseline |
| Confidence target, stack test only | Ablation for H2 |
| Confidence target, counter trigger | The method |

- **Budgets.** Low, middle and high are the profiler CPU time that the main baseline uses at 25, 50 and 100 samples per second. The middle budget decides every criterion. Cost is counted over the whole run of 130 s, including the warm-up, for every policy and workload. Samples taken during the warm-up still improve the estimate afterwards, so their cost must count. This matters most on S3, where the adaptive policies do nearly all their fast sampling in the first seconds. The other two draw an error-versus-cost curve for the baseline and the method on S1 and S4.
- **Settings of the adaptive policies.** The maximum rate is 1000 samples per second. The minimum is half the baseline's rate at that budget: 12.5, 25 and 50. The first design used 10 throughout. The [algorithm document](related-work-and-algorithm.md), section 6, explains the change.
- Randomize the gaps in all of them.
- The counter trigger uses instructions per cycle only, with the same threshold in both policies that use it. The [algorithm document](related-work-and-algorithm.md), section 4, gives the reasons.
- Tune on separate seeds. Each policy has one tuned value: the rate, or the target sample count. Never tune on evaluation seeds.
- A published policy, from Sembrant et al. or Atys, is optional and added only if the core study is finished. Without it, the report must not claim to beat published methods.
- C1 compares fixed intervals of 50, 100 and 1000 ms with a square-root split, by offline replay of the 50 ms readings. The split gets as many reads as the 100 ms policy and follows [`sim/allocation_sim.py`](sim/allocation_sim.py), with intervals between 50 ms and 5 s.

## 5. Metrics

| Metric | Definition |
| --- | --- |
| Function-profile error (primary) | L1 distance between estimated and true function shares, averaged over time. Computed at the end of every 50 ms window, against the measured shares of the phase in force. With no samples yet, the estimate is an equal share for every function |
| Profiler CPU overhead | Profiler CPU time divided by wall time over the whole run of 130 s, one core = 100% |
| Target slowdown | Relative change in work units completed per second, with and without sampling, summed over functions. Each function's units are weighted by one fixed cost, the median of its calibrated costs in the ten runs without sampling |
| Detection latency | Phase change to detection, median and p95 |
| Missed and false detections | Per minute, and as a share of true changes |
| Memory | Profiler physical footprint, median and peak |
| Counter error (C1) | Mean absolute difference between a process's estimated CPU rate and its logged one, in 50 ms steps, averaged over time and processes. A policy's estimate for a step is the mean rate between the two reads around it |
| Counter cost (H3) | CPU time to read the counters of every process the profiler may read, 10 times a second, over 60 s. Listing the processes is measured separately and does not count towards H3. Only the total cost and the number of processes are saved |

**Matching detections to changes.** A true change counts as detected by the first detection within 2 s after it and before the next change. Otherwise it is missed. A further detection within 200 ms of another is a repeat, because one change can fall across two 50 ms windows. Every other detection is false. Report repeats separately, and report results by trigger (counters or stacks).

## 6. Success criteria

These thresholds are judgment calls, fixed in advance.

| Criterion | Target |
| --- | --- |
| H1 | At the middle budget, error at least 10% lower on both S1 and S4, with the 95% interval below zero difference |
| No serious harm | Error no more than 10% higher on S2 and S3 |
| Profiler overhead | At most 2% of one core on S4 at the middle budget |
| Target slowdown | At most 2% on S3 at the middle budget |
| Sustained run | No upward memory trend over 60 minutes on L1: the median footprint of the last 10 minutes is at most 1 MB above that of minutes 5 to 15 |

The 10% target is below the 12% to 21% gain in the first simulation, because real counters will be noisier and budgets cannot be tuned in advance. An error reduction of 10% is worth roughly 20% fewer samples, since error falls with the square root of the sample count.

**Expected outcome.** In simulation with the values measured on the Mac, 10 runs met the H1 target in 100% of repetitions on S1 and 91% on S4. The model is simpler than a real Mac, so this is an upper guess and not a forecast. With the first design's minimum rate the chance on S4 was 1%.

Missing a target is a result to report, not a reason to change the target.

## 7. Procedure

**Checks done before the freeze.** The engine workstream ran these on the development Mac with seeds 9001 to 9006, in a release build. The Mac was not quiet (4% to 34% busy). The cost figures are from a later run with the Mac 90% to 95% idle.

| Question | Result | Consequence |
| --- | --- | --- |
| What does one sample cost? | Median of about 12 µs of profiler CPU at 4 frames and 73 µs at 125, one thread | None. Budgets use measured CPU time |
| Do samples match the log on S4? | Not at first: up to 14 percentage points too low for one function, because small library functions hid their caller. Within about 2.5 points after the fix | The capture also reads the link register |
| Does sampling disturb its own trigger? | Instructions per cycle on S3 differed by at most 3% between 10 and 1000 samples per second | No change |
| How often does the counter trigger fire falsely? | On S3, 0 times in 114 s at 10 per second and 9 times in 114 s at 1000, in four episodes where the target also got less CPU | Rule for disturbed runs, below |
| Are changes visible to the counters? | S1: 17 of 17. S4: 14 of 23 | New simulation, and a higher minimum rate |
| Is the maximum rate reached? | About 790 samples per second when 1000 are asked for | Budgets use measured CPU time |

**Order of work**

1. **Tune** on seeds from 5001. For each adaptive policy, workload and budget in use, set the target sample count N so that mean profiler CPU is within 5% of the baseline's. The fixed-window policy uses the baseline's rate.
   - Record traces at 1000 samples per second on seeds 5001 to 5005 of each workload.
   - Choose N by replaying the real policy code on thinned traces. Estimate cost from live fixed-rate runs at low and high rates, because one sample may cost more at a low rate.
   - Check each choice live on seeds 5006 to 5008, against the baseline on the same seeds. If the mean differs by more than 5%, correct the cost estimate, choose again and recheck, at most three times. Then keep the closest value and report the mismatch.
   - Use cost only. Do not compute error during tuning.
   - Commit the values before any evaluation run.
2. **Pilot** on seeds from 6001: S1 and S4, baseline and method, middle budget, 3 runs each. It checks the tools only. It does not change sections 2 to 6.
3. **First pass** on seeds 1001 to 1010: 4 workloads × 4 policies × 10 runs at the middle budget, and 10 runs of S3 without sampling for target slowdown. That is 170 runs.
4. **Second pass** on the same seeds: S1 and S4, baseline and method, low and high budgets. That is 80 runs.
5. L1 and C1.

A run takes about 160 s including the wait, so the first pass takes about 7.5 hours and the second about 3.5. Everything runs on the Mac: GitHub's virtual machines report zero instructions and cycles, so the counter trigger never fires there.

**For each run**

1. Record Mac model, chip, core counts, memory, macOS build, compiler version, commit and power state.
2. Use mains power, with Low Power Mode off, other apps closed and nobody using the Mac. Note what could not be controlled.
3. Use release builds with no debugger attached.
4. Before launching the workload, wait for a nominal thermal state and a quiet Mac: six 5-second averages in a row, each below 5% of all cores together. If that takes more than 10 minutes, stop the session and report it.
5. Run for 130 s. Leave the first 10 s out of the error and detection metrics, but not out of the cost.
6. Use random order within blocks. A block holds every condition once, on one seed.

**Disturbed runs.** A run is disturbed if the target got less than 90% of one core in more than 2 of its 120 one-second stretches, or if the thermal state left nominal. This is decided by a script that does not see the error. Repeat a disturbed run once, at the end of its block, and use the repeat even if it is disturbed too. Publish both, and also report the analysis with every first attempt.

Never drop a run silently. List exclusions and reasons.

## 8. Analysis

- Compare policies in pairs on the same seed.
- **Check the budget match.** If median profiler CPU of the method differs from the baseline by more than 5% on S1 or S4, compare with the baseline's error at the method's actual cost, interpolated on log scales between its three budgets. On S2 and S3, report the mismatch.
- Report the median paired difference with a bootstrap 95% interval.
- H1 is the one primary test. Report the others as supporting evidence, with Holm correction.
- Publish raw data, seeds and one script that rebuilds every table and figure.

## 9. Comparison with native tools

Run `xctrace` Time Profiler and CPU Profiler on S4 only, once Xcode is installed. Compare their function shares with the generator's ground truth, and report their overhead beside ours.

- They are a reference, not ground truth.
- They collect much more than DarwinScope does, so "lower overhead than Instruments" would be misleading.
- Recording may bring up a permission prompt. Ask the owner first.
- The [detailed plan](native-tools-plan.md) lists commands, prompts, runs and how the profiles are compared.

## 10. Threats to validity

- One Mac, one chip, one macOS version.
- Every workload is ours, so results may not carry over to real applications. This follows from the target rules, and the report must say it.
- The workloads could be designed, even unintentionally, to favor the method. S2 is the check, and freezing this document first is the mitigation.
- Suspending a thread to sample it changes its timing, and may change its instructions per cycle.
- The Mac has three types of core. A thread that moves between them can change its instructions per cycle without changing its behavior.
- Programs that wait or sleep are not covered.
- The budget is matched by tuning on each workload. A real profiler does not know its workload in advance, so this shows what the method can do, not what it does untuned.
- **The saving is small in absolute terms for these targets.** They have one thread and shallow stacks, so even about 790 samples per second costs roughly 1% of a core. At the measured costs the same rate would take about 6% with 125 frames and about 8% with eight threads. Those cases are where adapting could matter, and this study does not test them.
- The minimum rate was raised after seeing how many of S4's changes are hidden. That used pre-pilot seeds and simulation only.
- A trial of the H3 measurement was seen before the freeze. H3 was not changed.

## 11. Changes after the freeze

### Memory pressure is recorded

| Date | Change | Reason |
| --- | --- | --- |
| 2026-12-22, before any tuning, pilot or evaluation run | Memory pressure level and swap in use of the whole Mac are recorded: once a second in every run from the pilot on, and every 10 s in a separate log during tuning | A trial met memory pressure at warning level, which the check before each run does not look at. Pressure could shift instructions per cycle, which the method uses as its trigger |

This only adds a measurement. It does not stop, repeat or exclude a run, and no hypothesis, target or criterion changed. The report states how much of the time each condition was under pressure.

### The profiler wakes up on time

| Date | Change | Reason |
| --- | --- | --- |
| 2026-12-24, before any tuning, pilot or evaluation run | The profiling thread waits with a strict timer (`kevent64` with `NOTE_CRITICAL`). Its scheduling and priority stay the same | macOS ends ordinary waits late to save power, most of all with the display off. Samples came late, and fewer came than were asked for |

A trial with the screen locked failed its limits for the sampling rate, which had been set beforehand. After the change it passed with the same limits:

| Measured on the development Mac | Before | After |
| --- | --- | --- |
| Samples per second when 50 are asked for, screen locked | 34 to 37 | 47 to 51 |
| Samples per second when 1000 are asked for, screen locked | 660 and 663 | 958 |
| Longest 50 ms window at 50 per second, screen locked | 60.0 ms | 50.1 ms |
| Profiler CPU on S4 at 50 per second, share of one core | 0.07% and 0.08% | 0.11% and 0.12% |
| Profiler CPU on S4 at 1000 per second | 0.94% and 1.00% | 1.55% and 1.61% |

The problem is not limited to a locked screen. In earlier trials whose screen state was not recorded, 50 per second gave about 40, and one window in ten lasted about 60 ms.

What this means for the study:

- **No hypothesis, target, criterion or policy setting changed.** Every policy waits in the same way, so the change favors none by design.
- **Budgets keep their definition but cost more CPU time**, because the baseline now takes nearly all the samples it asks for. Each sample also costs about 10% more.
- **Tuning, pilot and evaluation must all use the strict timer.** Values tuned with one kind of wait do not hold for the other.
- **Some results in section 7 describe the old waits:** about 790 samples per second at most, and the number of false triggers. The expected outcome in section 6 was simulated with that maximum rate, and has not been simulated again.
- **Sampling still does not disturb the trigger.** On S3, instructions per cycle differed by at most 0.14% between 10 and 1000 samples per second. There were no false triggers in 72 s at either rate, where the old check had 9 in 114 s at 1000. That check used longer blocks on a busier Mac, so the strict timer may not be the only reason.
- The other measuring programs, C1 and H3, still wait the old way. They need the same change before they run.

### Other apps stayed open during tuning

Section 7 asks for other apps to be closed. In the tuning session that began on 2026-12-24 they were left open but unused. Memory pressure was at warning level for the first 6 minutes, during the first trace runs, and normal for the remaining 4.8 hours. The check for a quiet Mac before each run still applied, and no run was disturbed. Tuning looks only at CPU cost, never at error. The report must repeat this.

### Two tuned values missed the 5% limit

This is not a change, but the outcome that section 7 provides for. It is written down here before the pilot, so that nobody can choose its meaning after seeing results.

Ten of the twelve tuned sample counts came within 5% of the baseline's CPU cost. The two for S3 did not within three rounds, so the closest value stays: 431 samples for both adaptive policies. The method then cost 6.0% less than the baseline, and the ablation 11.4% less. S3's cost varies a lot between runs: on the same three seeds, 491 samples cost more than 522.

- **The "no serious harm" criterion for S3 stays as written:** error at most 10% higher, without a correction for cost. Section 8 asks only to report the mismatch there.
- A lower cost means fewer samples, which should raise the method's error. So the mismatch makes this criterion harder to meet, not easier. As a rough guide, 6% fewer samples raise the error by about 3%.
- If the criterion is missed, the report says so. It may mention the mismatch, but not use it to turn a miss into a pass.
- On S3 the ablation is cheaper than the method by about 6%, so a comparison between those two there is not at equal cost.
- H1 depends on S1 and S4 only, and is not affected.

### Outcome of the pilot

This is not a change either. It is written down after the pilot and before the first evaluation run.

The pilot ran on 2026-12-25: 12 runs of S1 and S4 on seeds 6001 to 6003. All runs finished, all replays matched, and none was disturbed. The fixed-rate runs took 49 to 50 samples per second. The analysis script read all of the data. Error was not used for any decision.

**The method cost less than the baseline:** the median was 9% lower on S1 and 14% lower on S4. The cause is most likely the number of phases, not a fault:

- After each change that it notices, the method samples fast for a short time. The more changes a run has, the more it costs. The baseline's cost does not depend on that.
- By the design of the workloads, a run has 34 phases on average (simulated from the length distribution, without using any evaluation seed). On S4, the three seeds of the live checks in tuning had 43 on average, and the pilot's had 31.
- Over the six runs of each workload, cost followed the number of phases closely (correlation 0.99 on S1 and 0.94 on S4).

From this, the method should cost about 2% less than the baseline on S1 in the evaluation, and about 9% less on S4. These are rough estimates from six runs each.

- **The tuned values stay.** The pilot may not change them.
- **The rule for a mismatch in section 8 will probably apply to S4.** The method is then compared with the baseline's error at the same cost, interpolated between the baseline's three budgets. Two of those budgets are measured in the second pass, so H1 may have no verdict after the first pass.
