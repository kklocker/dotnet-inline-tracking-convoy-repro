# Parallel JIT compilation of dynamic methods does not scale

Reproduction and measurements for [dotnet/runtime#107197](https://github.com/dotnet/runtime/issues/107197),
*"Significant lock contention with parallel JIT compilation via expression trees"*.

## The issue

A .NET process that compiles many expression trees (`Expression.Compile()`) on many threads at once gets
**slower, not faster, as threads are added**. In the original report, a test suite that compiled tens of thousands
of dynamic methods per thread made no progress at 24-way parallelism, and profiles showed nearly all CPU time in the
JIT's `CEEInfo::reportInliningDecision`, blocked on a critical section.

Mechanism under investigation: by default (`DOTNET_ProfApi_RejitOnAttach=1`) the runtime records every inlining
decision the JIT makes, so a profiler could later re-JIT affected methods. The record is one process-wide map
(`JITInlineTrackingMap`) guarded by one lock, and its per-method lists are scanned linearly before each insert.
Two consequences are expected:

1. **Contention:** threads that compile at the same time queue on the lock instead of running in parallel.
2. **Growth:** the more dynamic methods have been alive in the process, the longer each insert takes, and the lists
   do not shrink when methods are freed.

Setting `DOTNET_ProfApi_RejitOnAttach=0` disables the map and its lock. This repo uses that as a control to test
whether inline tracking is responsible for the slowdown. It is not proposed as a fix.

Terms used below: **default** is the runtime as shipped (inline tracking on). **Tracking off** is the same
runtime with `DOTNET_ProfApi_RejitOnAttach=0`.

## Result at a glance

![Throughput of parallel expression-tree compilation against thread count, default runtime and tracking off](docs/scaling.png)

With the default runtime, throughput stops improving well before the thread count reaches the 16 cores, then falls.
With inline tracking off it keeps rising to 16 to 32 threads on Windows and stays high.

| At 64 threads, 20,000 compiled delegates already alive | Default | Tracking off | Tracking off is |
|---|---:|---:|---:|
| Windows, expression-tree compile | 259 per s | 2,841 per s | **11x faster** |
| Linux, expression-tree compile | 275 per s | 2,118 per s | **7.7x faster** |

Details, other workloads and caveats are below.

## How the repro works

A small console app (`src/InlineTrackingConvoy`) runs the same work under different conditions and reports the
throughput.

### Workloads

One **call** is what an application does per request. Two kinds of call are measured:

- **Expression-tree compile** (`compile` in the logs): build an `Expression<Func<Order, OrderDto>>`, an order-to-DTO
  mapping with flattened members and a nested collection, which is the shape object mappers generate. Compile it
  with `Expression.Compile()` and invoke it once. The JIT inlines the many small property getters, setters and
  constructors in that tree, which is exactly what inline tracking records. This is what the original report does.
- **LINQ query over a list** (`queryable` in the logs): `list.AsQueryable().Where(..).Select(..).ToList()` per call.
  The runtime compiles the query's expression tree internally. It shows the effect is not specific to calling
  `Compile()` yourself.

### Experiments

Four experiments, each answering one question:

| Experiment | Question | What is varied |
|---|---|---|
| A. Thread scaling | Does throughput rise with threads up to the core count, and stay flat beyond it? | 1 to 64 threads, default runtime |
| B. Control: inline tracking off | Is inline tracking responsible for what A shows? | same runs with `DOTNET_ProfApi_RejitOnAttach=0` |
| C. Long-running process | Is it worse when many dynamic methods are already alive? | 20,000 compiled delegates retained before measuring |
| D. Single thread | Does cost per call grow with live dynamic methods without any contention? | retain up to 50,000 delegates, one thread |

The only difference between default and control runs is that one environment variable, on the same binary,
machine and process settings.

## Results

Machine: AMD Ryzen AI 7 350, 16 logical CPUs, Server GC. Windows 11 with .NET 10.0.15, and Ubuntu 26.04 (WSL2) with
.NET 10.0.16. Every figure is the median of 3 runs of 20 s after a 5 s warm-up.
**Throughput** means calls completed per second (higher is better).

### A. Throughput of parallel expression-tree compilation, by thread count (default runtime)

| Threads | Windows calls/s | vs 1 thread | Linux calls/s | vs 1 thread |
|---:|---:|---:|---:|---:|
| 1 | 869 | 1.0x | 801 | 1.0x |
| 4 | 2,053 | 2.4x | 1,065 | 1.3x |
| 8 | 2,725 | 3.1x | 985 | 1.2x |
| 16 (= number of cores) | 2,694 | 3.1x | 1,328 | 1.7x |
| 32 | 1,802 | 2.1x | 1,069 | 1.3x |
| 64 | **1,153** | **1.3x** | **695** | **0.9x** |

Expected: throughput rises to the core count and then stays flat. Observed: it stops improving at 8 to 16 threads on Windows
(already at 2 on Linux) and then falls. At 64 threads it is 2.3x (Windows) and 1.9x (Linux) lower than at 16, and only
1.3x (Windows) or 0.9x (Linux) that of a single thread. Time inside the JIT per compiled method rises from about 0.5 ms to 27 ms (Windows) and 44 ms (Linux).

### B. Same runs with inline tracking turned off (control), 64 threads

| Workload (calls per second) | Windows default | Windows tracking off | gain | Linux default | Linux tracking off | gain |
|---|---:|---:|---:|---:|---:|---:|
| Expression-tree compile | 1,384 | 5,562 | **4.0x** | 681 | 1,589 | **2.3x** |
| LINQ query over a list | 1,021 | 2,133 | 2.1x | 486 | 1,306 | 2.7x |

With only inline tracking disabled, the same code is 2.1x to 4.0x faster, so inline tracking accounts for much of
the loss in A.

### C. Long-running process: 20,000 delegates already alive, 64 threads

| Workload (calls per second) | Windows default | Windows tracking off | gain | Linux default | Linux tracking off | gain |
|---|---:|---:|---:|---:|---:|---:|
| Expression-tree compile | 259 | 2,841 | **11.0x** | 275 | 2,118 | **7.7x** |
| LINQ query over a list | 177 | 1,334 | **7.5x** | 279 | 1,313 | **4.7x** |

The gap is much larger once the process already holds many dynamic methods. On Windows, median latency of one call
is 242 ms with tracking on and 12 ms with it off, and only about 2 of 16 cores are busy while 64 threads are inside the
JIT (Linux: about 3).

### D. One thread, cost per call as dynamic methods accumulate (Windows)

| 50,000 delegates retained | first 1,000 calls | last 1,000 calls | after releasing all of them |
|---|---:|---:|---:|
| tracking on (default) | 0.95 ms/call | **7.78 ms/call (8.2x)** | **7.38 ms/call** |
| tracking off | 0.82 ms/call | 0.77 ms/call | 0.78 ms/call |
| tracking on, delegates freed between batches | 0.93 ms/call | 0.83 ms/call | - |

With a single thread there is no contention, yet cost per call grows with the number of dynamic methods that have
been alive and does not recover when they are freed. This growth did **not** appear on Linux (4.9 ms/call from the
start, no further growth).

## Conclusion

**The issue is real and reproduces on both Windows and Linux.** Compiling expression trees from many threads at once
does not get faster with more threads. Past about the core count it gets slower, and the more compiled code the
process already holds, the worse it is.

**Inline tracking is a major cause.** Turning off only that one feature, on the same binary and machine, makes the
same work 2x to 4x faster at 64 threads in a fresh process, and 5x to 11x faster in a process that already holds
20,000 compiled delegates. In that case a single call takes 242 ms instead of 12 ms on Windows.

**On Windows, even one thread gets slower over time.** Cost per call rose 8x as dynamic methods accumulated and did
not recover when they were freed. This did not appear on Linux.

In practice, a service that compiles expression trees per request (object mappers, LINQ providers) and runs on many
cores can lose most of its throughput to the JIT, and this gets worse the longer it runs.

### Not proven (limits of the evidence)

- **Why** inline tracking is slow is not proven. The results show that disabling it restores throughput, not whether
  threads are blocked on the lock or burning CPU scanning the list. In a fresh process, busy cores are about the same
  with tracking on and off; in experiment C most cores are idle, which does look like blocking. Native lock-wait
  stacks were not captured.
- It is not the only limit: with tracking off, 64 threads still reach only 2.8x (Linux) to 6.4x (Windows) of one thread.
- One machine, .NET 10 (the original report used .NET 8), and Linux ran under WSL2.

The predictions behind these conclusions, with their pass and fail thresholds set before the runs, are in
[docs/HYPOTHESES.md](docs/HYPOTHESES.md). Full tables and raw logs: [results/windows-full](results/windows-full/REPORT.md)
and [results/linux-wsl-full](results/linux-wsl-full/REPORT.md).

## Run it yourself

```powershell
./scripts/run-ab.ps1 -Quick   # about 6 min smoke run
./scripts/run-ab.ps1          # full run, about 40 min; writes results/<timestamp>/REPORT.md
./scripts/run-in-wsl.ps1      # the same natively on Linux under WSL2
```

Needs the .NET SDK pinned in `global.json`. A container route (`Dockerfile`, `scripts/run-in-container.ps1`) exists
but is untested. Single scenarios: `dotnet run -c Release --project src/InlineTrackingConvoy -- --help`.
