# Known limitations

What DarwinScope cannot do, what has not been checked, and which problems are open. The [evaluation report](research/evaluation-report.md#10-limitations) lists the limits of the study.

## Open problems

- **The app's memory grows** by about 8 MiB an hour while its window is open, and its CPU use rises slowly too. One cause was found and removed, but not all of the growth is explained. Restarting the app frees the memory. See the [measurements](architecture.md#7-what-measuring-costs) and the [debugging history](debugging-history.md#an-app-whose-memory-grows).
- **"Show Process" on the Diagnostics screen** opened the wrong finding in one of three tries by hand. The cause is not known.

## Stack profiling

- Only programs that call `ds_hand_over_task()` and are started by DarwinScope can be profiled. Running apps are out of reach by design.
- It has been tried on C and Swift test programs from this repository only, and needs code built with frame pointers.
- `dscope profile` and the Profile screen differ from the evaluated setups: they use one general precision target and tell apart every function. Their accuracy has not been measured.
- Waiting counts as time, so a function that sleeps can come out on top.
- A program with several threads has one change signal for all of them, because macOS gives the counters per process.
- Swift function names are readable on macOS 27 with Swift 6.4 or later. Elsewhere they stay in the compiler's encoded form.

## Monitoring

- Detailed values are not available for processes of other users, including system daemons. They are listed as restricted.
- Processes that start and exit between two snapshots are not seen.
- CPU counters can lag by about 10 ms, so very short intervals carry visible error.
- Core types come from undocumented device data. They are reported as unknown if they disagree with the documented core counts.
- There is no network traffic per process, because public interfaces do not provide it. Disk activity is given per process only.
- Network rates have not been compared with another tool. The byte counters were checked by sending a known amount over loopback.
- Traffic of a virtual machine with a network adapter of its own can be counted twice in the network total.

## Diagnostics, history and reports

- The limits for bottlenecks are judgment, not measured. High use can be real work, such as a build, and the rules cannot tell the difference.
- History and bottleneck detection do not include network traffic.
- History is written once a minute. A crash can lose up to a minute, plus the periods still being filled.
- With about 700 processes, `dscope --save` writes about 150 MB to disk an hour.
- Saving a report has been tried only in the folder that the save panel opens on.

## Tested on

- All runs by hand and all measurements were made on one Mac, an Apple M6 with macOS 27.2.1 and Swift 6.4.4. GitHub Actions builds and tests on macOS 26 with Swift 6.3.3. macOS 15 has not been tried.
- The app has not been tested by listening with VoiceOver. Its controls have accessibility names.
