# DarwinScope architecture

Status: proposal, 2026-12-22. Workstream: research. The engine workstream owns the engine code. Where the two differ, the code wins and this document gets updated. Apart from `DarwinScopeTelemetry`, the module names below are proposals.

## 1. Shape

```mermaid
flowchart LR
  K[macOS kernel] --> C[CDarwinShim]
  C --> S[Collectors]
  S --> E[SamplingEngine]
  P[SamplingPolicy] <--> E
  O[OverheadMeter] --> P
  E --> R[Ring buffers]
  R --> A[Aggregator]
  A --> D[(SQLite)]
  R --> T[TelemetrySource]
  D --> T
  T --> U[SwiftUI app]
  T --> G[Diagnostics and reports]
```

One unsandboxed process at first. A separate helper is only justified if a privileged feature is ever approved.

## 2. Modules

Owner B is the engine workstream, C is the app workstream.

| Module | Responsibility | Depends on | Owner |
| --- | --- | --- | --- |
| `CDarwinShim` | Thin C wrappers for libproc, Mach and sysctl. No policy | System headers | B |
| `DarwinScopeTelemetry` | `Sendable` value types and the `TelemetrySource` protocol. Exists in PR 1 | Nothing | B |
| `Collectors` | One type per source. Converts raw data to model types | Shim, telemetry types | B |
| `SamplingEngine` | Schedule, collect, timestamp, publish | Collectors, telemetry types | B |
| `SamplingPolicies` | Fixed rate, and confidence-targeted with counter trigger. Pure functions | Telemetry types | B |
| `TelemetryStore` | Ring buffers, rollups, SQLite | Telemetry types | B |
| `Diagnostics` | Bottleneck rules over stored data | Telemetry types | B |
| `App` | UI and mock source | `DarwinScopeTelemetry` only | C |

The app must not import collectors or the shim. That rule lets the app work on mock data now.

## 3. Shared interface

