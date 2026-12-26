# Running the experiments

`ExperimentRunner` carries out section 7 of the [methodology](../docs/research/experiment-methodology.md): it decides the order, waits for a quiet Mac, runs our own test programs under each policy, repeats disturbed runs and saves the raw data. It computes no error, so nothing it decides depends on the results.

## Steps

```sh
swift build -c release
.build/release/ExperimentRunner plan first     # list the runs of a stage and their duration
.build/release/ExperimentRunner run trace <data>
```

| Step | Command | Runs | Hours |
| --- | --- | --- | --- |
| 1. Record fast traces for tuning | `run trace <data>` | 20 | 0.9 |
| 2. Measure what fixed rates cost | `run floor <data>`, `run baseline <data>` | 28 | 1.3 |
| 3. Choose target sample counts | `choose <data> Experiments/tuned.json`, then commit the file | | |
| 4. Check their cost live | `run verify <data> --round 1 --tuned Experiments/tuned.json` | 36 | 1.6 |
| 5. If one is off by more than 5% | `choose <data> Experiments/tuned.json --round 1`, commit, `run verify … --round 2`. At most three rounds, each followed by `choose` | | |
| 6. Pilot | `run pilot <data> --tuned Experiments/tuned.json` | 12 | 0.5 |
| 7. First pass | `run first <data> --tuned Experiments/tuned.json` | 170 | 7.7 |
| 8. Second pass | `run second <data> --tuned Experiments/tuned.json` | 80 | 3.6 |
| 9. One hour of S4 (L1) | `run sustained <data> --tuned Experiments/tuned.json` | 1 | 1.0 |
| 10. Bursty processes (C1) | `bursts <data>` | 3 | 0.1 |
| 11. Cost of reading all counters (H3) | `counter-cost <data>` | 1 | 0.03 |
| 12. Trial of Apple's Time Profiler, **with the Mac's owner present** | `run native-trial <data>` | 1 | 0.02 |
| 13. Comparison with Time Profiler | `run native <data> --tuned Experiments/tuned.json` | 20 | 1.1 |

- `<data>` must lie outside the git checkout, for example in `../experiment-data`. Inside it, the new files would count as uncommitted changes, and the runner would refuse to start.
- `verify` skips target sample counts that an earlier round has checked. After round 3, `choose … --round 3` keeps the closest count that was checked in any round, and prints how far off it was.
- Every stage except `trial` and `native-trial` needs a release build, a committed checkout and mains power.
- Before each run, six 5-second readings of system CPU in a row must be below 5% with a nominal thermal state. After 10 minutes without that, the session stops.
- To go on after a stop, repeat the command. Finished runs are kept. What a cut-off run left behind moves to `interrupted-<time>/`.
- `run trial <data> --tuned <file> --seconds 4 --no-wait` tries out the tools in about a minute, on seeds that no experiment uses.

## What DarwinScope itself costs

This is not part of the methodology and tests no hypothesis. It measures `dscope` and the app as whole processes, from outside, so collecting, storing, formatting and drawing all count.

```sh
App/Scripts/bundle.sh
APP=App/.build/DarwinScope.app/Contents/MacOS/DarwinScope
.build/release/ExperimentRunner own-cost <data> --app $APP               # 24 runs, about 75 minutes
.build/release/ExperimentRunner soak <data> --app $APP --seconds 14400   # one run of 4 hours
```

- **Conditions of `own-cost`:** `dscope` every 1 s, 250 ms and 100 ms, every 1 s while saving history, and `dscope profile` on workload S4 with adaptive sampling; the app with its window in front, the same with its process table (`--screen processes`), and hidden. Three rounds in changing order. Each run waits for a quiet Mac, then 30 s to start up, then 120 s with a reading every 5 s.
- **`soak`** runs `dscope`, saving history, and the app side by side, with a reading every 10 s. The first 75 minutes do not count, because the app keeps an hour of readings in memory. Of the time after that, memory use counts as growing if its median in the last third exceeds that in the first third by more than 1 MiB and more than 2%. Saved history grows on disk for a day, which is expected.
- **With `--app`, a window opens and the display stays on**, because macOS does not draw a window that nobody can see. Ask the Mac's owner first. Keep the Mac unlocked and leave the window alone. Without `--app`, only `dscope` is measured, and the display may turn off.
- **Not included:** what macOS does in other processes, above all drawing windows (WindowServer), and what stack sampling costs the sampled program. Energy is the kernel's estimate for the process.
- Both programs save to a temporary folder that is removed after each run. The data has counters and no process names.

Both write to `<data>` in a directory of their own. `<round>-<condition>.json` holds `condition`, `startedAt`, `quietReadings` and `readings`; `<condition>-<time>.readings.jsonl` of `soak` has one reading per line. A reading has the time, and since the program started: CPU time, energy, wake-ups of an idle processor and bytes written; then memory footprint, threads, open files, and the whole Mac's CPU load, memory pressure level and thermal state.

## Data

