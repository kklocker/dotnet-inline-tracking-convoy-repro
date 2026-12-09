# Parallel JIT compilation serializes on inline tracking

Repro and measurements for [dotnet/runtime#107197](https://github.com/dotnet/runtime/issues/107197),
*"Significant lock contention with parallel JIT compilation via expression trees"*.

## The problem

The reporter parallelised a test suite that compiles tens of thousands of expression trees (`Expression.Compile()`)
per thread. Throughput collapsed: profiles showed almost all CPU time inside
`CEEInfo::reportInliningDecision`, blocked on a critical section. They wrote *"I tried making a simple repro but
couldn't."* This repository is that repro.

Claim under test: with the runtime default (`DOTNET_ProfApi_RejitOnAttach=1`) the JIT records every inlining
decision for dynamic methods in one process-wide map guarded by one lock, so threads that compile concurrently
queue on it instead of running in parallel, and the cost grows as more dynamic methods stay alive.

## Result

**Reproduced on Windows and on Linux. Same binary, same machine, the only difference is the runtime switch that
turns inline tracking off.** Full runs: 3 repeats per point, 20 s measured window, median reported.
AMD Ryzen AI 7 350, 16 logical CPUs, Server GC, 64 worker threads for the oversubscribed rows.
Windows 11 / .NET 10.0.15, and Ubuntu 26.04 (WSL2) / .NET 10.0.16.

### 1. Adding threads does not add throughput (calls/s, default runtime)

Each call builds an expression tree, compiles it and runs it once.

| Threads | Windows | speed-up vs 1 thread | Linux | speed-up vs 1 thread |
|---:|---:|---:|---:|---:|
| 1 | 869 | 1.0x | 801 | 1.0x |
| 4 | 2,053 | 2.4x | 1,065 | 1.3x |
| 8 | 2,725 | 3.1x | 985 | 1.2x |
| 16 (= cores) | 2,694 | 3.1x | 1,328 | 1.7x |
| 32 | 1,802 | 2.1x | 1,069 | 1.3x |
| 64 | **1,153** | **1.3x** | **695** | **0.9x** |

Four times as many threads as cores is **2.3x (Windows) and 1.9x (Linux) slower than 16 threads**.
Time spent in the JIT per compiled method rises from 0.5 ms to 27 ms (Windows) and 44 ms (Linux).

### 2. Turning inline tracking off recovers it (calls/s at 64 threads)

| Scenario | Windows default | Windows off | gain | Linux default | Linux off | gain |
|---|---:|---:|---:|---:|---:|---:|
| compile, fresh process | 1,384 | 5,562 | **4.0x** | 681 | 1,589 | **2.3x** |
| compile, 20,000 delegates already alive | 259 | 2,841 | **11.0x** | 275 | 2,118 | **7.7x** |
| queryable, fresh process | 1,021 | 2,133 | 2.1x | 486 | 1,306 | 2.7x |
| queryable, 20,000 delegates already alive | 177 | 1,334 | **7.5x** | 279 | 1,313 | **4.7x** |

In the "already alive" rows (a long-running app) the p50 latency of one call is 242 ms with tracking on and
12 ms with it off (Windows, compile), and only 2 (Windows) or 3 (Linux) of 16 cores are busy while 64 threads sit inside the JIT.

### 3. Single thread: cost per call grows with live dynamic methods (Windows only)

| Windows, 1 thread, 50,000 delegates retained | first 1,000 calls | last 1,000 calls | after releasing everything |
|---|---:|---:|---:|
| inline tracking on (default) | 0.95 ms/call | **7.78 ms/call (8.2x)** | **7.38 ms/call** |
| inline tracking off | 0.82 ms/call | 0.77 ms/call | 0.78 ms/call |
| tracking on, but delegates dropped and collected between buckets | 0.93 ms/call | 0.83 ms/call | - |

Cost rises with the number of dynamic methods that have been alive at once, and does not come back after they are
released. This did **not** reproduce on Linux (4.9 ms/call from the first bucket, no further growth), so that part
of the explanation is Windows-only in these measurements.

### Verdict on the pre-registered predictions

Thresholds were fixed in [docs/HYPOTHESES.md](docs/HYPOTHESES.md) before any run. Full per-run tables are in
[results/windows-full/REPORT.md](results/windows-full/REPORT.md) and
[results/linux-wsl-full/REPORT.md](results/linux-wsl-full/REPORT.md).

| | Prediction | Windows | Linux |
|---|---|:-:|:-:|
| P1 | Throughput at 64 threads is at most 0.8x its peak | supported (0.42) | supported (0.48) |
| P3 | Tracking off is at least 1.5x faster at 64 threads | supported (4.6x) | supported (2.6x) |
| P5 | The wait is not a managed lock (0 Monitor contentions) | supported | supported |
| P2 | Tracking off does not collapse under oversubscription | supported | supported |
| P6-P8 | Single-thread cost grows with live methods, stays after release, bounded by recycling | supported | inconclusive / refuted |
| P4 | Busy cores with tracking on are below tracking off (fresh process) | **refuted** | **refuted** |
| robustness | Effect holds with workstation GC and with TieredPGO off | supported | 1.4x for workstation GC: below the 1.5x bar |

## Conclusion

1. The slowdown in the issue reproduces with a simple, application-independent workload: concurrent compilation of
   expression trees stops scaling at the core count and then gets slower with more threads, on both operating
   systems.
2. Inline tracking is responsible for a large part of it: with the same code and binary and only inline tracking
   disabled, throughput is 2.3x to 11x higher at 64 threads. The effect is largest in a process that already holds
   many live dynamic methods, which matches the reporter's "20k+ dynamic methods, times 24".
3. It is not a managed lock (zero `Monitor` contentions), consistent with a native critical section.
4. **Not established:** that the time is spent *waiting* on the lock. With a fresh process, busy cores are about
   the same with tracking on and off (P4 refuted), so the cost there looks like CPU work (for example the list scan)
   as much as blocking. In the long-running-process rows, cores are mostly idle (2 of 16), which does look like
   blocking. Native lock-wait stacks would settle it and are not captured here.
5. The "list never shrinks" part is demonstrated on Windows only.
6. Tracking off still scales only 2.8x (Linux) to 6.4x (Windows) at 64 threads, so inline tracking is not the only
   limit on parallel JIT.

## What it tests, and why this is the right test

- **Workload (`compile`).** One call = build an `Expression<Func<Order, OrderDto>>` with flattening and a nested
  collection (the shape object mappers generate), call `.Compile()`, invoke once. That is what the reporter's tests
  do. Every property getter, setter and constructor in it is a small method the JIT inlines into the compiled
  lambda; each successful inline is one inline-tracking entry, so this is the code path in the issue. A second workload
  (`queryable`: `AsQueryable().Where().Select()` per call) checks that it is not specific to `Compile()`.
- **Why threads 1 to 64.** The reporter went from 3-way to 24-way parallelism and saw no progress. A healthy
  system gets faster up to the core count and stays flat beyond it. Falling throughput past the core count is the
  symptom.
- **Why the A/B switch.** `DOTNET_ProfApi_RejitOnAttach=0` removes the inline-tracking map and its lock and changes
  nothing else, so the same binary with and without it isolates the feature from everything else in the process
  (JIT, GC, OS scheduling). It is a diagnostic, not a recommended fix.
- **Why the preload.** The map's lists grow with live dynamic methods, and a long-running app has many. Preload
  makes the process look like that from the start.
- **Why a single-thread test.** No contention there, so any growth in cost per call is the data structure, not the
  lock.
- **Why the counters.** JIT time per method, threads inside the JIT, busy cores and managed `Monitor` contentions
  tell a lock convoy (many threads in the JIT, cores idle, no managed contention) apart from plain CPU saturation.
- **Controls.** Server and workstation GC, TieredPGO on and off, three repeats with the median reported, and the
  runtime build recorded in every report.

Limits: one machine (16 logical CPUs); the Linux numbers come from WSL2, a VM, and from a different .NET patch
build than the Windows ones; the reporter used .NET 8 and this ran on .NET 10; no native stacks were captured.
Results will vary by hardware.

## Reproduce it

```powershell
./scripts/run-ab.ps1 -Quick   # about 6 min smoke run
./scripts/run-ab.ps1          # full run, about 40 min; writes results/<timestamp>/REPORT.md
./scripts/run-in-wsl.ps1      # the same natively on Linux under WSL2
```

Needs the .NET SDK pinned in `global.json`. A container route (`Dockerfile`, `scripts/run-in-container.ps1`)
exists but is untested. Single scenarios: `dotnet run -c Release --project src/InlineTrackingConvoy -- --help`.