The engine workstream defines the interface in `Sources/DarwinScopeTelemetry` ([PR 1](https://github.com/Saadcoder28/darwinscope/pull/1)). It already covers the main requirements:

- `ProcessIdentity` pairs pid with start time.
- `ProcessMetricsResult` separates available, restricted, exited and failed, so a refusal never looks like zero.
- `TelemetrySource.snapshots` is bounded, and `sequence` gaps expose drops.
- Each snapshot carries its own collection cost.
- Core clusters are a list, which the three-level M6 needs.

**Two changes to consider before M5.** The first is needed only if counters are ever sampled adaptively, which is not the current recommendation:

1. **Per-process sample times.** A snapshot has one `intervalNanoseconds` for all processes. Under adaptive sampling, processes in one snapshot were read at different times over different intervals. `ProcessMetrics` will need its own measurement time and interval.
2. **Raw counters for replay.** Rates are computed before publishing. Trace recording needs the cumulative energy counter and the read's time uncertainty too. An engine-internal type is enough, so the app need not see it.

**Policy interface, internal to the engine:**

```swift
protocol SamplingPolicy: Sendable {
    /// Pure: takes time and cost as input and reads no clock.
    mutating func plan(_ input: PolicyInput) -> SamplingPlan
}
```

The same policy code then runs live and in offline replay.

## 4. Concurrency

- **Collection runs on one dedicated serial queue**, not the cooperative thread pool. The calls are blocking system calls, and timing matters. One reader also avoids self-contention.
- **One timer** drives a shared tick. Due processes are read as a batch, which limits wakeups.
- `SamplingEngine` holds configuration and subscriptions. It receives finished batches, not individual samples.
- **UI stream:** a bounded `AsyncStream` that drops the oldest unread snapshots. A slow UI never slows collection. Publish at 4 Hz at most.
- **Storage stream:** a bounded queue. On overflow, drop the oldest batch and count the drop. Show that count.
- **Stop:** cancel the timer, finish the current batch, flush storage, then finish the streams.

If a tick is late, skip missed ticks. Never run catch-up bursts.

## 5. Bounded memory and storage

| Tier | Resolution | Kept | Where |
| --- | --- | --- | --- |
| Live | As sampled | 5 minutes | Ring buffer per process |
| Recent | 1 s | 1 hour | SQLite |
| Medium | 10 s | 24 hours | SQLite |
| Long | 1 min | 30 days | SQLite |

These are starting values. Rings also have a global byte limit. Under pressure, evict exited processes first, then the least recently active.

- Rollups keep time-weighted mean, minimum, maximum and covered duration. Intervals vary, so a plain average of samples would be **wrong**.
- Use the system `sqlite3` library directly, in WAL mode, with one writer and one transaction per batch. Version the schema from the first release.
- Gaps from sleep or drops are stored as gaps, not interpolated.

## 6. Overhead accounting

`OverheadMeter` records three things separately:

1. CPU time of the collection thread, by collector.
2. Total process CPU, footprint and wakeups, read from our own rusage.
3. Late ticks, drops and failed reads.

The policy receives (1). The UI shows (2), including the cost of drawing. The effect on *target* processes is not visible here, and is measured in the experiments.

**Budget guard:** if collection exceeds its budget over a 10 s window, scale all rates down whatever policy is active. This limit sits outside the policy, so a policy bug cannot run away.

## 7. Failure handling

| Event | Behavior |
| --- | --- |
| `EPERM` | Mark restricted. Retry only if identity changes |
| `ESRCH` | Mark exited, close the series |
| Counter goes backwards | Drop the interval, count it, do not clamp to zero |
| Task port not received, or its pid does not match | Refuse stack sampling for that target and report why. Keep process counters running |
| Clamped `int32_t` counter | Mark unavailable |
| Sleep detected | Start a new segment |
| SQLite error or full disk | Keep live view running, stop history, tell the user |

## 8. Privacy and security

- **Stack sampling accepts only targets that the profiler launched itself**, from a list of this repository's test programs. The test program sends its own task port to the profiler, and the collector never calls `task_for_pid`. The check sits in the collector, where the port arrives, so no caller can skip it: `pid_for_task` must return the pid the collector spawned. The collector does not reap the child before the check, so that pid cannot have been reused.
- Process counters contain no memory contents. Experiments still record test processes only.
- Process names, paths and activity are personal data. Keep everything on the Mac, with no network code.
- Do not collect command-line arguments by default. They can contain secrets.
- Create the database with owner-only permissions, and offer "delete history".
- Exported reports replace the home directory path with `~`. Show a preview before saving.
- No root, no SIP changes, no private entitlements.

## 9. Decisions

| # | Decision | Alternative | Why |
| --- | --- | --- | --- |
| 1 | `proc_pid_rusage` V6 as main source | Task ports | No special permission for own processes |
| 2 | Dedicated collection queue | Swift tasks per process | Predictable timing, fewer wakeups |
| 3 | Store counters, derive rates | Store percentages | Recoverable, exact over any range |
| 4 | Policies are pure | Policy inside the engine | Offline replay for fair comparison |
| 5 | `ProcessMetricsResult` enum | Optional or zero | Restricted data must stay visible as such |
| 6 | Direct SQLite | A wrapper package | No dependency, small API surface |
| 7 | IOReport left out | Include power detail | Private and reported broken on macOS 27 |
| 8 | Stack targets limited to our own test programs | Any process the system allows | Owner's rule, and keeps personal data out of reach |
| 9 | Test programs hand over their own task port | `task_for_pid` with the debugger entitlement | No administrator prompt or special entitlement. Works only for programs that cooperate, which fits decision 8. See [feasibility](api-feasibility.md), section 5 |

## 10. Integration milestones

| Step | Deliverable | Unblocks |
| --- | --- | --- |
| I1 | `DarwinScopeTelemetry` merged, with mock source in App | C |
| I2 | Checks V1 to V6 recorded | Sampling limits |
| I3 | Fixed-rate engine behind `TelemetrySource` | C moves to live data |
| I4 | Trace recording and replay | Experiments |
| I5 | Fixed cost per wakeup and per-process processing cost measured | M5 scope, see the [algorithm document](research/related-work-and-algorithm.md), section 7 |
| I6 | Stack sampling of our own test programs, then the adaptive policy | M5, M6 |

## 11. Open questions

- Minimum interval. `SamplingConfiguration` allows 10 ms, but counters on the development Mac lagged by up to 10.7 ms. I suggest 50 ms.
