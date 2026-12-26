# macOS telemetry API feasibility

Status: draft 2, 2026-12-22, with check V10 and stack targets updated on 2026-12-26. Workstream: research.
For: the engine workstream, then the app workstream for what the UI can and cannot show.

## How to read the evidence labels

| Label | Meaning |
| --- | --- |
| **[S]** | Read in Apple's published XNU source, tag `xnu-12377.121.6` (dated 2026-06-17, macOS 26 series). |
| **[D]** | Stated in Apple documentation or an Apple session. |
| **[R]** | Reported by a third party. |
| **[U]** | Inference or general knowledge. Not checked. |
| **[M]** | Measured by the engine workstream on the development Mac (Apple M6, macOS 27.2.1) on 2026-12-21, on 2026-12-22 for V17 and sampling cost, and on 2026-12-26 for V10. Single run, not a benchmark. |

**Only items marked [M] have been run on a Mac.** The Mac runs macOS 27, and no macOS 27 kernel source was identified among the published tags, so every other [S] item must still be confirmed there. Section 8 lists the checks (V1 to V17).

## 1. What this means for the engine

1. **Do not poll `host_statistics` or `host_statistics64` fast.** Third-party callers get a random 2 to 10 fresh answers per one-second window. The allowance is kept per flavor and is shared by every third-party process on the Mac. Past it, the call still returns `KERN_SUCCESS`, with cached data. [S] `osfmk/kern/host.c`
   - On the Mac, 50 calls over about 1 s returned 15 distinct answers [M]. That fits the source if the calls straddled two windows (4 to 20 answers), but the window boundary was not recorded.
   - Use `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` for CPU. It has no such limiter: 50 of 50 calls were distinct. [S, M]
   - Read `HOST_VM_INFO64` at 1 Hz or slower.
2. **Per-process CPU, memory, disk, instructions, cycles and energy need no root for the user's own processes**, through `proc_pid_rusage` and `proc_pidinfo`. [S]
3. **Other users' processes, including root daemons, return `EPERM`.** That was 186 of 704 processes on the development Mac [M]. They can still be listed with name, uid, parent and start time. Show them as "restricted", never as 0%. [S, M]
4. **CPU times from `proc_pidinfo` task info and `proc_pid_rusage` are Mach ticks, not nanoseconds.** Convert with `mach_timebase_info`, which is 125/3 on the development Mac [M]. Thread times from `PROC_PIDTHREADINFO` are already nanoseconds, rounded to microseconds. [S]
5. **CPU counters are cumulative, so a slow sampler loses timing detail but not total CPU time.** This shapes the whole research design.
6. **Stack sampling is limited to programs that cooperate.** The profiler launches them, and in this project they are the test programs of this repository. Such a program can hand over its own task port, which needs no root, prompt or debugger entitlement [M]. See section 5.
7. **Apple Silicon power through IOReport is unstable.** One project reports that macOS 27 broke the usual counters. Use `ri_energy_nj` instead.

## 2. Permission model

`proc_security_policy` in `bsd/kern/proc_info.c` decides libproc access. It first calls a mandatory-access-control hook (where the sandbox can refuse), then compares the caller's uid with the target's uid. A mismatch needs `PRIV_GLOBAL_PROC_INFO`, which root has. [S]

| Data | Own processes | Other users' processes |
| --- | --- | --- |
| Pid, name, uid, parent, start time (`sysctl KERN_PROC_ALL`) | Yes [S] | Yes, no uid check in the handler [S] |
| `PROC_PIDT_SHORTBSDINFO`, `PROC_PIDPATHINFO` | Yes [S] | Yes, explicitly exempt [S] |
| `PROC_PIDTASKINFO`, `PROC_PIDTASKALLINFO`, `PROC_PIDTBSDINFO` | Yes [S] | `EPERM` [S] |
| `proc_pid_rusage` | Yes [S] | `EPERM` [S] |
| Thread list and thread info | Yes [S] | `EPERM` [S] |
| Open files and sockets | Yes [S] | `EPERM` [S] |
| Task control port (`task_for_pid`) | Restricted, see section 5 | Root only, and still restricted |

These checks do not depend on the target's hardened runtime, so counters for the user's own signed apps should work. [U, V2]

