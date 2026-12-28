# Code walkthrough

What is in each file, in an order that builds up. For how the parts fit together, see the [architecture document](architecture.md). For the mechanisms, see the [deep dive](technical-deep-dive.md).

**If you have an hour,** read these eight files in this order. They hold the core of the project.

1. `Sources/DarwinScopeTelemetry/Snapshot.swift`: what one observation contains
2. `Sources/DarwinScopeEngine/ProcessCollector.swift`: counters become rates
3. `Sources/DarwinScopeEngine/LiveTelemetrySource.swift`: the schedule
4. `Sources/CDarwinShim/handoff.c`: how a program gives access to itself
5. `Sources/CDarwinShim/capture.c`: how a stack is read
6. `Sources/DarwinScopeEngine/StackProfiler.swift`: the sampling loop
7. `Sources/SamplingPolicies/SamplingPolicy.swift`: the adaptive method
8. `App/Sources/DarwinScopeAppCore/MonitorModel.swift`: how the app consumes it

## Shared types: `Sources/DarwinScopeTelemetry`

No system calls and no dependencies. The app, the store and the diagnostics know the engine only through these types.

| File | Contents | Worth noticing |
| --- | --- | --- |
| `TelemetrySource.swift` | The protocol with `host`, `snapshots` and `inspect`, and `SamplingConfiguration` | The configuration corrects bad values even when decoded from a file |
| `Snapshot.swift` | `TelemetrySnapshot`, its cost and its issues | `sequence` shows lost snapshots. `intervalNanoseconds` is measured |
| `Process.swift` | `ProcessIdentity`, metrics, threads | `ProcessMetricsResult` keeps "refused" apart from "zero" |
| `CPU.swift`, `Memory.swift`, `Host.swift` | Load, memory and facts about the Mac | "Memory used" approximates Activity Monitor, whose formula is not documented |
| `Network.swift` | Interfaces and their traffic | The total counts adapters only, or a VPN would count twice |
| `Finding.swift` | A bottleneck with its evidence, and the protocol `FindingDetector` | The wording for people is in the app, not here |
| `Profile.swift` | `ProfileSource`, request and report | `share` and `samples` are separate, because an adaptive rate breaks the link between them |

## C code: `Sources/CDarwinShim`

| File | Contents | Worth noticing |
| --- | --- | --- |
| `include/CDarwinShim.h` | Three functions, with the rules for using them | Programs that want to be profiled need only `ds_hand_over_task` |
| `handoff.c` | Launches a program and receives its task port. Both sides are here | `ds_launch` checks the owner of the port before it accepts it, and ends the program on any error |
| `capture.c` | Suspends one thread, reads its stack and resumes it | No memory is allocated while the thread is stopped. Every path after the suspend leads to the resume |

## Engine: `Sources/DarwinScopeEngine`

**Monitoring**

| File | Contents | Worth noticing |
| --- | --- | --- |
| `SystemCalls.swift` | Errors, `sysctl` helpers, tick conversion, clocks | `mach_host_self()` is called once, because each call adds a reference |
| `HostReader.swift` | Model, chip and core types | `CoreMap` trusts the undocumented device tree only if it agrees with documented counts |
| `CPUCollector.swift` | Load of each core | Frees the array that the kernel allocated |
| `MemoryCollector.swift` | Memory, swap and pressure | Pressure levels are 1, 2 and 4, not 1, 2 and 3 |
| `NetworkCollector.swift` | Traffic of each interface | Uses the source that counts past 4 GiB |
| `ProcessCollector.swift` | All processes, their counters and rates | `records` is replaced on each call, so ended processes are forgotten |
| `ProcessInspector.swift` | Threads of one process | Checks the identity before and after, in case the PID was reused |
| `Sampler.swift` | One snapshot from all collectors | A failing part becomes an issue and does not cost the rest. `Cached` repeats values that the kernel would not refresh |
| `LiveTelemetrySource.swift` | The stream and its schedule | `nextDeadline` is a pure function, so tests cover it without waiting |

**Profiling**

| File | Contents | Worth noticing |
| --- | --- | --- |
| `StackTarget.swift` | A launched program whose stacks can be read | There is no way to create one for a running process. Releasing it ends the program |
| `Symbolizer.swift` | Addresses to names, and the reader for Mach-O files | Every read from the file checks its bounds |
| `PreciseTimer.swift` | Waits that end on time | Falls back to an ordinary wait if the timer cannot be set |
| `StackProfiler.swift` | The loop: sample, close the window, ask the policy | The window's times are filled in last, so they include the policy's own cost |
| `ProfileSummary.swift` | Adds up windows | Counts samples at a fixed rate and averages over time with an adaptive one |
| `LiveProfileSource.swift` | Runs the profiler on its own thread and sends reports | Reads the program's output all the time, or the program would block on a full pipe |
| `CounterReader.swift` | Reads one process's CPU time | Public for the experiments only |

