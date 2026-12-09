# JIT inline-tracking lock: A/B results (dotnet/runtime#107197)

Same binary, only `DOTNET_ProfApi_RejitOnAttach` differs. **1** = runtime default (inline tracking on), **0** = off.

- Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs, 64 worker threads
- runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7)
- Mode: full; throughput = median of 3 run(s), 20 s window after 5 s warm-up

## Verdict

**Reproduced.** The stock runtime stops scaling past the core count and gets slower with more threads (P1), and turning inline tracking off removes a large part of that (P3).

**The mechanism is only partly confirmed:** P4 refuted. The slowdown is real and tied to inline tracking, but the explanation in docs/HYPOTHESES.md is incomplete.

Refuted predictions: P4. A refuted prediction means that part of the explanation is wrong or incomplete, not that the harness failed.

| ID | Prediction | Rule (fixed in advance) | Measured | Verdict |
|---|---|---|---:|:-:|
| P1 | Stock runtime does not scale past the core count: calls/s at 64 threads / peak at <= 16 threads | supported <= 0.80, refuted > 0.95 | 0.423 | **SUPPORTED** |
| P2 | With tracking off, oversubscription does not collapse: calls/s at 64 / at 16 threads | supported >= 0.80, refuted < 0.50 | 1.104 | **SUPPORTED** |
| P3 | Effect size: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 4.570 | **SUPPORTED** |
| P4 | Threads wait instead of running: busy cores default / off at 64 threads | supported <= 0.80, refuted > 0.95 | 1.010 | **REFUTED** |
| P5 | The wait is not a managed lock: Monitor contentions per call at 64 threads (default) | supported <= 0.01, refuted > 0.10 | 0.000 | **SUPPORTED** |
| P6 | Single thread, retained: cost-per-call slope with tracking on / off (off floored at 1 us per 1k calls) | supported >= 2.0, refuted < 1.2 | 22.424 | **SUPPORTED** |
| P7 | Lists do not shrink: ms/call after releasing everything / first bucket (tracking on) | supported >= 1.3, refuted < 1.1 | 7.770 | **SUPPORTED** |
| P8 | Recycling bounds growth: slope when dropping / slope when retaining (tracking on) | supported <= 0.50, refuted > 0.90 | -0.087 | **SUPPORTED** |
| R-workstation-gc | P3 holds under workstation-gc: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 1.678 | **SUPPORTED** |
| R-tieredpgo-off | P3 holds under tieredpgo-off: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 3.601 | **SUPPORTED** |

Limits of what this shows: `DOTNET_ProfApi_RejitOnAttach=0` removes the whole inline-tracking map, so P3 shows the map is the cause, not whether the cost is lock waiting (P4, P5 are indirect) or the linear list scan (P6-P8). Native lock-wait stacks were not captured. See docs/HYPOTHESES.md.

## 1. Headline: does the stock runtime scale with threads?

Workload: compile + invoke a projection per call, no preload. **default** = nothing set (stock runtime). **off** = `DOTNET_ProfApi_RejitOnAttach=0`, shown only as a reference for what the same code can do.
Speed-up = calls/s relative to 1 thread. Ideal scaling is min(threads, 16). *Cores busy* well below *threads in JIT* means threads are in the JIT but not running, i.e. they are blocked.

| Threads | default calls/s | speed-up vs 1 | threads in JIT | cores busy | JIT ms/method | off calls/s | speed-up vs 1 | JIT ms/method |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 869.1 | 1.00x | 0.9 | 1.0 | 0.54 | 819.1 | 1.00x | 0.57 |
| 2 | 1,143.6 | 1.32x | 1.9 | 1.9 | 0.83 | 1,976.0 | 2.41x | 0.47 |
| 4 | 2,053.1 | 2.36x | 3.8 | 3.8 | 0.92 | 2,350.5 | 2.87x | 0.80 |
| 8 | 2,724.6 | 3.13x | 7.7 | 7.1 | 1.41 | 3,599.4 | 4.39x | 1.04 |
| 16 | 2,694.4 | 3.10x | 15.5 | 9.5 | 2.88 | 4,771.3 | 5.83x | 1.57 |
| 32 | 1,802.1 | 2.07x | 31.7 | 8.6 | 8.79 | 5,590.9 | 6.83x | 2.68 |
| 64 | 1,153.0 | 1.33x | 63.9 | 11.6 | 27.45 | 5,269.0 | 6.43x | 5.63 |