**App Sandbox:** developers report that `proc_pid_rusage` works only outside it ([forum thread](https://developer.apple.com/forums/thread/655349), not an Apple statement) [R]. Ship DarwinScope unsandboxed.

**Distribution:** notarized distribution needs a paid membership, which the $0 budget rules out [U]. Plan on building from source with local signing.

**API stability:** `libproc.h` says its interfaces are "private interfaces" and "subject to change in future releases" [S], although it ships in the SDK. Keep every libproc call behind one module.

## 3. Recommended source per metric

### System-wide

| Metric | Source | Notes |
| --- | --- | --- |
| Per-core CPU | `host_processor_info`, `PROCESSOR_CPU_LOAD_INFO` | Values are 10 ms ticks, truncated [S]. A 100 ms interval holds only 10 ticks per core, so resolution is about 10 percentage points. Subtract as `UInt32` with wrapping (`&-`). Free the returned array with `vm_deallocate`. |
| Core types | `sysctl hw.nperflevels`, `hw.perflevelN.*` | Which index maps to which core type needs V12. |
| Memory breakdown | `host_statistics64`, `HOST_VM_INFO64` | 1 Hz or slower. |
| Fast free-page signal | `sysctl vm.page_free_count` | Not limited: 49 of 50 calls distinct [M]. Undocumented, so optional. |
| Memory pressure | `DISPATCH_SOURCE_TYPE_MEMORYPRESSURE`, plus `sysctl kern.memorystatus_vm_pressure_level` | The sysctl has no privilege check on macOS [S]. It returns the dispatch-level values, not an ordinal scale. |
| Swap | `sysctl vm.swapusage` | Public struct `xsw_usage`. |
| Network per interface | `sysctl` interface MIB (`IFMIB_IFALLDATA`, `IFDATA_GENERAL`) | See the trap below. |

**Network byte-counter trap.** For third-party callers the routing sysctls (`NET_RT_IFLIST`, `NET_RT_IFLIST2`) round byte counts down to 1 KiB. The macro also casts to `uint32_t`, so even the 64-bit `IFLIST2` counters would wrap at 4 GiB. The interface MIB path shows neither step [S].

Sending 5 GiB over the loopback interface confirmed this on macOS 27 [M]:

| Source | Bytes counted |
| --- | --- |
| Sent by the test, without packet headers | 5,368,709,620 |
| Interface MIB, with headers | 5,388,037,084 |
| `NET_RT_IFLIST2` | 1,093,069,824, because it starts again at 4 GiB |

`IFLIST2` also moved in steps of 1 KiB. Reading all 26 interfaces through the MIB took about 2 µs of CPU.

**Traffic per process is not available.** `proc_pid_rusage` has no network fields, and the `libproc` socket calls give buffer sizes, not bytes transferred. The engine workstream found no public header for the source that Apple's `nettop` uses.

### Per process

Use `proc_pid_rusage(pid, RUSAGE_INFO_V6, …)` as the main call. One call returns [S]:

- User and system time, plus the share spent on performance cores (`ri_user_ptime`, `ri_system_ptime`). The development Mac's M6 has **three** core levels: 2 Super, 4 Performance and 6 Efficiency cores [M]. Which of them these fields count is unknown (V12)
- Instructions and cycles, so IPC without root
- Energy in nanojoules, total and performance-core. This is a kernel estimate
- `ri_phys_footprint`, resident size, wired size and lifetime peak footprint
- Disk bytes read and written, and logical writes
- Idle and interrupt wakeups
- `ri_runnable_time`, time runnable including running [S], so runnable minus CPU time should show CPU contention (V13)

Request V6 and fall back to V4 when the call returns `EINVAL`.

Add `PROC_PIDTASKINFO` only when you need thread count, running threads, context switches, faults or syscall counts. Those fields are `int32_t` and the kernel **clamps** them at `INT32_MAX` instead of wrapping [S]. Treat a clamped value as "unavailable".

**Cost grows with thread count.** Both calls hold the target's task lock and walk its threads [S]. Sampling has a small effect on the target, and cost per process is not constant.

**Cost: a microbenchmark was low, a realistic trial was not** [M]. Reading 422 different processes 10 times a second took 3.6% of one core in a 20-second trial, about 8.5 µs per process. Use that figure for planning until it has been measured properly. The first, lower figures came from reading one process repeatedly. `KERN_PROC_ALL` took 64 µs for 704 processes. `proc_pid_rusage` V6 had a median of 0.29 µs with no extra threads and 8.3 µs with 500 threads. From those, a full sweep of 518 readable processes would take roughly 0.2 ms, or 0.2% of one core at 10 Hz. An earlier probe gave higher figures (0.17 ms and 1.1 µs), so treat this as an order of magnitude. It excludes wakeups, processing, storage and drawing.

**Memory number to display:** use `ri_phys_footprint`. It is believed to match Activity Monitor's "Memory" column [U, V8].

### Per thread

| Call | Gives | Status |
| --- | --- | --- |
| `PROC_PIDLISTTHREADS` then `PROC_PIDTHREADINFO` | Times, state, priority, name | Public header [S] |
| `PROC_PIDTHREADID64INFO` | The same, by 64-bit thread id | Public header, but the matching list flavor (`PROC_PIDLISTTHREADIDS`) is private [S] |
| `PROC_PIDTHREADCOUNTS` | Per-core-type cycles, instructions, energy | Private header [S]. Do not use in the core engine. |

- The public list returns user-space thread handles, which can be reused after a thread exits.
- Each thread lookup scans the target's thread list, so a full listing is quadratic in thread count [S]. Do it only for the inspected process.
- `pth_cpu_usage` is a decayed scheduler estimate scaled to 1000 [S]. Compute rates from time deltas instead.

## 4. Process identity and lifecycle

- **Identity is (pid, start time), not pid.** Pids are reused. Start time is in `KERN_PROC_ALL` for all processes [S].
- **Discovery:** one `sysctl KERN_PROC_ALL` returns every process. The list can grow between the size call and the data call, so retry on `ENOMEM`.
- **Exit:** register `EVFILT_PROC` with `NOTE_EXIT`. The kernel has no uid check for plain `NOTE_EXIT` [S].
- **Following forks:** `NOTE_TRACK` is no longer supported and returns `ENOTSUP` [S].
- **Short-lived processes:** a process that starts and exits between scans is invisible. Endpoint Security would report it but needs an Apple-granted entitlement and root [U]. Report this as a known blind spot. The gap between system CPU and the sum over visible processes gives an estimate, which also includes restricted processes.
- **Races:** a process may exit between listing and reading. Treat `ESRCH` as a normal exit, not an error.

## 5. Stack sampling

An external sampler needs the target's task control port. There are two ways to get it.

**The target hands it over (selected).** The profiler launches a test program, and the program sends its own task port to the profiler over a Mach port. On the development Mac this worked with an ad hoc signed C program, using either `mach_ports_register` inheritance or `posix_spawnattr_setspecialport_np` to give the child the profiler's port. With the received port, `task_threads`, `thread_suspend`, `thread_get_state` and `mach_vm_read_overwrite` of a stack frame all succeeded. There was no `task_for_pid` call, debugger entitlement, administrator prompt or root, and System Integrity Protection was unchanged. [M]

The macOS 26 source explains why. A task's right to its own control port is immovable, meaning it cannot be sent, for platform binaries and for processes under the enhanced IPC policy. The default for other programs on macOS leaves it movable. [S] `osfmk/kern/task.c`, `osfmk/ipc/ipc_policy.c` This has three consequences:

- It works only for programs that cooperate. It gives no access to other applications.
- Test programs must not opt in to enhanced process hardening, which could block the transfer. [U]
- The default is a kernel setting that Apple already makes stricter on its other platforms [S], so a later macOS could change it. Report a failed transfer as "stack sampling unavailable".

It also works with a Swift test program (workload S4) [M]. Median profiler CPU per sample of one thread was about 12 µs at 4 frames, 29 at 35 and 73 at 125, or roughly 10 µs plus 0.5 µs per frame. Eight threads took about 100 µs per capture of all eight [M]. The Mac was 90% to 95% idle. An earlier run on a busier Mac gave figures up to about 30% higher.

**The profiler asks for it with `task_for_pid` (not needed).** `task_for_pid` checks uid and credentials, then a security-policy hook, then the access server `taskgated` [S]. Apple documents that:

- A tool with `com.apple.security.cs.debugger` can get the task port of apps that carry `get-task-allow`, and not of others. A non-root user sees an administrator prompt, and the authorization lasts 10 hours. ([Apple](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.debugger.md)) [D]
- Xcode adds `get-task-allow` to debug builds. [D]

`samply` reports the same boundary in practice: it can profile binaries you compiled, but not system executables ([README](https://github.com/mstange/samply)). [R]

| Option | Coverage | Verdict |
| --- | --- | --- |
| A. DarwinScope samples itself | Self | Start here. No permission needed. |
| B. Program hands over its task port | Programs built to do so. Ours are test programs | Selected for M4. No prompt or special entitlement [M]. |
| C. `task_for_pid` on `get-task-allow` targets | Our own test programs only | Not needed. The prompt is a privileged step, so ask the owner first if this is ever revisited. |
| D. Run `/usr/bin/sample` and parse it | Our own test programs only | Fallback. Unverified (V15), and the text format is not an API. |
| E. `kperf` or `kpc` | Everything | Rejected. Needs root or ktrace ownership [S], and it is private. |

Rules for option B:

- Accept a port only if `pid_for_task` returns the pid that the profiler spawned. Do not reap the child before this check, so that its pid cannot be reused.
- Suspend, copy registers and stack, then resume. Never allocate or take a lock between suspend and resume.
- Always resume on error paths.
- Read the link register as well as the frame pointers. Small library functions without a frame of their own hide their caller from the frame chain. On workload S4 this left 10% to 12% of samples unattributed in the phases with the most library calls. With the link register, no phase had more than 0.2% [M].
- arm64e return addresses may carry pointer-authentication bits that must be stripped. [U]

## 6. Apple Silicon metrics

| Metric | Path | Verdict |
| --- | --- | --- |
| Per-process energy, performance-core time, IPC | `proc_pid_rusage` V6 | Use. |
| Thermal state | `ProcessInfo.thermalState` | Use. Public API. |
| Cluster frequency, GPU and ANE power | IOReport | Leave out of the core. |
| The same, through `powermetrics` | Needs root [U] | Leave out. |

The [macmon README](https://github.com/vladkens/macmon) says that from macOS 27 the named Energy Model counters stop updating without a private Apple entitlement [R]. An Apple engineer describes shipping on such implementation details as [risky, and asks public repos to disclose it](https://developer.apple.com/forums/thread/775197) [D].

## 7. Accuracy limits

1. **Counter freshness.** Task and thread CPU time advances when a thread enters or leaves the kernel, or is switched out [S]. A thread spinning in user code on another core can therefore look slightly behind. The nominal scheduler quantum is 10 ms [S], so staleness should be of that order. On the Mac, a user-space spinner's counter advanced in steps with a median of 1.4 ms, a 99th percentile of 9.4 ms and a maximum of 10.7 ms [M]. One stale read can therefore misplace about 10 ms of CPU time. That is up to 100% of a 10 ms interval, 20% of 50 ms and 1% of 1 s.
2. **Timestamps.** Read `mach_absolute_time()` immediately before and after each call, store the midpoint, and keep the width as an error bound. Compute rates from actual elapsed time, never the nominal interval.
3. **Sleep.** `mach_absolute_time` stops while the Mac sleeps. Also record `mach_continuous_time` so a sleep is shown as a gap.
4. **CPU scale.** Use one core = 100%, and state it in the UI. Time on performance and efficiency cores is not equal work, so show the split.

**Suggested limits:** minimum process interval 50 ms (100 ms if the numbers are shown to users), default 1 s, system CPU 250 ms or slower, memory 1 s, discovery 1 s.

## 8. Checks to run on the Mac

Record macOS version, build, chip and the raw output for each. The Status column reflects the engine workstream's single run on 2026-12-21, on 2026-12-22 for V17 and on 2026-12-26 for V10.

| ID | Check | Pass condition | Blocks | Status |
| --- | --- | --- | --- | --- |
| V1 | Call `host_statistics64` 50 times in 1 s while memory changes | Count distinct results. Expect 2 to 10 | M1 | Limited, 15 distinct. Rerun with timestamps |
| V2 | `proc_pid_rusage` V6 on the user's own processes | Success | M1 | Pass, 518 processes |
| V3 | The same on other users' processes | `EPERM`. | M1 | Pass, 186 refused |
| V4 | Spin one thread for 5 s, convert Mach ticks to seconds | Within 1% of thread CPU clock. | M1 | Pass, 0.0004% difference |
| V5 | Time 10,000 calls each: rusage V6, task info, `KERN_PROC_ALL`, `host_processor_info`; repeat for 1, 10, 100 and 500 threads | Median and p99 recorded. | M1, M5 | First medians in |
| V6 | Poll a user-space spinner from another core every 1 ms | Distribution of counter step sizes | M1, M5 | Pass, max step 10.7 ms |
| V7 | 50 calls per second to `host_processor_info` | No repeated or cached pattern | M1 | Pass, 50 of 50 |
| V8 | Compare `ri_phys_footprint` of a test program with Activity Monitor | Same value within display rounding | M1 | Not run |
| V9 | `NOTE_EXIT` on own and root-owned pid | Both register | M1 | Pass |
| V10 | Move more than 4 GiB, compare interface MIB, `IFLIST2` and `netstat -ib` | MIB keeps counting past 4 GiB | M1 | Pass over loopback. `IFLIST2` wrapped at 4 GiB. `netstat -ib` was not compared |
| V11 | `ri_energy_nj`, `ri_instructions`, `ri_cycles` on a busy process | Non-zero and increasing | M1 | Pass |
| V12 | Print `hw.perflevelN.name` and per-core indexes. Pin work by QoS and see which levels `ri_user_ptime` counts | Mapping recorded | M1 | Levels recorded. `ri_user_ptime` meaning open |
| V13 | Run twice as many spinners as cores, compare `ri_runnable_time` with CPU time | Whether the gap tracks contention | M4 | Not run |
| V14 | `task_for_pid` on our own test program, with the debugger entitlement and local signing | Works, prompt recorded. **Ask the owner before running** | Nothing | Not run. Replaced by V17 |
| V15 | `/usr/bin/sample` on our own test program | Whether it works without root or a prompt | M4 | Not run |
| V16 | Repeat V2, V7 and V11 on a hosted CI runner | Which tests must skip in a virtual machine | CI | Partly. Instructions and cycles read zero, so tests that need them must skip |
| V17 | A test program launched by the profiler sends its own task port. List threads, suspend, read registers and one stack frame | All calls succeed without root, prompt or debugger entitlement | M4 | Pass for a C program, with both ways of passing the port, and for a Swift program. Cost measured on a mostly idle Mac |

## 9. CI limits

GitHub's standard arm64 macOS runners are 3-core M1 virtual machines with 7 GB of memory. They are free for public repositories, while private repositories draw on included minutes ([GitHub](https://docs.github.com/en/actions/reference/runners/github-hosted-runners)). [D]

Use CI for builds and logic tests only. Instructions and cycles read zero on these runners, as reported by the engine workstream on 2026-12-22. That agrees with Apple's kernel notes, which limit those counts to non-virtualized devices [S]. **No benchmark result should come from CI.**

## Sources

- [XNU source, tag xnu-12377.121.6](https://github.com/apple-oss-distributions/xnu/tree/xnu-12377.121.6): `osfmk/kern/host.c`, `osfmk/kern/processor.c`, `osfmk/kern/recount.c`, `osfmk/kern/bsd_kern.c`, `osfmk/kern/task.c`, `osfmk/kern/ipc_tt.c`, `osfmk/ipc/ipc_policy.c`, `bsd/kern/proc_info.c`, `bsd/kern/kern_proc.c`, `bsd/kern/kern_event.c`, `bsd/kern/kern_sysctl.c`, `bsd/net/rtsock.c`, `bsd/net/if_mib.c`, `doc/observability/recount.md`
- [macOS 27 release notes](https://developer.apple.com/documentation/macos-release-notes/macos-27-release-notes.md): no change to these process-inspection APIs is listed. That does not prove there is none.