## Policies: `Sources/SamplingPolicies`

| File | Contents | Worth noticing |
| --- | --- | --- |
| `SamplingPolicy.swift` | The four policies that were compared, and the change test | One type with switches, so that the policies differ only where they are meant to |
| `Schedule.swift` | Random gaps and `BudgetGuard` | The guard sits outside the policy, so a bug in a policy cannot use up a core |

## History and diagnostics

| File | Contents | Worth noticing |
| --- | --- | --- |
| `DarwinScopeStore/Rollup.swift` | Mean, minimum, maximum and time covered, and how snapshots fill periods | An interval across a border is split between both periods |
| `DarwinScopeStore/Database.swift` | A small wrapper for SQLite | Creates the file as private before SQLite opens it |
| `DarwinScopeStore/TelemetryStore.swift` | Schema, writing, pruning and reading | Refuses files from a newer version and databases of other programs |
| `DarwinScopeDiagnostics/DetectionRules.swift` | Every limit, in one place | The defaults are judgment, and the comment says so |
| `DarwinScopeDiagnostics/Growth.swift` | Tells steady growth from ups and downs | Keeps only the lowest value of each minute |
| `DarwinScopeDiagnostics/BottleneckDetector.swift` | Turns readings into episodes | `follow` holds the logic for starting, reporting and ending. All rules share it |

## Command line: `Sources/dscope`

| File | Contents |
| --- | --- |
| `main.swift` | Options, and the main loop: print, save, detect |
| `Profile.swift` | `dscope profile` |
| `History.swift` | `dscope --history` |
| `Interrupt.swift` | The first Ctrl-C ends the loop and saves what is left. The second quits at once. Closing the terminal also saves, unless `nohup` was used |

## The app: `App`

A package of its own. `App/Package.swift` shows the most important rule: only the target `DarwinScope` links the engine.

**`DarwinScopeAppCore`: state without views**

| File | Contents | Worth noticing |
| --- | --- | --- |
| `MonitorModel.swift` | Runs the sampling session and holds what the screens show | A cancelled session may still deliver, so each step checks for that |
| `History.swift` | Readings in memory | Pauses, sleep and lost snapshots start a new segment, which breaks the line in a chart |
| `RingBuffer.swift` | A list with a fixed capacity | Overwrites its oldest element |
| `SavedHistory.swift` | Connects the model to the store | Saves no processes |
| `ProfileModel.swift` | Runs one profile at a time | `testPrograms` is the whole list of programs that the app can start |
| `InspectionPolicy.swift` | Which processes may have their threads read | Allows nothing by default |
| `ProcessQuery.swift` | Search, filter and sort | Unmeasured processes come last in both directions |
| `Finding.swift` | Titles and advice for findings | The advice says what may help. It does not claim a fault |
| `HeldFindings.swift` | Keeps rows in place under the pointer | Values update, positions do not |
| `Downsampling.swift` | Fewer points for drawing | Keeps the extremes, because an average would hide spikes |
| `ChartSeries.swift`, `AxisScale.swift`, `Formatting.swift` | Points, axes and text | A missing value becomes a gap in charts and a dash in text, never zero |
| `SessionReport.swift` | The exported report | Leaves process names out unless asked |
| `MockTelemetrySource.swift`, `MockProfileSource.swift` | Invented data | The same seed gives the same data |

**`DarwinScopeUI`: the views**

| File | Contents |
| --- | --- |
| `RootView.swift` | Sidebar, toolbar, and notices about problems |
| `Dashboard/DashboardView.swift`, `CoreLoadView.swift`, `MemoryBreakdownView.swift` | The dashboard: tiles, charts, cores, memory, network and busiest processes |
| `Processes/ProcessesView.swift`, `ProcessInspectorView.swift` | The process table and the panel for one process |
| `History/HistoryView.swift`, `SavedHistoryView.swift`, `ExportMenu.swift` | This session, saved history and export |
| `Diagnostics.swift` | Findings |
| `ProfileView.swift` | The Profile screen |
| `Components/TimeSeriesChart.swift`, `Components/Card.swift`, `Theme.swift` | The one chart type, cards and colors. The chart draws its own axes, because those of Swift Charts kept memory with every update |

**`DarwinScope/DarwinScopeApp.swift`** connects everything: live or sample data, the folder for history, the first screen (`--screen`), and quitting. Quitting waits until a profile has ended and the last readings are saved.

