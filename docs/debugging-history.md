# Debugging history

The problems that taught us most while building DarwinScope: what we saw, what caused it, how it was fixed, and how we know. Each entry links to the pull request with the details. Where a cause was never proven, the entry says so.

## Wrong measurements

These matter most in a profiler, because nothing crashes. The numbers are just wrong.

### Samples that blamed the wrong function

**Pull request [#37](https://github.com/Saadcoder28/darwinscope/pull/37), 22 December 2026**

- **Seen:** in a trial, the sampled profile did not match the test program's own timing. One function really used 79% of the CPU time in a phase but got 68.5% of the samples. About 10% of the samples in that phase belonged to no timed function.
- **Cause:** the profiler found callers by following frame pointers. Small library routines often have no stack frame of their own. Their caller's address is then only in the link register, so the walk skipped the caller.
- **Fix:** the capture reads the link register too, and looks there right after the program counter.
- **Evidence:** on the same seed, the function got 78.2% of the samples, and unattributed samples fell from 10.2% to 0.00%. The cost of a sample did not change measurably.
- **Lesson:** more samples would never have revealed this, because the error does not shrink with their number. It took a test program that knows the true answer.

### Samples that came late when the display was off

**[#49](https://github.com/Saadcoder28/darwinscope/pull/49) and [#51](https://github.com/Saadcoder28/darwinscope/pull/51), 24 and 25 December 2026**

- **Seen:** with the screen locked, the profiler took 34 to 37 samples a second instead of 50. Windows of 50 ms lasted up to 60 ms.
- **Cause:** macOS delays ordinary waits so that several timers can share one wake-up. A wait of 20 ms ended about 7 ms late.
- **Fix:** a strict kernel timer (`kevent64` with `NOTE_CRITICAL`). The thread's priority stays the same.
- **Evidence:** 47 to 51 samples a second afterwards. In the tuning runs that followed, one of 280,692 windows was longer than 52 ms. The programs that read process counters had the same fault: readings due every 50 ms came 40 to 60 ms apart before, and 49 to 51 ms after.
- **Price:** the profiler used 0.11% to 0.12% of a core instead of 0.07% to 0.08%, partly because it now takes the samples it was asked for.
- **Lesson:** a trial under the real conditions, with limits set beforehand, stopped the long experiment before it could record bad data. Earlier trials had shown the effect too, at about 40 samples a second, but its cause was found only then.

### A benchmark that was far too optimistic

**[#38](https://github.com/Saadcoder28/darwinscope/pull/38), 22 December 2026**

- **Seen:** reading the counters of one process took 0.29 µs in a benchmark. In a trial with 422 processes, it was about 8.5 µs for each.
- **Cause:** not proven. The benchmark read the same process over and over, which may keep its data in the processor's caches.
- **Result:** a hypothesis built on the first figure failed. Reading all counters 10 times a second took 2.79% of a core in the final experiment, where less than 0.5% was expected.
- **Lesson:** measure the operation the way it will be used. The hypothesis was kept as written, so that it was judged against the original expectation.

### Functions named after their neighbor

**[#25](https://github.com/Saadcoder28/darwinscope/pull/25), 22 December 2026**

- **Seen:** a test of the call chain failed once. That failure came from the test, which did not expect samples inside the function that reads the clock. A closer look at 10,000 samples then found 4 with the name of an unrelated function.
- **Cause:** those samples were in the linker's jump stubs, which have no symbols. The lookup gave them the name of the last function before them.
- **Fix:** a lookup stops at the end of the section.
- **Lesson:** a test that fails once deserves a look, even when the test itself is at fault.

### Counters that start again at 4 GiB

**[#67](https://github.com/Saadcoder28/darwinscope/pull/67), 26 December 2026**

- **Suspected:** Apple's kernel source suggested that the network counters most examples use are cut to 32 bits for other vendors' programs.
- **Test:** 5,368,709,620 bytes were sent over the loopback interface. The common source counted 1,093,069,824. The one that DarwinScope uses counted 5,388,037,084, which includes packet headers.
- **Lesson:** this was a fault avoided and not one repaired. Reading the source gave the suspicion, and a test of more than 4 GiB settled it.

### A recording with nothing in it

**[#58](https://github.com/Saadcoder28/darwinscope/pull/58) and [#59](https://github.com/Saadcoder28/darwinscope/pull/59), 26 December 2026**

- **Seen:** in a trial, macOS refused Apple's CPU Profiler the hardware counters. It saved an empty recording, and our runner marked it as complete.
- **Cause:** the runner looked only at when the recording started and ended.
- **Fix:** it now exports each recording and counts the samples. It stops if there are none, and repeats a run that has too few. CPU Profiler was left out of the comparison.
- **Lesson:** check that a result has content, not only that a step finished.

## Tests that failed now and then

### Live tests that competed for the processor

**[#31](https://github.com/Saadcoder28/darwinscope/pull/31), 22 December 2026**

- **Seen:** a test on `main` failed sometimes on GitHub, right after an unrelated change to the app.
- **Cause:** four test suites each ran a program that keeps a core busy, all at the same time, on runners with three cores. The test expected the adaptive method to be slow at the very end, but it was still sampling faster than the test allowed. Why is an assumption: a waiting program is sampled at the same place repeatedly, which can look like a change.
- **Fix:** all tests that sample a live program run one at a time. The test checks that the lowest rate is reached and that the total stays low.
- **Lesson:** the latest change is not always the cause. This test came from an earlier pull request.

### Code that one compiler accepts and another does not

**[#19](https://github.com/Saadcoder28/darwinscope/pull/19) and [#20](https://github.com/Saadcoder28/darwinscope/pull/20), 22 December 2026**

- **Seen:** the app compiled on the Mac with Swift 6.4.4 but not on GitHub with 6.3.3.
- **Cause:** the older compiler could not work out the types in one long closure in reasonable time.
- **Fix:** the types are written out. A check for slow expressions found no others.
- **Lesson:** adding the app to the automatic checks found this on the first run.

## Faults in the tools

### Output that vanished

**[#18](https://github.com/Saadcoder28/darwinscope/pull/18), 22 December 2026**

- **Seen:** `dscope` ran for several seconds with its output sent to a file. After it was interrupted, the file held no snapshots at all.
- **Cause:** output to a file is collected in large blocks, and the last block was lost.
- **Fix:** each line is written as soon as it is complete. There is no automatic test for this.

### History that wrote far more than it stored

**[#78](https://github.com/Saadcoder28/darwinscope/pull/78), 27 December 2026**

- **Seen:** `dscope --save` wrote about 1.5 GB to disk in the four-hour run.
- **Cause:** it wrote every 10 s, and each write changes a page for every process and metric, however few values are new.
- **Fix:** it writes once a minute. The same history is kept, but a crash can lose up to a minute.
- **Evidence:** a second four-hour run wrote 0.59 GB instead of 1.55, 62% less. A simulation had predicted a cut of 66%.
- **Lesson:** the size of a database does not show how much is written to it.

### The end of one profile that failed the next

**[#68](https://github.com/Saadcoder28/darwinscope/pull/68), 26 December 2026**

- **Seen:** the first automatic check of the Profile screen failed. A new profile was marked as failed although nothing was wrong with it.
- **Cause:** a race. The old profile was already shown as finished while its task was still winding down. If a new one started in that moment, the end of the old one was taken for the end of the new one.
- **Fix:** runs are numbered, and anything from an earlier run is ignored.
- **Evidence:** a test that starts 50 profiles in a row fails without the fix.
- **Lesson:** cancelling a task does not cover the case where the task has already finished its work.

### A result lost because the program had ended

**[#70](https://github.com/Saadcoder28/darwinscope/pull/70), 26 December 2026**

- **Seen:** on an overloaded Mac, a test failed because the end of a profiled program was reported as a system error. `dscope profile` would have lost its result.
- **Cause:** a race. A program's task disappears shortly before its exit can be seen. The profiler asked once, in between, and was told that the program had not ended.
- **Fix:** it asks again for up to a second.
- **Lesson:** two views of the same event in the kernel need not change at the same moment.

### A tool that did not use what the study had found

**[#75](https://github.com/Saadcoder28/darwinscope/pull/75), 26 December 2026**

- **Seen:** while writing the documentation, we noticed that `dscope profile` and the app slowed down to 10 samples per second. The study had rejected that value and evaluated 25.
- **Cause:** 10 was still the default in the code. The experiments always set their own value, so nothing pointed to the difference.
- **Fix:** both use 25 now, and a test compares their settings with the evaluated ones. The published results were not affected.
- **Lesson:** a result is only worth something to users if the product runs what was tested.

### A chart drawn at zero

**[#11](https://github.com/Saadcoder28/darwinscope/pull/11), 22 December 2026**

The memory chart was drawn as a line at zero. This was found by looking at the images that the tests draw, and a test now covers it. Drawing without an error does not mean drawing the right thing.

## Still open

### An app whose memory grows

**[#77](https://github.com/Saadcoder28/darwinscope/pull/77) and [#80](https://github.com/Saadcoder28/darwinscope/pull/80), 27 December 2026**

- **Seen:** in a four-hour run on 26 December, the app's memory grew by 12.5 MiB an hour after the first hour.

**First attempt: a fix that passed the test and failed the real check**

- **Suspected:** the time labels of the charts. Their axis values were dates, so every update brought new ones, and the chart library seemed to keep the label of each.
- **Change (#77):** the charts use positions from 0 to 1, which stay the same, and write the times as text.
- **In the test:** without a visible window, the dashboard's heap after 4,000 updates was 718.5 MiB before and 14.4 MiB after.
- **In the real app:** another four-hour run grew by 15.2 MiB an hour. With one run each, this does not mean that it got worse, but the growth had another cause.
- **A sign that was there:** the test grew far faster than the app did. It showed a real fault, but not the one we were looking for.

**Second attempt: a cause in the visible window**

- **Found:** in a window on the screen, Swift Charts kept small records with every update. In a test with made-up data, each update of our chart kept 14.6 blocks of memory. Curves with Apple's own axes kept 14.4, and the same without axes kept none. A computed binding for the pointer position kept about 2 more.
- **Change (#80):** the charts draw their own grid lines and labels, keep the vertical range of the plot at 0 to 1, and use a plain binding.
- **In the test:** in a visible window with made-up data, the dashboard kept 0 blocks for each update over about 2,500 updates, against 57 before.
- **In the real app:** a third four-hour run grew by 8.0 MiB an hour. That is less, roughly half, but again it is one run, and the growth is not gone.

**What is left**

- The rest is not explained. Before #80, AppKit's records for views that SwiftUI adds again grew by about 2.4 MiB an hour. #80 does not change those, and they were not measured again.
- **Lesson:** a test that reproduces a symptom need not reproduce its cause. Twice, a short test showed no growth and the real app still grew. Only the long run of the real app decides.

## Never fully explained

- **The app once used 7.5% of a core** in a seven-minute run ([#26](https://github.com/Saadcoder28/darwinscope/pull/26)). A change to the charts cut the instructions for each update by 27%, and a later run averaged 2.4%. The change is too small to explain the difference, and the two runs were not controlled.
- **"Show Process" opened the wrong finding** in one of three tries by hand ([#57](https://github.com/Saadcoder28/darwinscope/pull/57)). Rows already stay in place while the pointer is over them ([#53](https://github.com/Saadcoder28/darwinscope/pull/53)). It was not reproduced. The automatic test for this also failed once, was made steadier, and the old failure did not return in 38 repeats ([#61](https://github.com/Saadcoder28/darwinscope/pull/61)). The steadier test has since failed once too, and then passed 43 times ([#71](https://github.com/Saadcoder28/darwinscope/pull/71)).
- **The counters signaled changes that were not there**, 9 times in 114 s at 1000 samples a second ([#32](https://github.com/Saadcoder28/darwinscope/pull/32)). After the timer was fixed, there were none in 72 s. The Mac was also less busy, so the timer may not be the only reason.
- **The simulation predicted a gain on a steady program**, and the experiment found none. This is described in the [evaluation report](research/evaluation-report.md#6-against-the-simulation).

## What we would do again

1. **Build test programs that know the right answer.** They exposed the most serious error.
2. **Rehearse under the real conditions** and set the limits before looking.
3. **Look at every failure that happens once.** Some led to real faults.
4. **Write down what was not proven.** A fix that seems to work is not yet an explanation.
