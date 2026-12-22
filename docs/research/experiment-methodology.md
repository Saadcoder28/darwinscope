# Experiment methodology

Status: draft 1, 2026-12-21. Workstream: research. Freeze sections 2 to 6 in Git **before** collecting any evaluation data. Record later changes with a date and reason.

## 1. Two kinds of experiment

- **Replay.** Record a dense trace once, then run every policy over the same trace offline. This removes run-to-run noise, so it is the main test of accuracy. It cannot show real overhead.
- **Live.** Run each policy for real. This is the main test of overhead, latency and stability. It is noisier.

**Scope.** The [algorithm document](related-work-and-algorithm.md), section 7, recommends applying the adaptive budget to stack sampling, because process counters turned out to be very cheap to read. H1 to H3 follow that. The counter engine is evaluated as a fixed-rate system (H4, H5).

A claim needs both: better accuracy in replay, and the same or lower cost live.

## 2. Hypotheses

- **H1 (primary).** At equal profiler cost, square-root allocation of stack samples has lower function-time error than fixed-rate sampling.
- **H2.** It also has lower error than an Atys-style policy.
- **H3.** Steering stack samples with cheap counters lowers cost at equal error.
- **H4.** The engine keeps to its CPU budget under sustained load.
- **H5.** For counters, error falls with shorter intervals only down to a floor set by counter freshness.

## 3. Workloads

All generators live in this repository, take a seed, and log every phase change with `mach_absolute_time`.

| ID | Workload | Tests |
| --- | --- | --- |
| W1 | Idle desktop | Floor cost |
| W2 | Steady compute on some cores | Best case for slow sampling |
| W3 | Random on-off bursts, 20 ms to 2 s | Main counter accuracy test |
| W4 | Periodic bursts near the sampling period | Aliasing |
| W5 | 100 processes, 5 active, active set rotates | Allocation and adaptation |
| W6 | Processes living 10 ms to 1 s | Discovery blind spot |
| W7 | Memory growth, then release | Footprint tracking |
| W8 | More runnable threads than cores | Behavior under contention |
| W9 | A real build of a pinned open-source project | Realism |
| W10 | All targets behave alike | **Expected worst case** for the method |
| W11 | Threads with known function-time ratios, some skewed and some even | Main stack accuracy test |
| W12 | W11, with ratios that change partway | Stack adaptation |

W4 and W10 are included because the simulation predicts little or no benefit there.

**Ground truth.** Generators record their own `CLOCK_THREAD_CPUTIME_ID` at each phase boundary. For W9 there is no true answer, so use the densest trace as reference and call it a reference.

## 4. Policies and settings

- Counters: fixed rate at 50, 100, 250, 500, 1000 and 2000 ms
- Stacks: fixed rate at 1, 2, 5, 10 and 20 ms, with randomized gaps
- Stacks: Atys-style, adapted to macOS. Document the adaptation
- Stacks: square-root allocation, with and without counter steering
- Oracle, replay only, as an upper reference

Tune parameters on separate seeds and never on evaluation seeds. Give each baseline the same tuning effort.

## 5. Metrics

| Metric | Definition |
| --- | --- |
| CPU overhead | Engine CPU time divided by wall time, one core = 100% |
| Target slowdown | Change in a fixed-work task's completion time, with and without profiling |
| Memory overhead | Engine physical footprint, median and peak |
| Wakeups | Engine wakeups per second |
| Measurement error | Time-weighted root mean squared error of CPU load, in percentage points |
| Function-time error | Sum of absolute differences between estimated and true share of time per function |
| Detection latency | Phase change to the first sample that reveals it, median and p95 |
| Burst recall and precision | Bursts found, and false detections |
| Sampling efficiency | Error reduction against the slowest fixed rate, per CPU-millisecond spent |
| Sustained behavior | Drift of all of the above over 60 minutes |

Report the whole error-versus-overhead curve for each policy, not one chosen point.

## 6. Success criteria

These thresholds are judgment calls, fixed in advance:

| Criterion | Target |
| --- | --- |
| H1 | At a matched budget, error at least 20% lower on W11 and W12, with the 95% interval excluding zero |
| No serious harm | Error no more than 10% higher on any workload |
| Overhead | Below 1% of one core at default settings on W1 |
| Budget | Exceeded in fewer than 1% of 10 s windows on W8 |
| Memory | No upward trend over 60 minutes |
| Target slowdown | Below 1% on W2 |

Missing a target is a result to report, not a reason to change the target.

## 7. Procedure

1. Record Mac model, chip, core counts, memory, macOS build, Xcode version, commit and power state.
2. Use mains power, Low Power Mode off, fixed display brightness, other apps closed. Note what could not be controlled, such as Spotlight.
3. Release build. No debugger attached.
4. Before each run, wait until thermal state is nominal and system CPU is below 5% for 30 s. Log both.
5. Discard a 20 s warm-up. Measure 5 minutes, or 60 for sustained runs.
6. At least 10 live runs per condition, in random order within blocks. Use a pilot to check whether 10 is enough for a 20% effect.
7. Never drop a run silently. List exclusions and reasons.

## 8. Analysis

- Compare policies in pairs on the same seed or block.
- Report the median paired difference with a bootstrap 95% interval.
- H1 is the one primary test. Apply Holm correction to the others.
- Publish raw data, seeds and one script that rebuilds every table and figure.

## 9. Comparison with native tools

Instruments and `xctrace` need full Xcode, which is not installed on the development Mac as of 2026-12-21. `top` and `sample` do not.

| Tool | Comparable for | Not comparable for |
| --- | --- | --- |
| `top`, Activity Monitor | Per-process CPU and overhead at the same interval | Stacks |
| `xctrace` Time Profiler and CPU Profiler | Hot functions in our own test programs, overhead | Hundreds of processes over hours |
| `sample` | Hot functions in our own test programs | Continuous monitoring |

These tools do different jobs. "Lower overhead than Instruments" would be misleading, because Instruments collects far more. Also, one timer-based profiler does not validate another. Use generators with known function-time ratios as truth.

## 10. Threats to validity

- One Mac, one chip, one macOS version. Results may not generalize.
- Dense recording perturbs the system being recorded.
- Counter freshness (check V6) limits how good any reference trace can be.
- Synthetic workloads may favor the method. W9 and W10 are there to counter that.
- The authors of the method also run the evaluation. Freezing this document first is the mitigation.
