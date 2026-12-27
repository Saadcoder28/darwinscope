# DarwinScope

A native system profiler and performance observability engine for macOS on Apple Silicon, written in Swift.

DarwinScope reads CPU, memory and process data directly from the Darwin kernel, without root access or third-party dependencies. It treats measurement quality as a feature: it reports what each snapshot cost to collect, shows gaps as gaps, and never presents a refused reading as zero.

**The adaptive stack sampling is measured, not just claimed.** At equal profiling cost, its profiles had **30% lower error** than fixed-rate sampling with the same change detection on a program with clear phases, and **14% lower error** on one that runs real algorithms. It used about **0.1% of one core**. The success criteria were set before the data was collected, and the [evaluation report](docs/research/evaluation-report.md) gives every result, including the two workloads that did not decide the outcome and the target that was missed.

These are medians of ten paired runs per program, part of 250 controlled runs on an Apple M6. All test programs are this project's own, so other programs may behave differently.

> **Status:** the command-line tool and the app show live data from the Mac they run on. `dscope profile` samples the call stacks of programs that are built to allow it, such as this repository's test programs.

## What works today

| Area | State |
| --- | --- |
| Per-core CPU load, grouped by core type | Working, in the app and `dscope` |
| Memory usage, swap and memory pressure | Working, in the app and `dscope` |
| Per-process CPU and memory | Working, in the app and `dscope`, for the user's own processes |
| Per-process disk activity and power estimate | Working, in the app and `dscope --json` |
| Network traffic per interface | Working, on the app's dashboard and in `dscope`. Not in saved history. No figures per process |
| Thread list for one selected process | Working, in `dscope` only. Turned off in the app on live data |
| Live charts | Working, in the app |
| Bottleneck detection | Working, in `dscope` and on the app's Diagnostics screen: busy cores, memory pressure, growing swap, and processes with lasting CPU use, disk use or memory growth |
| History saved to disk | Working: total CPU, memory and swap for up to 30 days, in the app and with `dscope --save`, which also records the largest processes |
| Session reports | Export from the app as a Markdown summary, or as JSON with every reading |
| Call-stack sampling | Working, with `dscope profile`, for programs that are built to hand over access to themselves. The app's Profile screen offers this repository's three test programs |
| Adaptive sampling | Working, the default of `dscope profile` and the app's Profile screen. Evaluated on our own test programs |
| Controlled experiments | Done: 250 runs, a one-hour run, a process-counter experiment and a comparison with Apple's Time Profiler |
| Own cost | Measured at one snapshot per second: `dscope` uses 0.8% of a core and about 5 MiB, the app 3.6% to 7.3% of a core. Measured before the latest two fixes. [All figures](docs/architecture.md#7-what-measuring-costs) |

## Quick start

Requires an Apple Silicon Mac with macOS 15 or later and Swift 6.3 or later. The Xcode Command Line Tools are enough. So far it has been run by hand on one machine, an Apple M6 with macOS 27.2.1 and Swift 6.4.4. GitHub Actions builds and tests it with Swift 6.3.3.

```sh
git clone https://github.com/Saadcoder28/darwinscope.git
cd darwinscope
```

**Live system data in the terminal**

```sh
swift run -c release dscope                       # one snapshot per second
swift run -c release dscope --interval 250 --top 5
swift run -c release dscope --count 10 --json     # one JSON object per snapshot
swift run -c release dscope --pid <pid>           # threads of one of your processes
swift run -c release dscope --save history.sqlite      # also record history, with process names
swift run -c release dscope --history history.sqlite   # show the last hour of it
```

**Where a program spends its time**

```sh
swift run -c release dscope profile SyntheticWorkload 75             # adaptive sampling for 10 s
swift run -c release dscope profile --rate 100 SyntheticWorkload 75  # 100 samples per second
```

This starts the program, samples its call stacks and lists its functions by share of time. The test program here spends 75% of its work in one function and 25% in another.

Your own program can be profiled by path if it links the `CDarwinShim` library and calls `ds_hand_over_task()` when it starts. Any other program is ended after 5 seconds without having been sampled.

**The app**

```sh
App/Scripts/swift.sh run DarwinScope                 # live data
App/Scripts/swift.sh run DarwinScope --sample-data   # invented data, for screenshots and demos
App/Scripts/swift.sh run DarwinScope --screen profile   # open on another screen
App/Scripts/bundle.sh                                # build App/.build/DarwinScope.app
```

## Architecture

```mermaid
flowchart LR
  K[Darwin kernel] --> C[Collectors]
  C --> L[LiveTelemetrySource]
  L --> D[dscope]
  L --> A[SwiftUI app]
  M[MockTelemetrySource] -. sample data .-> A
  W[Program built to allow it] -- hands over its task port --> S[StackProfiler]
  P[SamplingPolicies] -- sampling rate --> S
  S --> D
  S --> A
  S --> R[ExperimentRunner]
```

The app's views and state depend only on a small shared interface, not on the engine, so they can be tested with sample data.

| Path | Contents |
| --- | --- |
| [`Sources/DarwinScopeTelemetry`](Sources/DarwinScopeTelemetry) | Snapshot types and the `TelemetrySource` protocol. Makes no system calls |
| [`Sources/DarwinScopeEngine`](Sources/DarwinScopeEngine) | Collectors, scheduling, thread inspection and stack capture |
| [`Sources/DarwinScopeStore`](Sources/DarwinScopeStore) | Aggregated history in a local SQLite database |
| [`Sources/DarwinScopeDiagnostics`](Sources/DarwinScopeDiagnostics) | Rules that find bottlenecks in snapshots |
| [`Sources/SamplingPolicies`](Sources/SamplingPolicies) | Fixed and adaptive sampling policies. Pure functions, no system calls |
| [`Sources/CDarwinShim`](Sources/CDarwinShim) | C code for launching a program and reading its stacks. Programs that want to be profiled link it too |
| [`Sources/dscope`](Sources/dscope) | Command-line tool |
| [`Sources/SyntheticWorkload`](Sources/SyntheticWorkload) | Test program with a known split of CPU time |
| [`Sources/WorkloadSupport`](Sources/WorkloadSupport) | Runs seeded phases of work and logs the true time in each function |
| [`Sources/PhaseWorkload`](Sources/PhaseWorkload) | Experiment workloads S1 to S3, with changes that the counters show, changes that they miss, and none |
| [`Sources/AlgorithmWorkload`](Sources/AlgorithmWorkload) | Experiment workload S4, a Swift program that sorts, compresses and hashes |
| [`Sources/BurstWorkload`](Sources/BurstWorkload) | One process of experiment workload C1, which computes in bursts and sleeps in between |
| [`Sources/StoreBenchmark`](Sources/StoreBenchmark) | Measures the cost of recording, storing and reading history |
| [`Sources/StackBenchmark`](Sources/StackBenchmark) | Measures the cost of a stack sample |
| [`Sources/ExperimentSupport`](Sources/ExperimentSupport) | Plan, conditions and data of the sampling experiments |
| [`Sources/ExperimentRunner`](Sources/ExperimentRunner) | Runs the [sampling experiments](Experiments/README.md) and saves their raw data |
| [`Sources/CounterCheck`](Sources/CounterCheck) | Measures whether sampling disturbs instructions per cycle, and how often that causes false changes |
| [`Sources/FeasibilityChecks`](Sources/FeasibilityChecks) | Records the kernel behavior that the engine relies on |
| [`App`](App) | SwiftUI app, in its own package |
| [`docs`](docs) | Research, architecture and experiment design |

### Design choices

- **One call for most process data.** `proc_pid_rusage` supplies CPU time, memory, disk activity and energy without special permission for the user's own processes.
- **A process is its PID plus its start time**, because macOS reuses PIDs.
- **Rates use measured time**, not the requested interval.
- **Bounded queues.** A slow consumer loses the oldest snapshots, and the loss is visible in the sequence numbers.
- **Undocumented kernel limits are respected.** For example, macOS limits how often third-party apps get fresh memory statistics, so DarwinScope reads them about once a second.

The [architecture document](docs/architecture.md) covers storage, overhead budget and failure handling. The [debugging history](docs/debugging-history.md) describes the faults we found, how they were fixed and which were never explained.

To understand the code, start with the [code walkthrough](docs/code-walkthrough.md), which covers every source file. The [technical deep dive](docs/technical-deep-dive.md) explains how the difficult parts work, from reading a stack to the adaptive method.

## Research

The research question is whether a profiler can sample call stacks less often without losing accuracy. The method samples quickly until a profile is precise enough, slows down, and speeds up again when inexpensive process counters show a change.

At equal profiling cost, the method was compared with fixed-rate sampling that uses the same change detection. Medians of ten paired runs on an Apple M6:

| Test program | Profile error | 95% interval |
| --- | --- | --- |
| S1: changes that the counters show | **29.9% lower** | 22.9% to 32.5% lower |
| S4: real algorithms in changing order | **14.0% lower** | 8.7% to 23.3% lower |
| S2: changes that the counters miss | 15.5% lower | 12.0% to 17.5% lower |
| S3: no changes | 2.5% higher, no clear difference | 10.4% lower to 11.8% higher |

![Profile error against profiler CPU for S1 and S4](docs/research/results/error-against-cost.png)

- **Overhead was about 0.1% of one core** at 50 samples per second. The test programs have one thread and shallow stacks, so the saving is small in absolute terms.
- **One expectation was wrong.** Reading the counters of all processes 10 times a second took 2.79% of a core, not under 0.5%. An adaptive way of reading them was 6% to 8% less accurate than a fixed interval.
- **Compared with Apple's Time Profiler**, over whole runs of S4, both tools came close to the true CPU times. No function was off by more than 0.6 percentage points with Time Profiler, 0.2 with DarwinScope at the same rate, and 1.7 with the adaptive method, which took about 5% of the samples. DarwinScope's stack reading had been corrected on this very program, and it slowed the program more (1.4% against 0.3%), so this does not make it the better tool. The [report](docs/research/evaluation-report.md#9-comparison-with-time-profiler) explains why.
- **These are our own test programs on one Mac.** The results may not carry over to other programs.
- **The idea builds on earlier work**, especially Sembrant et al. (2011). The aim is a measured evaluation on macOS, not a new class of algorithm.
- **Success thresholds were written down before data was collected**, and every result is reported, including the negative ones.
- **A rehearsal already paid off.** Comparing trial samples with a test program's own timing showed that small library routines hid their caller, so one function got 66% of the samples when it used 79% of the time. The capture now reads the link register too. In a later check, samples gave 78% for a true 79%.

| Document | Contents |
| --- | --- |
| [Research report](docs/research/report.md) | **Start here.** Question, earlier work, method, results, failures and limits in one document |
| [API feasibility](docs/api-feasibility.md) | Which macOS APIs are usable, their permissions and their accuracy limits |
| [Related work and algorithm](docs/research/related-work-and-algorithm.md) | Prior research, candidates and simulation results |
| [Experiment methodology](docs/research/experiment-methodology.md) | Workloads, baselines, metrics and success thresholds. Fixed since 22 December 2026 |
| [Evaluation report](docs/research/evaluation-report.md) | Every result, limitations and how to reproduce them |
| [Running the experiments](Experiments/README.md) | Steps, duration and data format |
| [Experiment analysis](docs/research/analysis/README.md) | The script that turns raw data into tables and verdicts |

## Testing

```sh
scripts/test.sh             # engine and shared interface
App/Scripts/swift.sh test   # app
```

GitHub Actions builds and tests the engine and the app on macOS 26 for pull requests that change code. It skips the engine's own tests when only the app changes, and does not run again after a merge.

## Privacy and security

- Everything stays on the Mac. There is no network code.
- On live data, the app saves total CPU, memory and swap use to `~/Library/Application Support/DarwinScope`, in a file that only the user's own account can read. It saves no process names. The History screen can delete everything.
- `dscope --save` also records the names and paths of the largest processes, but only in the file that the user names. Only that user's account can read it.
- Exported reports leave out process names unless the user includes them.
- DarwinScope does not need root, private entitlements or changes to System Integrity Protection.
- The app cannot read the threads of any process on live data. `dscope --pid` reads only the process it is given.
- Stack sampling accepts only programs that DarwinScope launched itself and that are built to hand over access to themselves. Running apps and all other programs stay out of reach, and no administrator approval is needed.

## Known limitations

- Detailed metrics are unavailable for processes owned by other users, including system daemons. They are listed as restricted.
- Processes that start and exit between two snapshots are not seen.
- CPU counters can lag by about 10 ms, so very short sampling intervals carry visible error.
- Core types come from undocumented device data. They are reported as unknown if they disagree with the documented core counts.
- Stack sampling has been tried on C and Swift test programs from this repository only. It needs code built with frame pointers.
- `dscope profile` and the Profile screen differ from the evaluated setup: they use one general precision target and tell apart every function, so the measured accuracy may not carry over.
- They count waiting as time too, so a function that sleeps can come out on top.
- Swift function names are readable on macOS 27 with Swift 6.4 or later. Elsewhere they stay in the compiler's encoded form.
- Network rates have not been compared with another tool. The byte counters were checked by sending a known amount over loopback.
- Traffic of a virtual machine with a network adapter of its own can be counted twice in the network total.
- Bottleneck limits are judgement, not measured. High use can be real work, such as a build, and the rules cannot tell the difference.
- The app has not been tested by listening with VoiceOver. Its controls have accessibility names.
- In one of three tries by hand, "Show Process" on the Diagnostics screen opened the wrong finding. The cause is not known.
- Saving a report has been tried only in the folder that the save panel opens on.
- The app's memory grew from 140 to 164 MiB within a four-hour run. The likely cause is fixed, but no long run has confirmed it yet.
- `dscope --save` wrote about 1.5 GB to disk in four hours. It now writes less often, about a third as much in a simulation. A crash can lose up to a minute of history.

## Roadmap

Later: [hardware diagnostics and automated system validation](docs/roadmap.md)