Each stage has a directory in `<data>`; `verify` has one per round. All times are nanoseconds of `CLOCK_UPTIME_RAW`, which is `mach_absolute_time` in other units.

**`session-<time>.json`**: Mac model, core counts, macOS, compiler, commit and power state, once per start of the runner.

**`<run>.json`**: one per run. A run without this file is incomplete.

| Field | Meaning |
| --- | --- |
| `run` | ID, block, seed, whether it is a repeat, and the condition: workload, policy and budget in baseline samples per second. No policy means no sampling |
| `configuration` | Settings of the policy. `targetSamples` applies to the adaptive policies and `fixedRate` to the others |
| `measuredFrom`, `measuredSeconds` | The measured part, after the warm-up |
| `functions` | Names for the function numbers. The first, `?`, stands for samples in no timed function. Functions that were never sampled are missing |
| `profilerShare` | CPU time of the profiling thread over wall time for the whole run, warm-up included. 1 is one core |
| `quietReadings` | System CPU before the run, one reading per 5 s |
| `readings` | Once a second: system CPU, thermal state, memory of the profiler's process, the kernel's memory pressure level (1 normal, 2 warning, 4 critical) and swap in use. The last two decide nothing, and the tuning runs do not have them. System values are totals and never name a process |
| `targetShares` | The target's share of one core in each measured second |
| `isDisturbed` | More than two of those below 0.9, or a thermal state that was not nominal |
| `replayMatches` | Whether replaying the windows gave the same detections as the live run. Anything but `true` in a sampled run is a bug |
| `tool` | Only for runs with one of Apple's tools, see below |

**`<run>.windows.jsonl`**: one line per 50 ms window, warm-up included: end time, duration, rate asked for, samples as time and function number, the target's instructions, cycles and CPU time, the profiler's CPU time, and `change` (`counters` or `stacks`) if the policy detected one.

**`<run>.estimates.jsonl`**: line *n* is the policy's estimate at the end of window *n*: one share per entry of `functions`. All zeros before the first sample. It comes from replaying the policy code after the run, so that computing it costs the profiler nothing.

**`<run>.log`**: what the workload says it really did. [`WorkloadSupport.h`](../Sources/WorkloadSupport/include/WorkloadSupport.h) describes the lines. A phase starts at its `begin` line. The last line can be cut off, because the workload is killed at the end.

A disturbed run is repeated once at the end of its block, as `<run>-repeat`. Both stay.

### The comparison with Apple's tools

`native/` and `native-trial/` follow the [plan](../docs/research/native-tools-plan.md). They record only our own workload S4, which the runner launches, by its process ID. **Do not start either without the owner's agreement**: macOS may ask for a password or show a warning.

- xctrace's messages appear in the runner's output. It gets no answer to a question in the terminal. `run native … --no-prompt` skips its warnings, and is only for when the owner has seen them and agreed.
- Runs measure 120 s, beginning 20 s after launch, and go on for 10 s, so that the log reaches past the end.
- After each recording, the runner exports the samples and prints how many there are, never what they show. The session stops if there is no recording or no sample of our functions.
- CPU Profiler is not included. In a trial on 2026-12-26 (macOS 27.2.1, Xcode 27.3), macOS refused it the hardware counters (`Failed set kpc configuration: Operation not permitted`), and it recorded nothing.
- A run is repeated once, like a disturbed one, if its recording did not cover the measured part or holds fewer than 90% of one sample per millisecond.

`<run>.trace` is what xctrace saved, and `<run>.time-profile.xml` holds the samples exported from it. **Do not publish the trace**: it can name other processes. In `<run>.json`, `condition.tool` says which tool ran, and `tool` holds:

| Field | Meaning |
| --- | --- |
| `recordingStartedAt` | When xctrace's notification arrived. Missing if it never did |
| `exitedAt`, `exitStatus` | When the process ended, after saving. A status other than 0 decides nothing, because the recording can still be usable |
| `samples`, `expectedSamples` | Rows in the export, and one per millisecond recorded |
| `cpu` | CPU time of the xctrace process since it started, about once a second. System services do part of its work, so this is a lower limit |
| `cpuNanoseconds` | The same until it ended, saving included |
| `coversMeasuredPart` | Whether the recording started before the measured part and went on to its end |

### The second experiment

`bursts/` holds two files for each seed, from 50 processes of our own `BurstWorkload`:

- **`C1-<seed>.log`**: one line per event. `process <number> <pid> <mean burst>` comes first, then `burst` and `pause` lines with the number, the time and the process's own CPU time when a burst starts and ends.
- **`C1-<seed>.reads.jsonl`**: one line per 50 ms round, with the time of each reading and the CPU time since the process started, in the order of the process numbers. The kernel updates that counter late, by up to about 11 ms.

`C1-<seed>.quiet.json` holds the readings of the quiet check. It is written last, so a seed without it is incomplete.

`counter-cost/cost.json` has totals only: the CPU time spent on reading, the mean number of processes, and separately the CPU time for listing the processes once a second. It names no process.
