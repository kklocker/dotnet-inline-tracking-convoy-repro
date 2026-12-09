# JIT inline-tracking lock: A/B results (dotnet/runtime#107197)

Same binary, only `DOTNET_ProfApi_RejitOnAttach` differs. **1** = runtime default (inline tracking on), **0** = off.

- Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs, 64 worker threads
- runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80)
- Mode: full; throughput = median of 3 run(s), 20 s window after 5 s warm-up

## Verdict

**Reproduced.** The stock runtime stops scaling past the core count and gets slower with more threads (P1), and turning inline tracking off removes a large part of that (P3).

**The mechanism is only partly confirmed:** P4, P7 refuted. The slowdown is real and tied to inline tracking, but the explanation in docs/HYPOTHESES.md is incomplete.

Refuted predictions: P4, P7. A refuted prediction means that part of the explanation is wrong or incomplete, not that the harness failed.

| ID | Prediction | Rule (fixed in advance) | Measured | Verdict |
|---|---|---|---:|:-:|
| P1 | Stock runtime does not scale past the core count: calls/s at 64 threads / peak at <= 16 threads | supported <= 0.80, refuted > 0.95 | 0.475 | **SUPPORTED** |
| P2 | With tracking off, oversubscription does not collapse: calls/s at 64 / at 16 threads | supported >= 0.80, refuted < 0.50 | 0.931 | **SUPPORTED** |
| P3 | Effect size: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 2.555 | **SUPPORTED** |
| P4 | Threads wait instead of running: busy cores default / off at 64 threads | supported <= 0.80, refuted > 0.95 | 1.099 | **REFUTED** |
| P5 | The wait is not a managed lock: Monitor contentions per call at 64 threads (default) | supported <= 0.01, refuted > 0.10 | 0.000 | **SUPPORTED** |
| P6 | Single thread, retained: cost-per-call slope with tracking on / off (off floored at 1 us per 1k calls) | supported >= 2.0, refuted < 1.2 | 1.333 | **INCONCLUSIVE** |
| P7 | Lists do not shrink: ms/call after releasing everything / first bucket (tracking on) | supported >= 1.3, refuted < 1.1 | 0.910 | **REFUTED** |
| P8 | Recycling bounds growth: slope when dropping / slope when retaining (tracking on) | supported <= 0.50, refuted > 0.90 | 0.535 | **INCONCLUSIVE** |
| R-workstation-gc | P3 holds under workstation-gc: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 1.433 | **INCONCLUSIVE** |
| R-tieredpgo-off | P3 holds under tieredpgo-off: off / default calls/s at 64 threads | supported >= 1.5, refuted < 1.1 | 2.328 | **SUPPORTED** |

Limits of what this shows: `DOTNET_ProfApi_RejitOnAttach=0` removes the whole inline-tracking map, so P3 shows the map is the cause, not whether the cost is lock waiting (P4, P5 are indirect) or the linear list scan (P6-P8). Native lock-wait stacks were not captured. See docs/HYPOTHESES.md.

## 1. Headline: does the stock runtime scale with threads?

Workload: compile + invoke a projection per call, no preload. **default** = nothing set (stock runtime). **off** = `DOTNET_ProfApi_RejitOnAttach=0`, shown only as a reference for what the same code can do.
Speed-up = calls/s relative to 1 thread. Ideal scaling is min(threads, 16). *Cores busy* well below *threads in JIT* means threads are in the JIT but not running, i.e. they are blocked.

