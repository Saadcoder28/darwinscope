# DarwinScope

[![CI](https://github.com/Saadcoder28/darwinscope/actions/workflows/ci.yml/badge.svg)](https://github.com/Saadcoder28/darwinscope/actions/workflows/ci.yml)

A native system profiler and performance observability engine for macOS on Apple Silicon, written in Swift.

DarwinScope reads CPU, memory and process data directly from the Darwin kernel, without root access or third-party dependencies. It treats measurement quality as a feature: it reports what each snapshot cost to collect, shows gaps as gaps, and never presents a refused reading as zero.

> **Status: early development.** The engine and its command-line tool read live data. The app still shows generated sample data only. Only the history store has been benchmarked, with synthetic data.

## What works today

| Area | State |
| --- | --- |
| Per-core CPU load, grouped by core type | Working, through `dscope` |
| Memory usage, swap and memory pressure | Working, through `dscope` |
| Per-process CPU and memory | Working, through `dscope`, for the user's own processes |
| Per-process disk activity and power estimate | Working, in `dscope --json` output |
| Thread list for one selected process | Working, through `dscope` |
| SwiftUI dashboard, process list and session history | Built, on sample data only |
| Live data in the app | Planned |
| History saved to disk | Storage module built and tested, not yet used by the app or `dscope` |
| Call-stack sampling | Raw stacks of this repository's own test programs, as a library. No function names yet |
| Bottleneck detection | Planned |
| Adaptive sampling | Designed and simulated, not implemented |

## Quick start

Requires an Apple Silicon Mac with macOS 15 or later and Swift 6.4. The app does not compile with Swift 6.3. The Xcode Command Line Tools are enough. So far it has been run on one machine, an Apple M6 with macOS 27.2.1.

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
```

**The app, with sample data**

```sh
App/Scripts/swift.sh run DarwinScope   # run from the terminal
App/Scripts/bundle.sh                  # build App/.build/DarwinScope.app
```

## Architecture

```mermaid
flowchart LR
  K[Darwin kernel] --> C[Collectors]
  C --> L[LiveTelemetrySource]
  L --> D[dscope]
  L -. planned .-> A[SwiftUI app]
  M[MockTelemetrySource] --> A
```

The engine and the app share only a small interface module, so each can be built and tested without the other.

| Path | Contents |
| --- | --- |
| [`Sources/DarwinScopeTelemetry`](Sources/DarwinScopeTelemetry) | Snapshot types and the `TelemetrySource` protocol. Makes no system calls |
| [`Sources/DarwinScopeEngine`](Sources/DarwinScopeEngine) | Collectors, scheduling and thread inspection |
| [`Sources/DarwinScopeStore`](Sources/DarwinScopeStore) | Aggregated history in a local SQLite database |
| [`Sources/CDarwinShim`](Sources/CDarwinShim) | C code for launching a test program and reading its stacks |
| [`Sources/SyntheticWorkload`](Sources/SyntheticWorkload) | Test program with a known split of CPU time |
| [`Sources/StackBenchmark`](Sources/StackBenchmark) | Measures the cost of a stack sample |
| [`Sources/dscope`](Sources/dscope) | Command-line tool |
| [`Sources/StoreBenchmark`](Sources/StoreBenchmark) | Measures the cost of recording, storing and reading history |
| [`Sources/FeasibilityChecks`](Sources/FeasibilityChecks) | Records the kernel behavior that the engine relies on |
| [`App`](App) | SwiftUI app, in its own package |
| [`docs`](docs) | Research, architecture and experiment design |

### Design choices

- **One call for most process data.** `proc_pid_rusage` supplies CPU time, memory, disk activity and energy without special permission for the user's own processes.
- **A process is its PID plus its start time**, because macOS reuses PIDs.
- **Rates use measured time**, not the requested interval.
- **Bounded memory.** A slow consumer loses the oldest snapshots, and the loss is visible in the sequence numbers.
- **Undocumented kernel limits are respected.** For example, macOS limits how often third-party apps get fresh memory statistics, so DarwinScope reads them about once a second.

The [architecture document](docs/architecture.md) covers the planned storage, overhead budget and failure handling.

## Research

The research question is whether a profiler can sample call stacks less often without losing accuracy. The planned method samples quickly until a profile is precise enough, slows down, and speeds up again when inexpensive process counters show a change.

- **Evidence so far is simulation only**, using invented data. Error was 12% to 21% lower than the main baseline when most changes were visible in the counters. There was no gain when none were.
- **The idea builds on earlier work**, especially Sembrant et al. (2011). The aim is a measured evaluation on macOS, not a new class of algorithm.
- **Success thresholds are written down before data is collected**, and negative results will be reported.

| Document | Contents |
| --- | --- |
| [API feasibility](docs/api-feasibility.md) | Which macOS APIs are usable, their permissions and their accuracy limits |
| [Related work and algorithm](docs/research/related-work-and-algorithm.md) | Prior research, candidates and simulation results |
| [Experiment methodology](docs/research/experiment-methodology.md) | Workloads, baselines, metrics and success thresholds |

## Testing

```sh
scripts/test.sh             # engine and shared interface
App/Scripts/swift.sh test   # app
```

GitHub Actions builds and tests the engine on macOS 26 for pull requests that change code. The app's tests run locally and are not part of CI yet.

## Privacy and security

- Everything stays on the Mac. There is no network code.
- DarwinScope does not need root, private entitlements or changes to System Integrity Protection.
- Stack sampling accepts only test programs from this repository that DarwinScope launched itself. Each one hands over access to itself, so other processes stay out of reach and no administrator approval is needed.

## Known limitations

- Detailed metrics are unavailable for processes owned by other users, including system daemons. They are listed as restricted.
- Processes that start and exit between two snapshots are not seen.
- CPU counters can lag by about 10 ms, so very short sampling intervals carry visible error.
- Core types come from undocumented device data. They are reported as unknown if they disagree with the documented core counts.
- The app builds and its tests pass with Xcode 27.3 and with the Command Line Tools, but its live window has not been tested interactively.

## Roadmap

1. Live engine data in the app, and history on disk
2. Call-stack sampling of test programs, and bottleneck detection
3. Adaptive sampling
4. Controlled experiments, published with raw data
