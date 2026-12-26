# Plan: comparison with Apple's profiling tools

Status: carried out on 2026-12-26, after a change that followed a trial (section 8). The results are in the [evaluation report](evaluation-report.md#9-comparison-with-time-profiler). Workstream: research. It fills in section 9 of the [experiment methodology](experiment-methodology.md).

## 1. Question

Over a whole run of S4, how close do Time Profiler and DarwinScope each come to the CPU time that the program logged for its own functions?

- **Apple's tools are a reference, not ground truth.** The program's log is the truth for all of them.
- **This does not test adaptive sampling.** It compares one total per run, not how fast a profile follows a change. The [evaluation](evaluation-report.md) covers that.
- **Only Time Profiler takes part.** Apple [recommends CPU Profiler](https://developer.apple.com/videos/play/wwdc2025/308/) as the more accurate of its two tools, but it could not record here (section 8). The result therefore says nothing about Apple's best tool.
- **There is no pass or fail.** Results are described, and no claim of "better than Instruments" will be made. Apple's tools record much more, for any program, with full symbol names.

## 2. What needs approval

**Apple's tools record nothing until the owner has agreed to it.** Step 1 in section 4 needs no agreement, because it uses only our own profiler.

| Step | Administrator rights | Prompt that may appear |
| --- | --- | --- |
| Signing a copy of our test program, and read-only checks | No | None expected |
| Recording with `xctrace` | Normally no | **A password dialog from macOS**, the first time a developer tool inspects a process after login. Apple's [`DevToolsSecurity` manual](https://www.unix.com/man-page/osx/1/DevToolsSecurity/) says that installing Xcode normally turns this off for administrators and developers |
| | | **A privacy warning from `xctrace`**. Its [manual](https://keith.github.io/xcode-man-pages/xctrace.1.html) mentions such warnings without listing them |
| Exporting and analyzing | No | None |

Whether a prompt appears on this Mac is **unknown** until the trial. Rules for it:

- Only the owner answers a prompt. If a password is asked for and the owner prefers not to give it, the comparison ends there and is reported as not done.
- Never run `sudo`, `DevToolsSecurity -enable` or anything else that changes a security setting.
- The trial does not use `--no-prompt`, which would skip the warnings unseen. The unattended session uses it only if the owner has seen the warning and agreed.
- Record only our own test program, by process ID. Never use `--all-processes`.

## 3. The runner

`AlgorithmWorkload` stops unless our profiler launched it, so `xctrace --launch` cannot start it. `ExperimentRunner` therefore has two stages for this comparison, `native-trial` and `native` ([PR 56](https://github.com/Saadcoder28/darwinscope/pull/56)). For each run it:

1. Waits for a quiet Mac and launches S4, both as in the evaluation. The trial skips the wait, because the owner is using the Mac.
2. Starts `xctrace` attached to that process ID, or one of our own policies, or neither.
3. Notes the uptime when `xctrace` reports that recording has started.
4. Goes on for 150 s and measures the part **from 20 s to 140 s after launch**. A run whose recording did not cover that part does not count and is repeated once.
5. Saves the program's log, the system load and the CPU time of the `xctrace` process.

`xctrace` gets no answer to a question in the terminal, but its messages are visible. Dialogs from macOS appear as usual. If `xctrace` ends without recording, the session stops with an error. So far this has been tested only with a script in place of `xctrace`.

## 4. Steps and commands

**Use a signed copy of our test program from the start.** The release build of `AlgorithmWorkload` lacks the `get-task-allow` entitlement, which lets developer tools attach. An Apple engineer names its absence as the [likely cause](https://developer.apple.com/forums/thread/681687) when Instruments is refused. Signing beforehand means the owner has to sit down only once. It changes a copy of our own program and nothing else on the Mac, and needs no certificate, password or administrator rights. Every condition uses the same copy, so the comparison stays fair.

**Step 1, without the owner.** Build, copy the programs, sign one of them and check that it still works with our own profiler. This records nothing with Apple's tools:

```sh
swift build -c release
bin=<data>/native-bin && mkdir -p $bin
cp .build/release/{ExperimentRunner,AlgorithmWorkload,PhaseWorkload} $bin/
cat > <data>/get-task-allow.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>com.apple.security.get-task-allow</key><true/></dict></plist>
PLIST
codesign -s - -f --entitlements <data>/get-task-allow.plist $bin/AlgorithmWorkload
codesign -d --entitlements - $bin/AlgorithmWorkload      # must list get-task-allow
$bin/ExperimentRunner run trial <data> --tuned Experiments/tuned.json --seconds 4 --no-wait
```

Then the checks that only read:

```sh
DevToolsSecurity -status                    # is the password dialog turned off?
xcodebuild -version
xcrun xctrace list templates                # must list Time Profiler and CPU Profiler
```

**Step 2, with the owner at the Mac, after they agreed.** One recording of 30 s with each tool, on seed 9201. This has been done, see section 8:

```sh
$bin/ExperimentRunner run native-trial <data> --no-wait
```

For each recording, the runner starts this command:

```sh
xcrun xctrace record --template 'Time Profiler' --attach <pid> --time-limit 30s \
  --notify-tracing-started darwinscope.recording --output <run>.trace
```

Before the owner leaves, export both traces and check that they contain our functions:

```sh
xcrun xctrace export --input <run>.trace --toc --output <run>.toc.xml
xcrun xctrace export --input <run>.trace --output <run>.xml \
  --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
grep -c algorithm_ <run>.xml
du -sh <run>.trace
```

For CPU Profiler the table should be `cpu-profile`. The table of contents confirms the names. A trace that can be exported counts as usable, because `xctrace` has been [reported](https://charleswiltgen.github.io/Axiom/reference/xcprof-ref) to return an error after saving one.

**If attaching is still refused, stop.** Report the message. Do not try other ways around it.

**Step 3, with the Mac locked and unused:**

```sh
$bin/ExperimentRunner run native <data> --tuned Experiments/tuned.json
```

Add `--no-prompt` only if the owner saw the warnings in the trial and agreed to skip them.

## 5. Runs

| Condition | Setting |
| --- | --- |
| Time Profiler | As the template comes |
| DarwinScope, fixed rate | 1000 samples per second |
| DarwinScope, adaptive method | Middle budget, tuned value from the evaluation |
| No profiler | Reference for slowdown and system load |

Five seeds, 1101 to 1105, which nothing has used before. Each seed runs every condition once, in random order: **20 runs**. All of them use one build and one macOS version, so the numbers are not mixed with the evaluation's.

| Part | Time | Owner |
| --- | --- | --- |
| Signing, checks and a trial with our own profiler | A few minutes | Not needed |
| Trial of Apple's tools, 30 s each, and a check of both traces | About 10 minutes | **At the Mac**, for prompts |
| 20 runs of about 3 minutes, plus the time `xctrace` needs to save | About 1 hour, or up to 1.5 if runs have to be repeated | Away. Same conditions as the evaluation: mains power, screen locked, nobody using the Mac |
| Export and analysis | Unknown. The trial will show | Not needed |

The times are estimates. The trial also shows how large a trace is. The runner does not export or delete traces. If the five from Time Profiler would take more than 10 GB, it must learn to do that before step 3.

## 6. Comparing the profiles

**Truth.** CPU time per function between 20 s and 140 s, from the program's log. The log has a total about once a second. At the two ends, the value is interpolated.

**Matching.** As in the evaluation, a sample counts for the nearest function on its stack that the program times (`algorithm_…`). Samples with no such function are "unattributed" and count as error.

**Share of each function:**

| Tool | Estimate |
| --- | --- |
| Time Profiler | Sum of its sample weights, in time |
| DarwinScope, fixed rate | Number of samples |
| DarwinScope, adaptive | Mean of its 50 ms estimates. Counting samples would be wrong, because the rate changes |

**Reported for each tool**, as the median and range over the five seeds:

1. **Error:** sum of absolute differences from the true shares, 0 to 2, as in the evaluation.
2. **Largest error in one function**, in percentage points, with its name. An early version of DarwinScope undercounted one function because library routines hid their caller. This shows whether Time Profiler has the same difficulty.
3. **Unattributed share** and **number of samples**.
4. **Slowdown:** work done by the test program, against the run without a profiler on the same seed.
5. **Cost:** CPU time of the `xctrace` process, and the rise in system load against the run without a profiler.

**Limits of the comparison**

- **The costs are not alike.** Part of Apple's work happens in the kernel and in system services, so the CPU time of `xctrace` is a lower limit. System load includes everything, but it is noisy. DarwinScope's figure covers its profiling thread.
- **Time Profiler samples on a regular timer.** Apple says that this can favor work that repeats at the same pace. S4 works in blocks of about 5 ms in random order, so other programs could show more of this effect.
- **Recording times are aligned by fitting** them to the program's log, because `xctrace` does not say when its clock starts (section 8). The error without this step is reported as well.
- **Five runs of one program on one Mac** show large differences only.

## 7. Data

- Traces stay on the Mac, because they can contain names of other processes and details of the Mac.
- The published data is one row per run: sample weights per function, costs and the program's own log. Before publishing, check that it names no process but ours.

## 8. Change after the trial

| Date | Change | Reason |
| --- | --- | --- |
| 2026-12-26, before any comparison run | CPU Profiler is left out. 20 runs remain instead of 25 | It recorded no samples, because macOS refused it the processor's hardware counters |
| Same day | After each Time Profiler run, the runner exports the recording and counts its rows. With none, the session stops. With fewer than 90% of one row per millisecond recorded, the run does not count and is repeated once | The runner had marked the empty recording as complete, because it looked only at start and end times. The rule never looks at the shares |
| Same day | The start of Time Profiler's clock is found by trying every millisecond within 2 s of the notification, and keeping the one at which the samples fit the program's log best. The error with the notification as the start is reported beside it | On the trial's data the clock started 585 ms before the notification. The two halves of that recording, taken separately, gave 586 and 581 ms. The plan had assumed about 0.1 s |

The trial made one 30 s recording with each tool, with the owner's agreement:

- **Time Profiler worked** with the signed copy. The export has 30,235 samples of 1 ms each, all from our test program, and names all five of its timed functions. Its shares were first compared with the program's log while the analysis script was written, before any comparison data was seen.
- **CPU Profiler attached but recorded no samples.** `xctrace` ended with status 2 and this message: `Failed to start the recording: configureHardwareCounters: Failed set kpc configuration: Operation not permitted.` The cause is unknown.
- **Size:** 13 MB for 30 s, so about 65 MB for a run and well below the 10 GB limit.
- **No password was asked for.** Both recordings started within 2.3 seconds, although developer mode was off (`DevToolsSecurity -status`).
- **No way around the refusal was tried.** Giving CPU Profiler access could need administrator rights or a changed security setting, and this project avoids both.

Nothing else changed in the design: the seeds, the other conditions, the measured part and the rest of the comparison are as they were before the trial.

The analysis is done by [`compare_native.py`](analysis/compare_native.py), which was written and tested on invented data and on the trial's recording only.
