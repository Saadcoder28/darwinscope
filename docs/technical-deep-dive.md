# Technical deep dive

How the difficult parts of DarwinScope work, and why they work that way. The [architecture document](architecture.md) shows how the parts fit together, and the [code walkthrough](code-walkthrough.md) says what is in each file. This document explains the mechanisms.

1. [Turning counters into rates](#1-turning-counters-into-rates)
2. [Time on Apple Silicon](#2-time-on-apple-silicon)
3. [What the kernel lets you read](#3-what-the-kernel-lets-you-read)
4. [Getting access to a program](#4-getting-access-to-a-program)
5. [Reading a stack](#5-reading-a-stack)
6. [From address to function name](#6-from-address-to-function-name)
7. [Taking samples at the right moments](#7-taking-samples-at-the-right-moments)
8. [The adaptive policy](#8-the-adaptive-policy)
9. [Keeping the cost under a limit](#9-keeping-the-cost-under-a-limit)
10. [Adding up an adaptive profile](#10-adding-up-an-adaptive-profile)
11. [Streams, actors and threads](#11-streams-actors-and-threads)
12. [History on disk](#12-history-on-disk)
13. [Finding bottlenecks](#13-finding-bottlenecks)
14. [Knowing the right answer](#14-knowing-the-right-answer)

## 1. Turning counters into rates

The kernel does not report "this process uses 40% CPU". It reports how much CPU time the process has used since it started. A rate needs two readings:

```
CPU use = (CPU time now - CPU time before) / (uptime now - uptime before)
```

Four details decide whether the result is right:

- **Divide by the measured time, not the requested interval.** A timer set to 1 s can end late. Dividing by 1 would then show a load that never existed.
- **The first reading has no rate.** It is `nil`, not zero.
- **A counter that goes backwards has no rate either.** For a network interface, it means that a new one took over the name.
- **Some counters wrap.** The ticks of each core are 32 bits wide. Subtracting with Swift's wrapping operator `&-` gives the right difference across a wrap.

**A slow sampler loses detail, not totals.** Because the counters are cumulative, reading them once a second misses no CPU time. It only hides when within the second it was used. This is a real difference from stack sampling, where a moment without a sample is lost.

Code: `ProcessRates` in `ProcessCollector.swift`, `CoreTicks` in `CPUCollector.swift`, `NetworkCollector.sample`.

## 2. Time on Apple Silicon

**Mach ticks are not nanoseconds.** `proc_pid_rusage` gives CPU time in ticks of the Mach clock. On Intel Macs a tick was one nanosecond, so old code often leaves out the conversion. On the development Mac a tick is 125/3 ns, about 41.7. Without the conversion, a busy core would show as 2.4%.

The conversion multiplies by 125 first, which could overflow 64 bits for very large counters. `MachTimebase.nanoseconds` therefore keeps the full 128-bit product and divides that.

**Three clocks are in use:**

| Clock | Used for | Why |
| --- | --- | --- |
| `CLOCK_UPTIME_RAW` | All differences and deadlines | Never jumps. Stops while the Mac sleeps |
| Wall-clock date | Display and stored history | People need it, but it can be set back |
| `CLOCK_THREAD_CPUTIME_ID` | What the profiler itself costs | Counts only the time that this thread ran |

Comparing the first two reveals sleep: the date moves on and the uptime does not. The app uses this to break the chart line (`TelemetryHistory.sleptBefore`).

**CPU counters lag.** The kernel updates a thread's CPU time when the thread enters the kernel or is switched out. For a thread that only computes, the counter moved in steps of up to 10.7 ms. This is why the policy looks at windows of 50 ms and not of 10.

## 3. What the kernel lets you read

**Other users' processes are refused.** The kernel compares user IDs. For a process of another user, `proc_pid_rusage` fails with `EPERM`, but the process can still be listed. So a result is an enum with four cases: available, restricted, exited and failed. The type forces every screen to decide what to show, and a refusal can never look like 0%.

**A PID is not an identity.** macOS reuses PIDs. A process is its PID plus its start time (`ProcessIdentity`). `exec` replaces the program but keeps both, so the collector also compares the kernel's short name to know when to read the path again.

**Lists can grow while you read them.** `sysctl` first tells the size and then fills a buffer. A process that starts in between makes the second call fail with `ENOMEM`. The code leaves room for some more and tries again, a limited number of times.

**Memory statistics are rationed.** After a few calls in a second, `host_statistics64` keeps answering, but from a cache, and reports success. Asking more often gives no better data, so `Sampler` reads memory about once a second.

**Core numbers do not follow core types.** On the M6, core 0 is an efficiency core. The device tree says which core is which, but undocumented. `CoreMap` uses it only if its counts agree with the documented ones, and otherwise reports the type as unknown.

## 4. Getting access to a program

To read another program's stack, you need its **task port**: a Mach port that gives control over the program. The usual call, `task_for_pid`, needs a special entitlement or an administrator, and with it could open other programs too.

DarwinScope turns this around. **The program gives its own task port away.**

```mermaid
sequenceDiagram
  participant P as Profiler
  participant K as Kernel
  participant T as Test program
  P->>P: Create a receive port
  P->>K: posix_spawn, with that port as the program's bootstrap port
  K->>T: Start
  T->>T: Calibrate
  T->>P: Message with its own task port and a reply port
  P->>K: pid_for_task
  K->>P: PID behind the port
  P->>P: Is it the PID that was launched?
  P->>T: Reply with the real bootstrap port
  T->>T: Put it back and start working
```

- **Why the bootstrap port?** A new process inherits almost nothing, but it always gets a bootstrap port, normally the connection to `launchd`. `posix_spawnattr_setspecialport_np` replaces it, which gives the program a way to reach the profiler. Afterwards the program needs the real one back, or system services would not work.
- **Why the check?** The message could carry any task port that its sender holds. `pid_for_task` must return the launched process. The profiler does not collect the process (`waitpid`) before the check, so its PID cannot have been given to another one.
- **What happens to other programs?** They never send the message. After 5 s they are ended, unsampled.
- **What does the program inherit?** An environment with one variable that says that a profiler launched it, and only the three standard file descriptors. Without that variable, `ds_hand_over_task` does nothing. Otherwise a program started normally would offer its task port to `launchd`.

The price is that this works only for programs built for it. The gain is that no other app can be reached, by design and not by policy.

Code: `handoff.c`.

## 5. Reading a stack

On arm64, functions keep a linked list on the stack. Register `x29`, the **frame pointer**, points to a pair of values:

```
frame pointer → [ caller's frame pointer | return address ]
                          ↓
                [ its caller's frame pointer | return address ]
```

`ds_capture_stack` does the following:

1. Suspend the thread.
2. Read its registers: program counter, link register and frame pointer.
3. Follow the list, reading 16 bytes for each frame out of the other program's memory.
4. Resume the thread.

**It is written in C and allocates nothing in between.** Swift may allocate memory or take a lock where the source shows neither. The time between suspend and resume is time taken from the program, and it is kept short and predictable. The function refuses to sample its own process, because it could stop the thread that has to resume it.

**The walk must survive bad data.** The thread can be stopped at any instruction, so the list can be half built. The loop ends if an address is zero or misaligned, if a read fails, if the next frame is not higher than this one, or after 128 frames. Stacks grow down, so a caller's frame is always higher, and that rule also makes a circle impossible.

**The high bits are removed.** Apple Silicon can store a signature in the unused high bits of a pointer (pointer authentication). User addresses fit in 47 bits, so the rest is masked off.

**A function without a frame hides its caller.** Small library routines often do not set up a frame. While one runs, the frame pointer still belongs to its caller, so the first return address on the list is that of the *caller's* caller. The missing address is in the **link register**, `x30`, where the call instruction put it.

The link register cannot be trusted blindly. Once a function has made a call of its own, it holds an address inside that function. The code therefore treats it as a hint: it is used when it points to a different function than the one running and does not repeat the next address on the stack.

Leaving this out had a real cost. One function showed 68.5% of the samples in a phase in which it used 79% of the time. The [debugging history](debugging-history.md#samples-that-blamed-the-wrong-function) tells how it was found.

**Cost:** about 12 µs of profiler CPU for a stack of 4 frames, 29 for 35 and 73 for 125. That is roughly 10 µs plus half a microsecond per frame.

## 6. From address to function name

Programs are loaded at a random address. The difference from the address that the linker planned is the **slide**. The profiler finds the real address in the program's own list of loaded images. So:

```
address in the file = sampled address - slide
```

`MachOSymbols` reads the symbol table out of the program's file, keeps the functions and sorts them. A lookup is a binary search for the last function that starts at or before the address.

Three traps:

- **A return address points *after* the call.** If the call is the last instruction of a function, that is already the next function. Return addresses are looked up at one byte less. The program counter is not.
- **The table does not say where a function ends.** The linker's jump stubs have no symbols, so they would get the name of the function before them. A lookup stops at the end of the section, which keeps the stubs apart.
- **System libraries have no file to read.** They live in the shared cache, which is mapped at the same address in every process until the next restart. So the profiler looks up those addresses in *itself*, with `dladdr`, after checking that the target has the same library at the same address.

**Profiles count time for the program's own functions.** `innermostProgramFunction` walks outward until it reaches a function of the program. Time in `memcpy` counts for whoever called it. This is also cheaper, because no system library has to be looked up.

## 7. Taking samples at the right moments

**Random gaps.** With samples every 10 ms exactly, a program that repeats something every 10 ms is always caught at the same point. The gaps are drawn from an exponential distribution instead:

```
gap = -ln(1 - u) / rate        u is random in 0..<1
```

This distribution has no memory: a sample is equally likely at any moment, however long ago the last one was. That also makes lateness harmless. If a sample is late, the next gap is drawn from now, and nothing has to be caught up.

**Exact waits.** To save power, macOS lets timers end late so that several can share one wake-up. With the display off, a wait of 20 ms ended about 7 ms late, and the profiler reached 34 to 37 samples a second instead of 50. `PreciseTimer` uses `kevent64` with `NOTE_CRITICAL`, the documented way to ask for no delay. It does not raise the thread's priority, which would push aside the very program being measured.

**A thread, not a task.** Sampling blocks for its whole run. Swift's shared thread pool has about as many threads as cores, and a blocked one is missing for everybody. `LiveProfileSource` starts a thread of its own.

## 8. The adaptive policy

Every 50 ms the policy gets the functions that were sampled and the program's instructions per cycle. It returns the rate for the next 50 ms. It is a pure value type without a clock, random numbers or system calls, so a recorded run can be replayed and must give the same decisions.

### When is a profile precise enough?

If a function has the true share *p*, then after *n* independent samples the estimate has a standard error of

```
sqrt(p × (1 - p) / n)
```

With 200 samples, the standard error is:

| True share | Standard error |
| --- | --- |
| 50% | 3.5 percentage points |
| 10% | 2.1 |
| 1% | 0.7 |

Four times the samples halve the error. So there is a point at which more samples are hardly worth their price. The policy samples at up to 1000 per second until it has its target number, and then drops to the minimum rate. That takes about a fifth of a second for 200 samples.

### Noticing a change with counters

Instructions per cycle (IPC) say how smoothly the processor gets through the code. Independent additions run several at a time, while a chain of divisions waits for each result. When a program starts doing something else, IPC tends to move.

- The policy keeps a reference that follows slowly: 90% old, 10% new.
- A window more than 20% away from it counts as a change. The old samples are thrown away and fast sampling starts again.
- A window with fewer than 4 million cycles, about 1 ms of work, is ignored. Its ratio would be mostly noise.

The signal is nearly free, since one call returns both counters, and it is fast: typically 34 ms on workload S1.

### Noticing a change with stacks

Some changes leave IPC alone. In S4, the counters showed 61% of the changes. So five times a second, the samples of the last second are compared with the older ones of the same segment, using a two-sample chi-square test:

```
        (√(N/O) × old_f - √(O/N) × new_f)²
sum of  ──────────────────────────────────      O, N: number of old and new samples
                old_f + new_f                   old_f, new_f: those in function f
```

The square roots make both sides comparable when one has many more samples. Without a change, the sum is about *d*, the number of functions minus one, and varies by √(2*d*). The bar is six of these standard deviations above *d*: 9.5 for two functions, 21 for five and 56 for twenty.

**The bar is less strict than "six standard deviations" sounds.** The sum does not follow a bell curve, least of all with few functions. A [small simulation](research/sim/false_alarms.py) of a program that never changes shows how often the test is wrong:

| Profile | False changes per hour, at 25, 50 and 100 samples per second |
| --- | --- |
| Two functions, 75% and 25% | 26, 32, 34 |
| Five equal functions | 7, 5, 6 |
| Twenty equal functions | 2, 1, 1 |

A false change costs a short burst of samples and starts the estimate again. It does not make the profile wrong. For a program with only two functions, a bar that depends on the exact distribution would be better. The evaluated workloads have 5 and 20.

### Why the minimum rate is not lower

The first design dropped to 10 samples per second. When a hidden change comes, the stack test needs new samples to notice it, and at 10 per second they arrive slowly. In simulation, this design gave no gain on S4. In the evaluation, the minimum was therefore half of the baseline's rate: 25 at the middle budget of 50.

`dscope profile` and the app use the same 25. One setting still differs: they aim for 200 samples for every program, while the evaluation tuned the number for each workload, from 75 to 431 at that budget. So they do not run at exactly the evaluated cost, and their accuracy was not measured.

## 9. Keeping the cost under a limit

`BudgetGuard` sits between the policy and the timer. It knows what sampling cost over the last 10 s. If that is above the limit, 5% of a core by default, it lowers the rate:

```
allowed rate = (limit / cost of one sample) × (limit / share used recently)
```

The first factor is the rate that uses the limit exactly. The second pays back what was used too much.

It is separate from the policies on purpose. A mistake in a policy can waste samples, but cannot take over a core. With shallow stacks it never acts, because 1000 samples a second cost about 1.5% of a core. At 73 µs per sample, 1000 a second would be about 7%, and it would.

It limits the *profiler's* CPU time, not that of the whole app or `dscope`. Those have no limit, and their [measured cost](architecture.md#7-what-measuring-costs) is higher. The pause of the program is reported separately by the experiments: 1.4% slowdown at 1000 samples per second.

## 10. Adding up an adaptive profile

At a fixed rate, the share of samples is the share of time. With an adaptive rate it is not. Most samples come from just after a change, so counting them would favor whatever ran then.

`ProfileSummary` averages over time instead. After each window it takes the policy's current estimate and weights it with the length of the window. The number of samples says how certain the estimate is, but not how much it counts.

For the same reason the store keeps a **time-weighted** mean of CPU load (section 12). It is one idea in two places: when the sampling rate varies, average over time and not over samples.

## 11. Streams, actors and threads

| Problem | Solution |
| --- | --- |
| Collecting must not wait for the screen | An `AsyncStream` that keeps the newest 8 snapshots. A slow reader loses the oldest, and gaps in `sequence` show it |
| Only one place may change the app's state | `MonitorModel` and `ProfileModel` live on the main actor |
| Writing to disk must not block the screen | `TelemetryStore` is an actor, behind a queue of 60 snapshots |
| A `Sampler` or `StackProfiler` must have one owner | Neither is `Sendable`, so the compiler refuses to share it |
| Stopping a blocking loop | An atomic flag, checked before every 50 ms window |

**Deadlines are multiples of the interval.** Waiting "1 s after I finished" would drift by the time that each snapshot takes. `LiveTelemetrySource.tick` counts from the start instead. If it falls behind, it skips the missed deadlines and does not run them in a burst.

**Late messages need a number.** Cancelling a task does not undo what it has already sent. `ProfileModel` counts its runs and ignores anything from an earlier one. Before it did, the end of one profile could fail the next.

**Quitting takes a moment.** The app first ends a running profile. If it quit in the middle of a sample, the test program could stay suspended. Then it writes what is still in memory.

## 12. History on disk

A month at one snapshot per second is 2.6 million rows for each value. The store keeps three resolutions: 1 s for an hour, 10 s for a day and 1 min for 30 days.

**Each row holds mean, minimum, maximum and time covered.** The mean alone would hide a short spike. The time covered tells a quiet minute from one in which the Mac slept.

The mean can be updated without keeping the values:

```
covered = covered + t
mean    = mean + (value - mean) × t / covered
```

**Each resolution is built from the snapshots themselves.** An interval that crosses the border between two periods counts for both, each with its part.

**The same period can arrive twice**, after a restart for example. `INSERT … ON CONFLICT DO UPDATE` merges the two inside the database, with the same formula.

**SQLite runs with a write-ahead log and `synchronous = NORMAL`.** A power cut can lose the last few writes but not damage the file. Rows are written once a minute in one transaction. Each write changes a page for every process and metric, however few values are new, so writing every 10 s wrote three times as much in a simulation. The price is that a crash can lose up to a minute, plus the periods still being filled.

**The file is private from the first moment.** It is created with mode 0600 before SQLite opens it. SQLite gives its extra files the same mode.

## 13. Finding bottlenecks

A limit alone would be useless. A value near 90% crosses it many times a minute. `BottleneckDetector` turns readings into **episodes** in four steps:

1. **Smooth.** An exponential average over about 5 s. The weight is `1 - exp(-elapsed / 5)`, so the result does not depend on how often snapshots come.
2. **Wait.** The value has to stay high for a time before it is reported: 30 s for all cores, 2 minutes for one process.
3. **Let go slowly.** An episode ends only once the value has been below 80% of the limit for 10 s.
4. **Start again after a long gap.** After more than 60 s without snapshots, nobody knows what happened, so everything ends.

**Growing memory** is harder, because programs take and return memory all the time. `Growth` keeps the *lowest* value of each minute. Over ten minutes, that floor must rise by 100 MB and 20%, and in at least 8 of the 10 steps. One large allocation raises it once, so it does not count.

These limits are judgment. They were not derived from measurements, and a finding says that a limit was crossed, not that something is wrong.

## 14. Knowing the right answer

A profiler that is slightly wrong looks exactly like one that is right. So the test programs measure themselves.

- **They log their own CPU time for every function**, read from the thread's CPU clock around each piece of work. They also count units of work, which gives a second measure and shows how much sampling slowed them down.
- **A seed decides everything**: how long the phases are and what share each function gets. Two methods can be compared on the same sequence.
- **Work comes in blocks of 5 ms**, in random order, so that a phase looks the same throughout.

**The error of a profile** is the sum of the absolute differences between estimated and true shares: 0 is perfect and 2 is completely wrong. It is taken after every window and averaged, so being right late costs something.

**Pairs, medians and intervals.** For each seed, the error of one method is divided by that of the other. The result is the median over ten seeds, with an interval from resampling the ten values. Ratios within a pair remove the difference between easy and hard seeds.

**Equal cost.** A method that takes more samples is trivially more accurate. The adaptive policies were tuned until they used the CPU time of the baseline. The tuning program never sees an error, so it cannot favor one.

The [evaluation report](research/evaluation-report.md) has the results, and the [methodology](research/experiment-methodology.md) the rules.

## Where the design would have to change

| To support | Needed |
| --- | --- |
| Programs with many threads | A trigger for each thread. Counters are public per process only, so one trigger serves all threads today |
| Programs that wait | Skip the stack of a thread that used no CPU. Waiting now counts as time |
| Code without frame pointers | Unwind tables, which are slower to follow while a thread is stopped |
| Any running program | `task_for_pid` with a debugger entitlement and an administrator's approval. Decided against, see [architecture](architecture.md#11-decisions) |