| Threads | default calls/s | speed-up vs 1 | threads in JIT | cores busy | JIT ms/method | off calls/s | speed-up vs 1 | JIT ms/method |
|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| 1 | 801.3 | 1.00x | 0.9 | 1.0 | 0.57 | 638.3 | 1.00x | 0.71 |
| 2 | 1,464.0 | 1.83x | 1.9 | 1.9 | 0.63 | 815.2 | 1.28x | 1.11 |
| 4 | 1,064.8 | 1.33x | 3.7 | 3.5 | 1.73 | 1,331.7 | 2.09x | 1.36 |
| 8 | 985.4 | 1.23x | 7.6 | 5.8 | 3.81 | 2,091.0 | 3.28x | 1.76 |
| 16 | 1,327.9 | 1.66x | 15.4 | 9.7 | 5.79 | 1,908.0 | 2.99x | 3.80 |
| 32 | 1,069.2 | 1.33x | 31.3 | 10.7 | 14.59 | 1,804.8 | 2.83x | 7.31 |
| 64 | 695.1 | 0.87x | 61.7 | 11.2 | 43.62 | 1,776.1 | 2.78x | 14.10 |

## 2. Throughput under concurrency

"Preload" retains that many calls' delegates first, so the tracking lists are long, as in an app that has been running a while.

| Workload | Preload | Knob | calls/s | p50 ms | p99 ms | JIT ms/method | threads in JIT | cores busy | Monitor cont./s |
|---|---:|:-:|---:|---:|---:|---:|---:|---:|---:|
| compile | 0 | 1 | 680.5 | 86.56 | 259.99 | 44.62 | 61.9 | 11.0 | 0 |
| compile | 0 | 0 | 1,589.4 | 31.67 | 184.03 | 16.01 | 50.5 | 9.6 | 0 |
| compile | 20000 | 1 | 275.1 | 227.19 | 404.66 | 115.52 | 63.5 | 3.3 | 0 |
| compile | 20000 | 0 | 2,117.8 | 23.66 | 116.15 | 8.51 | 39.2 | 10.2 | 0 |
| queryable | 0 | 1 | 486.4 | 126.10 | 251.55 | 31.66 | 63.3 | 9.9 | 0 |
| queryable | 0 | 0 | 1,306.4 | 43.65 | 140.13 | 10.46 | 54.1 | 10.5 | 0 |
| queryable | 20000 | 1 | 279.0 | 225.70 | 347.24 | 57.00 | 63.8 | 3.5 | 0 |
| queryable | 20000 | 0 | 1,313.0 | 43.62 | 143.08 | 7.74 | 38.7 | 9.5 | 0 |

### Speed-up from turning inline tracking off

| Workload | Preload | calls/s (on -> off) | Speed-up | p99 (on -> off) |
|---|---:|---:|---:|---:|
| compile | 0 | 680.5 -> 1,589.4 | **2.34x** | 260.0 -> 184.0 ms |
| compile | 20000 | 275.1 -> 2,117.8 | **7.70x** | 404.7 -> 116.2 ms |
| queryable | 0 | 486.4 -> 1,306.4 | **2.69x** | 251.6 -> 140.1 ms |
| queryable | 20000 | 279.0 -> 1,313.0 | **4.71x** | 347.2 -> 143.1 ms |

## 3. Single thread: cost per call vs. live dynamic methods (high-water mark)

No contention here. `retain` keeps every delegate alive; `drop` forces a GC between buckets. `post` = cost after releasing everything.

| Scenario | Knob | first ms/call | last ms/call | growth | slope us/1k calls | post ms/call |
|---|:-:|---:|---:|---:|---:|---:|
| retain | 1 | 4.9258 | 4.4488 | 0.90x | 8.13 | 4.4870 |
| drop | 1 | 1.1889 | 1.7582 | 1.48x | 4.35 | - |
| retain | 0 | 1.3711 | 1.5015 | 1.10x | 6.10 | 1.2625 |
| drop | 0 | 1.4182 | 1.1858 | 0.84x | 1.97 | - |

## How to read this

- **Convoy signature (knob=1):** many threads inside the JIT, JIT ms/method far above the single-thread cost, idle cores, and near-zero managed Monitor contention (the lock is native).
- **Knob=0** removes `JITInlineTrackingMap` and its lock; if throughput recovers, the lock is the cause.
- **HWM:** with knob=1 cost per call rises with retained dynamic methods and stays high after release; with knob=0 (or `drop`) it stays flat.

Raw logs: `20261209-114317/` next to this report