**`Scripts`**: `swift.sh` runs SwiftPM with or without Xcode, and `bundle.sh` builds and signs the app for this Mac.

## Test programs

| Path | Contents |
| --- | --- |
| `Sources/SyntheticWorkload/main.c` | A fixed split between two functions, with a choice of threads and stack depth |
| `Sources/WorkloadSupport/phases.c` | The engine of S1 to S4: draws phases from a seed, runs them and logs the truth |
| `Sources/WorkloadSupport/include` | `WorkloadSupport.h` has the interface and the format of the log, `WorkloadRandom.h` the random numbers |
| `Sources/PhaseWorkload/main.c` | S1 to S3. Fast functions do independent additions, slow ones a chain of divisions |
| `Sources/AlgorithmWorkload/main.swift` | S4: sorting, compression, hashing, matrices and counting words |
| `Sources/BurstWorkload/main.c` | One process of C1, which computes in bursts and sleeps in between |

## Experiments

| File | Contents | Worth noticing |
| --- | --- | --- |
| `ExperimentSupport/Plan.swift` | Every stage, condition, seed and order of runs | The order is random but the same each time, so a stopped session can go on |
| `ExperimentSupport/Run.swift` | One run and its files | The record is written last, so a run with a record is complete |
| `ExperimentSupport/Replay.swift` | Runs the policy on recorded windows | Must give the same decisions as the live run |
| `ExperimentSupport/Tuning.swift` | Finds settings of equal cost | Never sees an error |
| `ExperimentSupport/MachineState.swift`, `Disturbance.swift` | Is the Mac quiet, and was a run disturbed? | The decision does not look at samples |
| `ExperimentSupport/WorkloadLog.swift` | Reads what a test program logged | Skips a last line that was cut off |
| `ExperimentSupport/NativeTools.swift` | Runs Apple's Time Profiler | Counts the samples, because an empty recording once passed as complete |
| `ExperimentSupport/CounterExperiment.swift` | The process-counter experiment | |
| `ExperimentSupport/OwnCost.swift` | What `dscope` and the app cost as whole processes, and whether their memory grows | Measures from outside, so drawing counts too. The rule for "growing" was fixed before the first long run |
| `ExperimentRunner/main.swift` | The command that runs all of it | Refuses uncommitted code, and does each run in a process of its own |
| `StackBenchmark`, `StoreBenchmark` | Cost of a stack sample and of history | |
| `CounterCheck`, `FeasibilityChecks` | Checks of what the counters and the kernel do | They print evidence and judge nothing |

**Analysis**, in `docs/research`: `analysis/analyze.py` makes every table of the evaluation, `check_h1.py` recomputes the main result independently, and `compare_native.py` covers Time Profiler. `sim/` holds the simulations from before the experiments and the check of false alarms.

## Tests

| Tests | What they show |
| --- | --- |
| `Tests/DarwinScopeEngineTests` | Collectors against real processes, known splits and known call chains |
| `LiveTargetTests.swift` | A parent for every suite that samples a live program, so that they run one at a time |
| `Tests/SamplingPoliciesTests` | The policies on invented windows |
| `Tests/DarwinScopeStoreTests`, `DarwinScopeDiagnosticsTests`, `DarwinScopeTelemetryTests` | Summaries and storage, detection rules, and shared types |
| `Tests/ExperimentSupportTests` | The plan, the conditions and the tuning |
| `App/Tests/DarwinScopeAppCoreTests` | The app's state without a window |
| `App/Tests/DarwinScopeUITests` | Draws each screen offscreen in light and dark, and reads the names that accessibility gets |
| `App/Tests/LiveDataTests` | The app's models on the real engine |

`scripts/test.sh` runs the engine's tests and `App/Scripts/swift.sh test` the app's. `.github/workflows/ci.yml` runs both for changes to code, and only the app's when nothing but the app changed. Virtual machines count no instructions or cycles, so checks that need them are skipped there.

## Where to start for a change

| To do this | Start here |
| --- | --- |
| Show a new system value | A type in `DarwinScopeTelemetry`, a collector, then `Sampler.collect` |
| Change a bottleneck limit | `DetectionRules.swift` |
| Add a kind of finding | `Finding.Kind`, a call to `follow` in `BottleneckDetector`, then the wording in the app's `Finding.swift` |
| Save another value | `SystemMetric` and `Bucket.add` in `Rollup.swift`. The schema stays the same |
| Try another sampling policy | A case in `PolicyKind`, then `rate` and `observe` in `SamplingPolicy.swift` |
| Make a program profilable | Link `CDarwinShim` and call `ds_hand_over_task()` first thing in `main` |
| Add a screen | A case in `RootView.Section` and its view |