## 2. Throughput under concurrency

"Preload" retains that many calls' delegates first, so the tracking lists are long, as in an app that has been running a while.

| Workload | Preload | Knob | calls/s | p50 ms | p99 ms | JIT ms/method | threads in JIT | cores busy | Monitor cont./s |
|---|---:|:-:|---:|---:|---:|---:|---:|---:|---:|
| compile | 0 | 1 | 1,384.1 | 39.25 | 144.90 | 22.97 | 63.9 | 11.6 | 0 |
| compile | 0 | 0 | 5,561.9 | 3.98 | 103.02 | 5.36 | 59.6 | 11.8 | 0 |
| compile | 20000 | 1 | 259.0 | 241.79 | 470.95 | 123.07 | 63.9 | 1.8 | 0 |
| compile | 20000 | 0 | 2,841.0 | 11.72 | 132.31 | 1.23 | 6.7 | 6.3 | 0 |
| queryable | 0 | 1 | 1,021.0 | 57.49 | 161.64 | 15.48 | 63.6 | 11.5 | 0 |
| queryable | 0 | 0 | 2,132.8 | 11.24 | 203.61 | 6.63 | 57.2 | 9.5 | 0 |
| queryable | 20000 | 1 | 177.0 | 355.78 | 602.84 | 89.92 | 63.9 | 2.1 | 0 |
| queryable | 20000 | 0 | 1,333.6 | 27.60 | 269.00 | 3.86 | 17.9 | 6.2 | 0 |

### Speed-up from turning inline tracking off

| Workload | Preload | calls/s (on -> off) | Speed-up | p99 (on -> off) |
|---|---:|---:|---:|---:|
| compile | 0 | 1,384.1 -> 5,561.9 | **4.02x** | 144.9 -> 103.0 ms |
| compile | 20000 | 259.0 -> 2,841.0 | **10.97x** | 470.9 -> 132.3 ms |
| queryable | 0 | 1,021.0 -> 2,132.8 | **2.09x** | 161.6 -> 203.6 ms |
| queryable | 20000 | 177.0 -> 1,333.6 | **7.53x** | 602.8 -> 269.0 ms |

## 3. Single thread: cost per call vs. live dynamic methods (high-water mark)

No contention here. `retain` keeps every delegate alive; `drop` forces a GC between buckets. `post` = cost after releasing everything.

| Scenario | Knob | first ms/call | last ms/call | growth | slope us/1k calls | post ms/call |
|---|:-:|---:|---:|---:|---:|---:|
| retain | 1 | 0.9507 | 7.7805 | 8.18x | 130.06 | 7.3829 |
| drop | 1 | 0.9337 | 0.8344 | 0.89x | -11.30 | - |
| retain | 0 | 0.8249 | 0.7657 | 0.93x | 5.80 | 0.7826 |
| drop | 0 | 0.8240 | 1.1950 | 1.45x | 10.23 | - |

## How to read this

- **Convoy signature (knob=1):** many threads inside the JIT, JIT ms/method far above the single-thread cost, idle cores, and near-zero managed Monitor contention (the lock is native).
- **Knob=0** removes `JITInlineTrackingMap` and its lock; if throughput recovers, the lock is the cause.
- **HWM:** with knob=1 cost per call rises with retained dynamic methods and stays high after release; with knob=0 (or `drop`) it stays flat.

Raw logs: `windows-full/` next to this report
