# DarwinScope

**A native system profiler and performance observability engine for macOS on Apple Silicon.**

![macOS 15 or later](https://img.shields.io/badge/macOS-15%2B-black)
![Apple Silicon](https://img.shields.io/badge/Apple%20Silicon-arm64-black)
![Swift 6.3 or later](https://img.shields.io/badge/Swift-6.3%2B-orange)
![No third-party dependencies](https://img.shields.io/badge/dependencies-none-brightgreen)
[![MIT license](https://img.shields.io/badge/license-MIT-blue)](LICENSE.md)

DarwinScope reads CPU, memory, network and process data straight from the Darwin kernel, and samples the call stacks of programs that opt in. It decides for itself when to sample fast and when to slow down. It is written in Swift and C, with a SwiftUI app and a command-line tool, and needs no root access.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/profile-dark.png">
  <img src="docs/images/profile-light.png" alt="The Profile screen: the sampling rate rises at each change of the program and falls in between" width="760">
</picture>

*The app's Profile screen: the sampling rate jumps when the program changes and falls in between. All screenshots show invented sample data, not measurements.*

**Contents:** [Why](#why-darwinscope) · [Features](#features) · [Screenshots](#screenshots) · [Results](#results) · [Install](#install) · [Command line](#command-line) · [Architecture](#architecture) · [Adaptive sampling](#adaptive-sampling) · [Research](#research) · [Development](#development) · [Documentation](#documentation)

## Why DarwinScope

A sampling profiler interrupts a program many times a second and notes which function is running. More samples give a more precise profile, but the gain shrinks: half the error takes four times the samples. A fixed rate therefore wastes samples while a program does the same thing for a while, and has too few just after it changes.

DarwinScope spends its samples where they teach the most. It samples fast until a profile is precise enough, slows down, and starts again when the program changes its behavior.

What sets it apart:

- **Checked against known answers.** The test programs time their own functions, so the error of a profile can be measured. The limits for success were written down before the data was collected.
- **Changes noticed almost for free.** Instructions per cycle come from a public macOS call and show many changes within one or two sampling windows. A statistical test on the stacks looks for the rest.
- **Honest readings.** A process that macOS refuses to show is marked as restricted, never as 0%. Gaps stay gaps, and every snapshot reports what it cost.
- **No special rights.** No root, no private entitlements, no change to System Integrity Protection. A program has to hand over access itself before its stacks can be read.

## Features

| | |
| --- | --- |
| **System** | CPU load per core and core type, memory, swap, memory pressure and network traffic per interface |
| **Processes** | CPU, memory, disk activity and estimated power of the user's own processes. Thread list with `dscope --pid` |
| **Stack profiling** | Adaptive or fixed rate, with function names, for C and Swift programs that opt in |
| **Bottleneck detection** | Busy cores, memory pressure, growing swap, and processes with lasting CPU, disk use or memory growth |
| **History** | Up to 30 days in a local SQLite database, at three resolutions |
| **App** | Live charts, process table with search and sorting, history, diagnostics, profiling and export to Markdown or JSON |
| **Command line** | Live view, JSON output, recording, history and profiling |

## Screenshots

All of them show the app's invented sample data.

**Dashboard:** CPU, memory and network, load per core, and the busiest processes

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/dashboard-dark.png">
  <img src="docs/images/dashboard-light.png" alt="Dashboard with charts for CPU, memory and network, load per core, and the busiest processes" width="700">
</picture>

**Processes:** the list with an inspector. A lock marks processes whose figures macOS restricts

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/processes-dark.png">
  <img src="docs/images/processes-light.png" alt="Process list with one process selected and charts of its CPU and memory" width="760">
</picture>

<details>
<summary><b>History and diagnostics</b></summary>

**History:** CPU, memory and swap over time

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/history-dark.png">
  <img src="docs/images/history-light.png" alt="History screen with charts for CPU, memory and swap" width="700">
</picture>

**Diagnostics:** each finding with its evidence and advice

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/diagnostics-dark.png">
  <img src="docs/images/diagnostics-light.png" alt="Diagnostics screen with two findings, their evidence and advice" width="760">
</picture>

</details>

## Results

All figures come from one Apple M6 with macOS 27.2.1 and this repository's own test programs. Other programs and machines may behave differently.

### Accuracy at equal cost

Adaptive sampling against fixed-rate sampling **with the same change detection and the same CPU cost**. Medians of ten paired runs of 130 s:

| Test program | Profile error | 95% interval |
| --- | --- | --- |
| **S1:** changes that the counters show | **29.9% lower** | 22.9% to 32.5% lower |
| **S4:** real algorithms in changing order | **14.0% lower** | 8.7% to 23.3% lower |
| **S2:** changes that the counters miss | **15.5% lower** | 12.0% to 17.5% lower |
| **S3:** no changes | No clear difference | 10.4% lower to 11.8% higher |

![Profile error against profiler CPU for S1 and S4](docs/research/results/error-against-cost.png)

The figure for S4 is corrected for a difference in cost, by a rule fixed in advance. Without the correction it is 10.0%.

### Cost

| What | Measured |
| --- | --- |
| Adaptive stack sampling, evaluated setup on S4 | 0.10% of one core |
| Capturing one stack of 4, 35 and 125 frames | About 12, 29 and 73 µs of CPU |
| `dscope`, one snapshot per second | 0.8% of one core, 4.6 MiB |
| App, overview and process list | 3.6% and 7.3% of one core, about 100 MiB |
| `dscope --save`, written to disk in four hours | 0.59 GB, 62% less than before (1.55 GB), by writing once a minute instead of every 10 s |

The figures for `dscope` and the app are from two-minute runs. Over hours, `dscope` stayed level and the app's memory [grows slowly](docs/limitations.md#open-problems). The [architecture document](docs/architecture.md#7-what-measuring-costs) has ranges, conditions and the four-hour runs.

### Next to Apple's Time Profiler

Profiles of whole 120-second runs of S4, compared with the program's own timing. Medians of five runs:

| | Time Profiler | DarwinScope, 1000 per second | DarwinScope, adaptive |
| --- | --- | --- | --- |
| Largest error in one function, percentage points | 0.40 | 0.10 | 0.88 |
| Samples taken | 119,900 | 115,400 | 5,600 |
| Slowdown of the program | 0.3% | 1.4% | 0.7% |

All three were close to the truth. Time Profiler serves here as a reference and not as a rival: it works on any program and slows it less, and DarwinScope's stack reading had been corrected on this very program. [Details](docs/research/evaluation-report.md#9-comparison-with-time-profiler)

## Install

Needs an Apple Silicon Mac with macOS 15 or later, and Swift 6.3 or later. The Xcode Command Line Tools are enough:

```sh
xcode-select --install        # if they are missing
git clone https://github.com/Saadcoder28/darwinscope.git
cd darwinscope
swift build -c release
```

**Start the app**

```sh
App/Scripts/swift.sh run DarwinScope                 # live data from this Mac
App/Scripts/swift.sh run DarwinScope --sample-data   # invented data, for a demo
App/Scripts/bundle.sh                                # build App/.build/DarwinScope.app
```

## Command line

**Watch the system**

```sh
swift run -c release dscope                              # one snapshot per second
swift run -c release dscope --interval 250 --top 5       # faster, with the 5 busiest processes
swift run -c release dscope --count 10 --json            # one JSON object per snapshot
swift run -c release dscope --pid <pid>                  # threads of one of your processes
```

**Record and look back**

```sh
swift run -c release dscope --save history.sqlite        # also stores names of the largest processes
swift run -c release dscope --history history.sqlite --last 30
```

**See where a program spends its time**

```sh
swift run -c release dscope profile SyntheticWorkload 75             # adaptive, for 10 s
swift run -c release dscope profile --rate 100 SyntheticWorkload 75  # 100 samples per second
```

```
SyntheticWorkload, 10.0 s with adaptive sampling
455 samples, 0 changes of behavior seen, program used 1.00 cores
Sampling cost 0.098% of one core, not counting the program's pauses

   time  samples  function
  76.5%      347  work_a
  23.5%      108  work_b
```

This test program was asked to spend 75% of its time in `work_a`.

`SyntheticWorkload`, `PhaseWorkload` and `AlgorithmWorkload` come with the repository. **To profile a program of your own,** link the `CDarwinShim` library, call `ds_hand_over_task()` when it starts, and pass its path to `dscope profile`. Any other program is ended after 5 seconds without having been sampled.

## Architecture

```mermaid
flowchart TB
  App[SwiftUI app] --> Mon
  App --> Prof
  CLI[dscope] --> Mon
  CLI --> Prof
  Run[ExperimentRunner] --> Prof
  App --> Keep[Store and Diagnostics<br/>history, bottleneck rules]
  CLI --> Keep
  Mon[Collectors and Sampler<br/>system telemetry] --> Kernel
  Prof[StackProfiler and Symbolizer] <--> Pol[SamplingPolicies<br/>pure functions]
  Prof --> Shim[CDarwinShim<br/>launch, port handover, stack capture]
  Shim --> Kernel[(Darwin kernel<br/>Mach, libproc, sysctl)]
```

All parts share one set of value types, `DarwinScopeTelemetry`. The app's views and state depend on those types and not on the engine, so they run on invented data in tests.

### Telemetry pipeline

```mermaid
flowchart LR
  K[(Kernel counters)] --> C[Collectors<br/>CPU, memory, network, processes]
  C --> S[Sampler<br/>counters to rates]
  S -- newest 8 snapshots --> V[Live view]
  V --> R[Ring buffers<br/>charts]
  V --> B[Bottleneck detector]
  V -- up to 60 waiting --> T[TelemetryStore]
  T -- once a minute --> Q[(SQLite<br/>1 s, 10 s, 1 min)]
```

- **Rates use measured time**, not the requested interval, and a process is its PID plus its start time.
- **Queues are bounded.** A slow consumer loses the oldest snapshots, and gaps in the sequence numbers show it.

### How a program is profiled

```mermaid
sequenceDiagram
  participant P as Profiler
  participant T as Program
  participant A as Policy
  P->>T: Launch, with a port to answer on
  T->>P: Own task port
  P->>P: Check that it belongs to the launched PID
  loop Every 50 ms
    loop At random moments
      P->>T: Suspend, read registers and frames, resume
    end
    P->>A: Functions seen, instructions per cycle
    A->>P: Sampling rate for the next window
  end
```

The program offers its own task port, so no debugger entitlement or administrator is involved, and running apps stay out of reach.

## Adaptive sampling

```mermaid
flowchart TD
  W[A window of 50 ms ends] --> I{Instructions per cycle<br/>more than 20% off?}
  I -- yes --> N[Drop the older samples<br/>and start a new profile]
  I -- no --> S{Do the stacks of the last second<br/>differ from the earlier ones?<br/>tested 5 times a second}
  S -- yes --> O[Keep only the last second]
  S -- no --> E
  N --> E{Enough samples<br/>for the target precision?}
  O --> E
  E -- no --> F[Up to 1000 samples per second]
  E -- yes --> L[Minimum rate]
  F --> G[Budget guard<br/>at most 5% of a core]
  L --> G
  G --> W
```

- **Enough** follows from the standard error of a share, √(p(1 − p)/n). With 200 samples, a function at 50% is known to about 3.5 percentage points.
- **The stack test** is a two-sample chi-square test.
- **The policy is a pure value** without a clock or system calls, so recorded runs can be replayed and give the same decisions.
- **Profiles are averaged over time, not over samples.** Otherwise the moments after a change, with the most samples, would count too much.

`dscope profile` and the app aim for 200 samples for every program. The study tuned that number for each test program, so its accuracy figures describe the evaluated setups and not this general setting. The [technical deep dive](docs/technical-deep-dive.md) explains each step.

## Research

**Question:** can a profiler sample call stacks less often without losing accuracy, using only what macOS gives to ordinary programs?

**Method:** 250 controlled runs of 130 s, with four sampling policies on four test programs at up to three budgets. Hypotheses, limits and the analysis were fixed first. Cost was matched without looking at errors, and both sides of a comparison ran on the same seeds.

**Findings**

- Adaptive sampling had a lower error on all three programs that change, and no clear advantage on the one that does not.
- The counters drive the result: with them, the error was 48% lower on S1 and 34% lower on S4 than with the stack test alone.
- Process counters are a different matter. Reading those of 562 processes 10 times a second took 2.79% of a core, more than the 0.5% expected, and reading them adaptively was 6% to 8% *less* accurate than at a fixed interval. So DarwinScope reads them at a fixed interval.

The idea builds on earlier work, above all [Sembrant et al. (2011)](docs/research/related-work-and-algorithm.md). The contribution is a measured evaluation on Apple Silicon, not a new class of algorithm. Published methods were not tested against it.

**Reproduce the tables** from the raw data, on any system with Python:

```sh
python3 -m pip install numpy matplotlib
git fetch origin 23538fc6179b77ed353b821e75d800221abeb7b8
mkdir data
for part in first second experiments; do
  git show 23538fc6179b77ed353b821e75d800221abeb7b8:evaluation/$part.tar.gz | tar xz -C data
done
python3 docs/research/analysis/analyze.py data --out out    # every table and the figure
python3 docs/research/analysis/check_h1.py data             # the main result, computed separately
```

[Running the experiments](Experiments/README.md) describes how to collect new data.

## Development

```sh
scripts/test.sh             # engine, store, diagnostics and policies
App/Scripts/swift.sh test   # app
```

GitHub Actions runs the tests on macOS 26 for pull requests that change code.

| Path | Contents |
| --- | --- |
| [`Sources/DarwinScopeTelemetry`](Sources/DarwinScopeTelemetry) | Shared value types and protocols |
| [`Sources/DarwinScopeEngine`](Sources/DarwinScopeEngine) | Collectors, scheduling, stack profiling and symbols |
| [`Sources/CDarwinShim`](Sources/CDarwinShim) | C code for launching, port handover and stack capture |
| [`Sources/SamplingPolicies`](Sources/SamplingPolicies) | Fixed and adaptive policies, budget guard |
| [`Sources/DarwinScopeStore`](Sources/DarwinScopeStore), [`Sources/DarwinScopeDiagnostics`](Sources/DarwinScopeDiagnostics) | SQLite history and bottleneck rules |
| [`Sources/dscope`](Sources/dscope) | Command-line tool |
| [`App`](App) | SwiftUI app, in its own package |
| [`Experiments`](Experiments), [`Sources/ExperimentRunner`](Sources/ExperimentRunner) | The study: plan, runner and tuned settings |
| [`docs`](docs) | Architecture, research and engineering notes |

The [code walkthrough](docs/code-walkthrough.md) covers every source file, including the test programs and benchmarks.

## Privacy

Everything stays on the Mac, and there is no network code. The app stores totals only, never process names, in a file that only the user can read. `dscope --save` also stores the names of the largest processes, in the file that the user names. Reports leave names out unless the user includes them. [More](docs/architecture.md#9-privacy-and-security)

## Documentation

| Document | Contents |
| --- | --- |
| [Architecture](docs/architecture.md) | Components, data flow, storage, failure handling and decisions |
| [Technical deep dive](docs/technical-deep-dive.md) | How the difficult parts work |
| [Code walkthrough](docs/code-walkthrough.md) | Every source file, and where to start for a change |
| [Research report](docs/research/report.md) | The study in one document |
| [Evaluation report](docs/research/evaluation-report.md) | Every result, and how to reproduce it |
| [Debugging history](docs/debugging-history.md) | Faults, their causes and what they taught |
| [Known limitations](docs/limitations.md) | What DarwinScope does not do, and open problems |

[All documents](docs/README.md)

## License

[MIT](LICENSE.md)
