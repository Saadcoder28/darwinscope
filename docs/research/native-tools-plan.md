# Plan: comparison with Apple's profiling tools

Status: plan, 2026-12-26. Nothing has been recorded. Workstream: research. It fills in section 9 of the [experiment methodology](experiment-methodology.md).

## 1. Question

Over a whole run of S4, how close do Time Profiler, CPU Profiler and DarwinScope each come to the CPU time that the program logged for its own functions?

- **Apple's tools are a reference, not ground truth.** The program's log is the truth for all of them.
- **This does not test adaptive sampling.** It compares one total per run, not how fast a profile follows a change. The [evaluation](evaluation-report.md) covers that.
- **There is no pass or fail.** Results are described, and no claim of "better than Instruments" will be made. Apple's tools record much more, for any program, with full symbol names.

## 2. What needs approval

**Nothing here is run until the owner has agreed to the recording.**

| Step | Administrator rights | Prompt that may appear |
| --- | --- | --- |
| Read-only checks (section 4) | No | None expected |
| Recording with `xctrace` | Normally no | **A password dialog from macOS**, the first time a developer tool inspects a process after login. Apple's [`DevToolsSecurity` manual](https://www.unix.com/man-page/osx/1/DevToolsSecurity/) says that installing Xcode normally turns this off for administrators and developers |
| | | **A privacy warning from `xctrace`**. Its [manual](https://keith.github.io/xcode-man-pages/xctrace.1.html) mentions such warnings without listing them |
| Signing a copy of our test program, only if recording is refused | No | None expected |
| Exporting and analyzing | No | None |

Whether a prompt appears on this Mac is **unknown** until the trial. Rules for it:

- Only the owner answers a prompt. If a password is asked for and the owner prefers not to give it, the comparison ends there and is reported as not done.
- Never run `sudo`, `DevToolsSecurity -enable` or anything else that changes a security setting.
- The trial does not use `--no-prompt`, which would skip the warnings unseen. The unattended session uses it only if the owner has seen the warning and agreed.
- Record only our own test program, by process ID. Never use `--all-processes`.

## 3. Preparation in the code

**One small change is needed.** `AlgorithmWorkload` stops unless our profiler launched it, so `xctrace --launch` cannot start it. A new `ExperimentRunner native` command would:

1. Wait for a quiet Mac and launch S4, both as in the evaluation.
2. Start `xctrace` attached to that process ID, or start one of our own policies, or neither.
3. Note the uptime when `xctrace` reports that recording has started (`--notify-tracing-started`).
4. Record 150 s, and use the part **from 20 s to 140 s after launch**. A run whose recording started later than 20 s does not count and is repeated once.
5. Save the program's log, the system load and the CPU time of the `xctrace` process.

It needs a test and a pull request like any other change.

## 4. Commands

**Checks first.** They only read:

```sh
DevToolsSecurity -status                    # is the password dialog turned off?
xcodebuild -version
xcrun xctrace list templates                # must list both templates below
codesign -d --entitlements - AlgorithmWorkload
```

**Recording**, as started by the runner:

```sh
xcrun xctrace record --template 'Time Profiler' --attach <pid> --time-limit 150s \
  --notify-tracing-started darwinscope.recording --output <run>.trace
xcrun xctrace record --template 'CPU Profiler' --attach <pid> --time-limit 150s \
  --notify-tracing-started darwinscope.recording --output <run>.trace
```

**Export:**

```sh
xcrun xctrace export --input <run>.trace --toc --output <run>.toc.xml
xcrun xctrace export --input <run>.trace --output <run>.xml \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
```

For CPU Profiler the table should be `cpu-profile`. The table of contents confirms the names. Success is judged by whether the trace can be exported, because `xctrace` has been [reported](https://charleswiltgen.github.io/Axiom/reference/xcprof-ref) to return an error after saving a usable one.

**If attaching is refused:** release builds may lack the `get-task-allow` entitlement, which lets developer tools attach. An Apple engineer names its absence as the [likely cause](https://developer.apple.com/forums/thread/681687) of such failures. Then sign a copy of our own test program, and use that copy in every condition:

```sh
codesign -s - -f --entitlements get-task-allow.plist <copy of AlgorithmWorkload>
```

## 5. Runs

| Condition | Setting |
| --- | --- |
| Time Profiler | As the template comes |
| CPU Profiler | As the template comes |
| DarwinScope, fixed rate | 1000 samples per second |
| DarwinScope, adaptive method | Middle budget, tuned value from the evaluation |
| No profiler | Reference for slowdown and system load |

Five seeds, 1101 to 1105, which nothing has used before. Each seed runs every condition once, in random order: **25 runs**. All of them use one build and one macOS version, so the numbers are not mixed with the evaluation's.

| Part | Time | Owner |
| --- | --- | --- |
| Checks and a trial with each tool, 30 s each, on seed 9201 | About 10 minutes | **At the Mac**, for prompts |
| 25 runs of about 3.5 minutes | About 1.5 hours | Away. Same conditions as the evaluation: mains power, screen locked, nobody using the Mac |
| Export and analysis | Unknown. The trial will show | Not needed |

The times are estimates. The trial also shows how large a trace is. If the 25 traces would take more than 10 GB, each one is exported and deleted before the next run.

## 6. Comparing the profiles

**Truth.** CPU time per function between 20 s and 140 s, from the program's log. The log has a total about once a second. At the two ends, the value is interpolated.

**Matching.** As in the evaluation, a sample counts for the nearest function on its stack that the program times (`algorithm_…`). Samples with no such function are "unattributed" and count as error.

**Share of each function:**

| Tool | Estimate |
| --- | --- |
| Time Profiler | Sum of its sample weights, in time |
| CPU Profiler | Sum of its sample weights, in cycles |
| DarwinScope, fixed rate | Number of samples |
| DarwinScope, adaptive | Mean of its 50 ms estimates. Counting samples would be wrong, because the rate changes |

**Reported for each tool**, as the median and range over the five seeds:

1. **Error:** sum of absolute differences from the true shares, 0 to 2, as in the evaluation.
2. **Largest error in one function**, in percentage points, with its name. An early version of DarwinScope undercounted one function because library routines hid their caller. This shows whether Apple's tools have the same difficulty.
3. **Unattributed share** and **number of samples**.
4. **Slowdown:** work done by the test program, against the run without a profiler on the same seed.
5. **Cost:** CPU time of the `xctrace` process, and the rise in system load against the run without a profiler.

**Limits of the comparison**

- **The costs are not alike.** Part of Apple's work happens in the kernel and in system services, so the CPU time of `xctrace` is a lower limit. System load includes everything, but it is noisy. DarwinScope's figure covers its profiling thread.
- **CPU Profiler counts cycles, not time.** If functions run at different clock speeds, its shares differ from the log without being wrong.
- **Recording times are aligned only roughly**, to when the notification arrives. Over 120 s, being off by 0.1 s changes little, but phases of a fraction of a second could not be compared.
- **Five runs of one program on one Mac** show large differences only.

## 7. Data

- Traces stay on the Mac, because they can contain names of other processes and details of the Mac.
- The published data is one row per run: sample weights per function, costs and the program's own log. Before publishing, check that it names no process but ours.
