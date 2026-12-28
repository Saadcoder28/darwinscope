# DarwinScope architecture

Status: describes the code on `main` as of 2026-12-26. Where the two differ, the code wins and this document gets updated. [Section 10](#10-changes-from-the-first-design) lists what changed from the design of 2026-12-22. The [technical deep dive](technical-deep-dive.md) explains the mechanisms, and the [code walkthrough](code-walkthrough.md) every file.

DarwinScope has two separate paths. **Monitoring** takes a snapshot of the whole system at a fixed interval, for the app and `dscope`. **Stack profiling** samples the call stacks of one program that is built to allow it, at a rate that a policy adjusts. They share the engine's system calls and clocks, but run independently.

## 1. Monitoring

```mermaid
flowchart LR
  K[macOS kernel] --> C[CPU, memory, network and process collectors]
  C --> S[Sampler]
  S --> L[LiveTelemetrySource]
  L -- bounded stream --> D[dscope]
  L -- bounded stream --> M[MonitorModel]
  F[MockTelemetrySource] -. sample data .-> M
  M --> U[SwiftUI views]
  M --> H[TelemetryHistory in memory]
  M --> B[BottleneckDetector]
  M -- bounded queue --> T[TelemetryStore]
  D --> B
  D --> T
  T --> Q[(SQLite)]
```

One snapshot takes these steps:

1. `LiveTelemetrySource` wakes at the next multiple of the interval, 1 s by default.
2. `Sampler` calls each collector. CPU load is read at most every 250 ms, because the kernel counts it in 10 ms ticks. Memory is read about once a second, because the kernel answers from a cache when asked more often. In between, the last value repeats.
3. `NetworkCollector` reads the byte and packet counters of every network interface with each snapshot.
4. `ProcessCollector` lists all processes with `sysctl` and reads each one's counters with `proc_pid_rusage`. It turns counters into rates using the measured time between two readings.
5. The snapshot carries its sequence number, the measured interval, what it cost to collect, and any part that failed.
6. Each consumer reads it from its own stream.

## 2. Stack profiling

```mermaid
flowchart LR
  W[Program built to allow it] -- hands over its task port --> T[StackTarget]
  T -- stacks and counters --> P[StackProfiler]
  P -- one finished window --> A[SamplingPolicy]
  A -- rate for the next window --> G[BudgetGuard]
  G -- allowed rate --> P
  Y[Symbolizer] -- function names --> P
  P -- finished windows --> L[LiveProfileSource]
  L -- one report a second --> D[dscope profile]
  L -- one report a second --> U[ProfileModel in the app]
  P -- recorded windows --> R[ExperimentRunner]
  R -- same policy code --> O[Replay]
```

1. `StackTarget` launches a program with an empty environment. The program calls `ds_hand_over_task` from `CDarwinShim`, which sends its own task port to the profiler. The profiler checks that the port belongs to the process that it launched. A program that sends nothing is ended after 5 seconds.
2. `StackProfiler` works in windows of 50 ms. Within a window it samples at random moments, so that it cannot fall in step with a periodic program.
3. For each sample, `ds_capture_stack` suspends one thread, reads its registers, follows the frame pointers and resumes it. This part is in C and allocates nothing while the thread is stopped.
4. `Symbolizer` finds the function of this program that was running, or that called into a system library.
5. At the end of the window, `SamplingPolicy` sees the functions and the target's instructions per cycle. It decides whether the program's behavior changed, and sets the next rate.
6. `BudgetGuard` lowers that rate if sampling used more than its share of a core over the last 10 s. The default limit is 5%.

**How the adaptive policy decides.** It samples at up to 1000 per second until it has enough samples for its target precision, then at a set minimum rate. In the evaluation, the minimum was half of the budget's rate. It starts a new profile when instructions per cycle move by more than 20%, or when a statistical test finds that recent stacks differ from the earlier ones. The [algorithm document](research/related-work-and-algorithm.md) gives the reasons, and the [evaluation report](research/evaluation-report.md) the measured effect.

**How `dscope profile` and the app report it.** `LiveProfileSource` runs the profiler on a thread of its own and sends a `ProfileReport` about once a second, each covering the run so far.

- At a fixed rate, a function's share is its share of the samples.
- With the adaptive method, it is the policy's estimate averaged over time. Counting samples would overweight the moments just after a change, when it samples most.
- The precision target is 200 samples and the minimum rate 25 per second for every program. That minimum is the evaluated one at the middle budget. The evaluation tuned the target for each workload, so its accuracy figures do not describe this setup.

The app's `ProfileModel` runs one profile at a time and offers a fixed list, `ProfileTarget.testPrograms`, with three test programs of this repository. Quitting ends a running profile first, because a program could otherwise stay paused in the middle of a sample.

## 3. Modules

| Module | Responsibility | Depends on |
| --- | --- | --- |
| `DarwinScopeTelemetry` | Snapshot, finding and profile types, and the protocols `TelemetrySource` and `ProfileSource`. Makes no system calls | Nothing |
| `CDarwinShim` | C code for launching a program, passing its task port and reading a stack. Also a library for programs that want to be profiled | System headers |
| `SamplingPolicies` | Fixed and adaptive policies, random gaps, `BudgetGuard`. Pure functions | Nothing |
| `DarwinScopeEngine` | Everything that talks to the kernel: collectors, scheduling, thread inspection, stack profiling, symbols | Telemetry, shim, policies |
| `DarwinScopeStore` | Aggregated history in SQLite | Telemetry |
| `DarwinScopeDiagnostics` | `BottleneckDetector` and its rules | Telemetry |
| `ExperimentSupport` | Plan, conditions, recording and replay of experiments | Engine, policies |
| `dscope` | Command-line tool | Engine, store, diagnostics |
| `DarwinScopeAppCore` | The app's state, history, queries and reports. No SwiftUI | Telemetry, store |
| `DarwinScopeUI` | SwiftUI views | AppCore |
| `DarwinScope` | The app itself. Connects the views to the engine | UI, engine, diagnostics |

**Only the `DarwinScope` target links the engine.** The rest of the app cannot read the system, so it can be built and tested with invented data. The app is a package of its own, so the engine builds without SwiftUI.

Test programs, benchmarks and the experiment runner are listed in the [README](../README.md#architecture).

## 4. The shared interface

`TelemetrySource` has three members: `host`, `snapshots(configuration:)` and `inspect(_:)`. The live engine and the mock source both implement it.

- `ProcessIdentity` pairs the PID with the start time, because PIDs are reused.
- `ProcessMetricsResult` separates available, restricted, exited and failed, so a refusal never looks like zero.
- A rate is `nil` until there are two readings, and when a counter went backwards.
- `sequence` increases by one per snapshot, so a consumer can see that it missed some.
- `SamplingConfiguration` accepts intervals from 10 ms to 60 s and corrects values outside that range.

Profiles have a protocol of their own, `ProfileSource`, so the app uses a mock for them with sample data. A slow consumer gets only the newest report, because each one covers the whole run so far.

## 5. Concurrency

| Part | Runs on | Why it is safe |
| --- | --- | --- |
| Snapshot collection | One detached task per stream, at utility priority | The `Sampler` belongs to that task alone |
| App state (`MonitorModel`, `ProfileModel`) | Main actor | Views and state share one isolation domain |
| History on disk (`TelemetryStore`) | Its own actor | Only the actor uses the database connection |
| Stack profiling (`StackProfiler`) | The caller's thread, which it blocks. `LiveProfileSource` starts one for it | Not `Sendable`, so the compiler keeps it with one owner |

- **Late ticks are skipped, not caught up.** Deadlines are multiples of the interval, so delays do not add up either.
- **A slow consumer loses the oldest snapshots.** The stream holds 8 by default. The queue to the store holds 60.
- **Stopping** means ending the iteration or cancelling the task. The app also waits for the last readings to be written before it quits.
- **Stack samples need exact timing.** macOS delayed ordinary waits by up to 10 ms while the display was off. `PreciseTimer` asks the kernel for an exact timer instead, without raising the thread's priority.

Collection makes blocking system calls on Swift's shared thread pool. Stack profiling must not do this, because it blocks for its whole run.

## 6. Bounded memory and storage

| Data | Resolution | Kept | Where |
| --- | --- | --- | --- |
| System values for charts | Every snapshot | 3,600 points | Memory, app |
| Each running process | Every snapshot | 300 points | Memory, app |
| Recent history | 1 s | 1 hour | SQLite |
| Medium history | 10 s | 24 hours | SQLite |
| Long history | 1 min | 30 days | SQLite |

- **Each summary holds a time-weighted mean, minimum, maximum and the time covered.** Intervals vary, so a plain average would favor whichever stretch was sampled most.
- **Every resolution is built from the snapshots themselves**, not from the next finer one.
- **Missing time stays missing.** Charts break the line, and stored summaries show that less time was covered.
- **The store records the 10 largest processes by CPU and by memory** per period. The app sets this to zero and saves no processes.
- **Writes are grouped**, one transaction a minute. A crash can lose that much, plus the periods still being filled. `dscope --history`, used while another `dscope` records, can miss the last minute.
- **If the disk cannot be written,** finished periods wait in memory, up to 200. After that the oldest are dropped and counted.
- The database uses the system's SQLite with a write-ahead log. Its schema has a version, and a newer or foreign file is refused.

## 7. What measuring costs

- **Every snapshot reports its own cost**, as wall time and CPU time of the collecting thread. The app charts it as a share of one core.
- **Every profiling window reports the CPU time of the profiling thread.** `BudgetGuard` uses it.
- **Drawing the app is not included** in the figure that the app shows. Neither is the effect on the profiled program, which the experiments measured.

**The whole programs were measured from outside** on 26 December 2026, on the development Mac, on mains power. Each figure is the median of three runs of two minutes, with the lowest and highest. Power is what macOS attributes to the process itself. These figures come from the build before pull requests [#77](https://github.com/Saadcoder28/darwinscope/pull/77), [#78](https://github.com/Saadcoder28/darwinscope/pull/78) and [#80](https://github.com/Saadcoder28/darwinscope/pull/80):

| Program | CPU, % of one core | Power, mW | Memory, MiB |
| --- | --- | --- | --- |
| `dscope`, every second | 0.80 (0.78 to 0.82) | 1.12 (1.04 to 1.14) | 4.6 (4.1 to 4.7) |
| `dscope`, every 250 ms | 3.12 (2.93 to 3.16) | 4.44 (4.19 to 4.48) | 4.4 (4.3 to 4.6) |
| `dscope`, every 100 ms | 7.37 (6.93 to 7.46) | 9.87 (9.44 to 10.03) | 4.2 (4.0 to 4.4) |
| `dscope --save`, every second | 0.97 (0.93 to 1.01) | 2.22 (1.96 to 2.45) | 5.6 (5.5 to 5.7) |
| `dscope profile`, adaptive | 0.12 (0.12 to 0.12) | 4.63 (4.54 to 4.71) | 2.8 (2.8 to 2.8) |
| App, overview open | 3.59 (3.55 to 3.61) | 32.5 (31.8 to 33.4) | 97 (97 to 100) |
| App, process list open | 7.26 (7.24 to 7.40) | 147 (140 to 152) | 106 (98 to 107) |
| App, hidden | 6.70 (6.69 to 7.13) | 20.3 (19.0 to 20.4) | 103 (102 to 112) |

- **The hidden app used more CPU time than the visible one, but less energy.** This is not explained. Slower cores would fit, but nobody has checked.
- **Reading more often costs almost in proportion.** At 100 ms, `dscope` takes 7% of a core.

**A four-hour run** followed, with `dscope --save` and the app's overview, both at one snapshot per second. After 75 minutes for buffers to fill, the median memory of the first and the last third is compared. This rule was set beforehand.

| Program | First third | Last third |
| --- | --- | --- |
| `dscope --save` | 5.3 MiB | 5.3 MiB |
| App, overview open | 139.6 MiB | 163.5 MiB |

It found two problems. The run was repeated twice on 27 December 2026, each time after a change:

- **The app's memory grows. This is reduced, but not solved.**

  | Run | Growth after the first hour | Quarter-hour medians | CPU, % of one core |
  | --- | --- | --- | --- |
  | First | 12.5 MiB an hour | 127 to 168 MiB | 3.9 to 4.6 |
  | After #77 | 15.2 MiB an hour | 125 to 182 MiB | 4.1 to 4.7 |
  | After #80 | 8.0 MiB an hour | 123 to 150 MiB | 3.95 to 4.39 |

  There is one run of each, so the differences show only a rough size. In the last run, macOS reported memory pressure for one minute, about 39 minutes in. That is before the part used for the growth.

  One cause is known: in a window on the screen, Swift Charts kept small records with every update of a chart, mostly for its axes. #80 draws the axes as plain views instead. What still grows is not established. Before #80, AppKit's records for views that SwiftUI adds again grew by about 2.4 MiB an hour, and #80 does not change those.
- **`dscope --save` writes less.** It wrote 1.55 GB in the first run and 0.59 GB in the second, after #78, 62% less, because it now writes once a minute instead of every 10 s. Each write changes a page for every process and metric. Its memory stayed flat at about 5 MiB in all runs.

The raw data of the first run and of the two-minute runs is on the branch [`engine/own-cost-data`](https://github.com/Saadcoder28/darwinscope/tree/engine/own-cost-data), which holds data only and is never merged.

Work that macOS does for a program in other processes, such as putting windows on the screen, is not included. What stack profiling costs is in the [evaluation report](research/evaluation-report.md).

## 8. Failure handling

| Event | Behavior |
| --- | --- |
| Access refused (`EPERM`) | The process is listed as restricted. It is tried again with every snapshot |
| Process ends while being read (`ESRCH`) | Listed as exited, then gone from the next snapshot |
| One collector fails | The snapshot is still delivered, with an issue that names the failed part |
| Counter goes backwards | The rate is unknown for that interval, not zero |
| PID reused during thread inspection | Checked before and after. The result is refused |
| Undocumented core types disagree with the documented counts | Core types are reported as unknown |
| Mac sleeps | Collection stops. Charts start a new segment |
| SQLite error or full disk | Live view continues, the app shows the problem, and writing is retried |
| Launched program does not hand over its port, or the port belongs to another process | Stack sampling is refused and the program is stopped |
| Profiled program ends | Sampling stops. `dscope profile` shows the result so far |
| Network interface is replaced by a new one with the same name | Its rate is unknown for that interval |

## 9. Privacy and security

- **Stack sampling accepts only programs that the profiler launched itself and that are built to hand over their own task port.** Running apps stay out of reach. The app itself can start only three test programs. The check sits where the task port arrives, so no caller can skip it. `pid_for_task` must return the launched process, and that process is not collected before the check, so its PID cannot have been reused. The engine never calls `task_for_pid`.
- **The app reads no threads on live data.** `InspectionPolicy` decides before the engine is asked, and allows nothing by default. `dscope --pid` reads the one process that it is given.
- **Process names and paths are personal data.** The app does not save them. `dscope --save` does, in a file that the user names. Reports leave names out unless the user includes them.
- History files can be read only by their owner. "Delete history" also empties the write-ahead log.
- Command-line arguments of processes are never read, because they can contain secrets.
- There is no network code, no root access, no private entitlement and no change to System Integrity Protection.
- The app is not sandboxed.

## 10. Changes from the first design

| First design | Now | Effect |
| --- | --- | --- |
| Collection on a dedicated serial queue | One detached task per stream | Less code. Timing depends on Swift's shared thread pool, so stack profiling runs on its caller's thread instead |
| Policies might also set the rate for process counters | Policies are used for stacks only | The [experiment](research/evaluation-report.md) confirmed this: an adaptive way of reading counters was 6% to 8% less accurate than a fixed interval |
| `OverheadMeter`, with the cost of each collector | Cost per snapshot and per profiling window | The cost of a single collector is not visible |
| A budget limit for all collection | A limit for stack profiling only | At very short intervals, nothing limits what snapshots cost |
| Ring buffers and a byte limit in the store | Ring buffers in the app, limited by count | The buffers grow with the number of running processes, but not with time. The app's memory as a whole does grow, see [section 7](#7-what-measuring-costs) |
| Preview before saving a report | No preview. Names are left out by default | A user who includes names does not see them before saving |

## 11. Decisions

| # | Decision | Alternative | Why |
| --- | --- | --- | --- |
| 1 | `proc_pid_rusage` as main source | Task ports | No special permission for the user's own processes |
| 2 | Fixed interval for snapshots, adaptive rate for stacks | Adaptive rate for both | Measured: it helps stacks and harms counters |
| 3 | Policies are pure functions | Policy inside the engine | The same code runs live, in tests and in replay, so replays can be checked against live runs |
| 4 | An enum for process metrics | Optional or zero | Refused data must stay visible as such |
| 5 | System SQLite, used directly | A wrapper package | No dependency, and little of the API is needed |
| 6 | Test programs hand over their own task port | `task_for_pid` with the debugger entitlement | No administrator prompt or special entitlement. It works only for programs that cooperate |
| 7 | Stack targets limited to programs that cooperate and that the profiler launched | Any process that the system allows | Keeps other apps and their data out of reach. The experiments use this repository's test programs only |
| 8 | Frame pointers and the link register | Unwind tables | Fast and simple while a thread is stopped. Needs code built with frame pointers |
| 9 | Detailed power data (IOReport) left out | Include it | It is private. See [feasibility](api-feasibility.md) |
| 10 | App in its own package | One package | The engine builds and tests without SwiftUI |
| 11 | Interface MIB for network traffic | Routing sysctls, as in most examples | It counts bytes exactly and past 4 GiB. See [feasibility](api-feasibility.md), check V10 |
| 12 | Network total from adapters only | All interfaces | Tunnels and bridges pass their traffic on through an adapter, so adding them would count it twice |

## 12. Known gaps

- Saved history and bottleneck detection do not use network traffic.
- There is no network traffic per process. The public calls do not provide it.
- Disk activity is given per process only.
- Processes that start and exit between two snapshots are not seen.
- At intervals near 10 ms, CPU rates carry visible error, because the counters can lag by about that much.
