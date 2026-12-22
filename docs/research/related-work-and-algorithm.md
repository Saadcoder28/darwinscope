# Related work and algorithm choice

Status: draft 1, 2026-12-21. Workstream: research.

## 1. Summary

- **Adaptive sampling for monitoring is well studied.** DarwinScope must not claim to have invented it.
- **Proposed contribution:** a scheduler that splits a fixed CPU budget across targets. It samples each one at a rate proportional to the square root of its variability divided by its sampling cost.
- **Defensible claim today:** an application and measured evaluation of known allocation theory in a setting where I found no prior published evaluation. My search was one session of web searches, not a systematic review.
- **Where to apply it:** thread and stack sampling, not process counters. First timings on the development Mac put a sweep of all readable counters at roughly 0.2 ms, too cheap to need a scheduler (section 7).
- **Evidence so far:** a synthetic simulation only. It supports building the scheduler and shows two weaknesses (section 6). There are no macOS accuracy results yet.

## 2. Existing macOS tools

| Tool | Collection | Sampling policy | Relevance |
| --- | --- | --- | --- |
| Instruments, Time Profiler | Call stacks on a timer | Fixed | Apple says it can suffer aliasing when periodic work matches the timer ([WWDC25](https://developer.apple.com/videos/play/wwdc2025/308)) |
| Instruments, CPU Profiler | Call stacks per CPU, driven by its cycle counter | Follows clock frequency | Apple recommends it over Time Profiler for CPU work (same session) |
| Processor Trace | Every user-space branch | No sampling | M4 or later. Apple cites about 1% overhead (same session) |
| [samply](https://github.com/mstange/samply) | Suspend and unwind, 1000 Hz default | Fixed, but [skips the unwind when a thread used no CPU](https://docs.rs/crate/samply/0.13.1/source/src/mac/thread_profiler.rs) | A simple form of adaptation we should copy for stacks |
| [macmon](https://github.com/vladkens/macmon) | IOReport and SMC | Not checked | Power focus. Shows the fragility of private interfaces |
| [Stats](https://github.com/exelban/stats) | Menu bar metrics | Not checked | Its README says disabling costly modules can cut its CPU and power use by up to 50% in some cases |

I did not verify how Activity Monitor or `top` schedule their sampling. Measure them as baselines instead of describing their internals.

## 3. Adaptive monitoring research

| Work | Control signal | Decision | Gap relative to DarwinScope |
| --- | --- | --- | --- |
| AdaM ([Trihinas et al.](https://grid.ucy.ac.cy/assets/files/publications/pdfs/AdaM_final.pdf)) | Confidence in a moving estimate of the metric's change | Lengthen the interval while confident, else reset to minimum | Each metric alone, no shared budget |
| FAST and L-SIP, as described in the AdaM paper | FAST: PID controller with Kalman filter | Adjust the interval | Same. I have not read the originals |
| Volley ([Meng et al., ICDCS 2013](https://research.spec.org/icpe_proceedings/2013/p373.pdf)) | Likelihood of crossing an alert threshold | Sample more when a violation is likely | Needs a threshold. I could only reach summaries, which report up to 90% lower cost on 800 VMs |
| [Yaseen et al. 2021](https://arxiv.org/abs/2110.05554) | Nyquist-Shannon analysis | Pick a rate to match signal bandwidth | Bursty CPU load is not band-limited |
| CS-MON ([Huang thesis, 2015](https://core.ac.uk/download/190334391.pdf)) | Estimated sparsity | Compressive sampling | Recovery work happens at a separate station |
| [Mertz and Nunes 2023](https://arxiv.org/pdf/2305.01039) | Application response time | Change trace sampling rate | Needs instrumented applications |
| Atys ([Sun et al. 2025](https://arxiv.org/html/2506.15523v1)) | Shift in the hot-function distribution between windows | Multiply or divide stack-sampling frequency | Closest work for stacks. One target at a time |
| Linux perf ([docs](https://docs.kernel.org/5.3/admin-guide/sysctl/kernel.html)) | Time spent handling samples | Lower the rate when a CPU limit is exceeded | Overhead-bounded, but does not weigh information gained |

**Budget allocation across many sources** has been solved for web crawling. [Azar et al., PNAS 2018](https://www.erichorvitz.com/Crawl_1801519115.full.pdf) maximize freshness of many pages under a bandwidth limit. Their optimal rates involve a square root of importance times change rate, and can drop pages that change too fast. A [later paper](https://arxiv.org/html/2502.02430v3) adds noisy signals that a page changed. This is the nearest theoretical ancestor and must be cited.

**Sampling accuracy.** [Mytkowicz et al., PLDI 2010](https://plv.colorado.edu/papers/profilers-pldi10.html) found that four Java profilers disagreed because they did not sample randomly. [Burchell et al. 2023](https://stefan-marr.de/downloads/mplr23-burchell-et-al-dont-trust-your-profiler.pdf) found disagreement persists between modern profilers. So stack sampling here must randomize its interval, and Instruments is a comparison, not ground truth.

[Google-Wide Profiling](https://research.google/pubs/pub36575/) (Ren et al., 2010) is the standard reference for low-overhead continuous profiling.

## 4. What makes this setting different

1. **CPU counters are cumulative.** Two reads give the exact average over the gap, up to counter freshness. Slower sampling loses *when* work happened, not *how much*.
2. **Many targets, one small budget.** A Mac runs hundreds of processes, most of them idle.
3. **Unequal cost.** The kernel walks a target's threads on each read, so cost depends on the target.
4. **Free hints.** Cumulative context switches and wakeups reveal activity inside a gap even when average CPU looks flat.

## 5. The model

Derived here for CPU counters, where it can be checked against exact answers. Section 7 extends it to stacks.

For process *i*, let *f* be samples per second, *c* the CPU cost of one sample, *w* a user weight (higher for the inspected process), and *v* the variation rate: the sum of squared level changes per second.

Reconstruct CPU load as its average between samples. If load moves in steps that are rare relative to the gap, the time-averaged squared error is

    E_i = v_i / (6 f_i)

A step of size *a* at fraction *u* of a gap leaves variance a²u(1−u), which averages a²/6 over uniform *u*. Brownian-style drift gives the same form.

Minimize Σ wᵢEᵢ subject to Σ cᵢfᵢ ≤ B. With a Lagrange multiplier:

    f_i = B · sqrt(w_i v_i / c_i) / Σ_j sqrt(w_j v_j c_j)

This is the square-root rule familiar from Neyman allocation. It is not new mathematics.

**Estimating v** from two adjacent averages m₁, m₂ over gaps d₁, d₂:

    v̂ = 3 (m₂ − m₁)² / (d₁ + d₂)

smoothed over about 10 s. A numerical check on one synthetic step process found:

| Gap | Measured error / predicted | v̂ / true v |
| --- | --- | --- |
| 0.1 s | 1.02 | 0.96 |
| 1 s | 0.94 | 0.89 |
| 5 s | 0.81 | 0.55 |

So the model weakens when several changes fall in one gap (this process averaged one change per 5 s), and slow sampling underestimates variation.

**Required guards**

- A minimum rate, so quiet processes are still checked.
- A maximum rate set by measured counter freshness (check V6).
- Subtract the noise floor from v̂, or stale counters will look like real variation.
- One shared tick with sampling batched on it. A timer per process would add wakeups.
- Charge measured cost, including the scheduler itself and process discovery.

## 6. Candidates compared

| Candidate | Strength | Weakness | Decision |
| --- | --- | --- | --- |
| Fixed rate | Simple, predictable | Spends equally on idle processes | Baseline |
| AIMD (halve on change, else lengthen) | Simple, no model | Needs a hand-picked threshold, ignores cost | Baseline |
| AdaM-style confidence | Published | No shared budget | Baseline, adapted |
| Threshold likelihood (Volley) | Strong for alerts | Needs thresholds | Out of scope |
| Nyquist | Principled for smooth signals | Poor fit for bursts | Rejected |
| Compressive sampling | Few samples | Recovery cost on the same machine | Rejected |
| Reinforcement learning | Flexible | Hard to explain, overhead, training data | Rejected |
| **Square-root budget allocation** | Closed form, uses cost, explainable | Can miss hidden bursts | **Selected** |

**Synthetic simulation.** 60 invented processes, 300 s, 20 seeds, identical budgets. Values are mean squared error relative to uniform fixed-rate sampling, lower is better, with 95% bootstrap intervals.

| Scenario | AIMD | Square-root | Oracle (knows true v) |
| --- | --- | --- | --- |
| Mixed variation | 0.54 (0.50–0.57) | **0.39 (0.36–0.44)** | 0.29 |
| All processes alike | 1.23 (1.22–1.24) | 1.04 (1.02–1.05) | 0.88 |
| Active set swaps halfway | 0.53 (0.49–0.57) | 0.49 (0.43–0.56) | 0.33 |
| 40 ms bursts every 200 ms | 0.97 (0.95–0.98) | 0.87 (0.85–0.89) | 0.99 |

What this shows:

- The gain depends on processes differing. When all are alike, the selected method is about 4% **worse** than uniform.
- After a sudden change, its advantage over AIMD is not clear. The intervals overlap.
- Fast periodic bursts defeat every policy here, including the oracle.
- The signals and costs are invented, and neither the scheduler nor the fixed cost of each wakeup was charged. Both favor the adaptive methods. **Do not quote these as DarwinScope results.**

Code: [`sim/allocation_sim.py`](sim/allocation_sim.py). Raw output: [`sim/results-synthetic.csv`](sim/results-synthetic.csv).

## 7. Where the method is worth applying

**Probably not to process counters.** The engine workstream's timings on the development Mac (Apple M6, macOS 27.2.1, one run, normal use) are 64 µs to list 704 processes and a median of 0.29 µs per `proc_pid_rusage`. For 518 readable processes, a full sweep costs roughly 0.2 ms:

| Sweep rate | Estimated read cost, share of one core |
| --- | --- |
| 1 Hz | 0.02% |
| 10 Hz | 0.2% |
| 20 Hz | 0.4% |

Faster than about 20 Hz is not useful either. The same run saw CPU counters lag by up to 10.7 ms, which is a large error over a 50 ms gap. So within the useful range, reading everything is already cheap, and choosing which processes to read saves little.

**Remaining test.** Measure the fixed cost of a wakeup and the per-process cost of processing and storage. Adaptive counter sampling stays in scope only if per-process work is at least half of engine cost at 10 Hz. If wakeups dominate, the useful lever is to wake less often.

**Better targets: thread inspection and stack sampling.** Each has a much higher unit cost:

- A full thread listing scans the target's thread list once per thread.
- A stack sample suspends a thread, so it also slows the target.

The model carries over to stacks. Let process *i* use *u* cores, and let *p_k* be the share of its time in function *k*. With random sampling at rate *f* per thread, the variance of the estimated function times scales as

    E_i ∝ u_i (1 − Σ_k p_k²) / f_i

which again has the form *v / f*, with v_i = u_i (1 − Σ p_k²). The same square-root rule follows. In words: sample busy processes with spread-out profiles more, and idle or single-hotspot ones less. This is a derivation, not yet simulated or tested.

**Recommendation:** fixed-rate counters, with the adaptive budget spent on threads and stacks. Permission limits it to processes the user builds or launches, so the "many targets" case becomes many threads across a few processes. Atys is then the closest prior work and must be a baseline.

## 8. Research questions

1. At equal profiler cost, does square-root allocation of stack samples reduce error in function times, against fixed-rate and Atys-style policies?
2. Can cheap counters (CPU time, context switches, wakeups) steer the costly samples well? This is the part most likely to be specific to this project.
3. How often does the profiler exceed its CPU budget, and under what load?

If question 1 comes out negative, report it. The measured characterization of macOS counter cost and freshness (checks V1, V5, V6) would still be useful by itself.

## 9. Before any novelty claim

- Read the full Volley, FAST and L-SIP papers.
- Search ACM DL and IEEE Xplore for budgeted per-process monitoring, and follow citations from Azar et al.
- Record search terms and dates here.
