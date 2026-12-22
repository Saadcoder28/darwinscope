# Future milestones

Milestones M0 to M8 cover the profiler, the adaptive sampling study and the final documentation. They come first. Work on the milestone below starts after them.

## M9: Hardware diagnostics and automated system validation

Status: planned. Not designed or started.

**Goal:** check from the command line whether a Mac behaves as expected under a known load, and show when a result gets worse.

| Part | Scope | Available without administrator rights |
| --- | --- | --- |
| Hardware telemetry | Supported Apple Silicon readings | Partly. Core layout, per-process energy, instructions and cycles work on the development Mac. Fan, temperature, battery and storage health readings: **open** |
| CPU and memory stress tests | Controlled load from this repository's own programs, with a time and memory limit | CPU load: yes. A safe limit for memory load, and control over which core type is used: **open** |
| Thermal pressure monitoring | Record thermal state during a test | `ProcessInfo.thermalState` is a public API, but has not been tested here under load: **open**. Finer pressure levels: **open** |
| Diagnostic test runner | A command that runs a chosen set of tests | Yes. An ordinary command-line program |
| Pass/fail reports | Structured output with the measured value, the limit and the reason | Yes. No system access needed |
| Regression detection | Compare a run with earlier runs on the same Mac | Yes, from stored results. How much normal runs vary: **open** |

"Open" means that nobody has checked it for this project yet. Check each open item before designing that part, as in the [feasibility document](api-feasibility.md). If a reading turns out to need administrator rights or a private interface, leave it out and list it as a limitation.

**Limits**

- No cost: no paid tools, services or hardware.
- No root, no private entitlements and no change to System Integrity Protection.
- Stress tests run only when the user starts them. They stop at a fixed time limit, and early if the Mac reports serious thermal or memory pressure.
- A failed test shows that a measurement was outside its limit. It does not prove a hardware fault, and reports must say so.
