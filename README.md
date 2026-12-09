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

## Why is it slow? (mechanism tests)

Reading the runtime source (release/10.0): when tracking is on, every successful inline calls
`JITInlineTrackingMap::AddInlining`, which takes one process-wide lock and then scans every inliner already recorded
for that inlinee before appending. Records are never removed. So the prediction is that cost grows with the number of
recorded inlinings and that threads queue on the lock.

To test it, the `inlinees` workload compiles a lambda that calls `k` tiny inlineable methods (`k=0` records nothing).
"Net slope" is how much slower each call gets per 1,000 live delegates, tracking on minus tracking off. Thresholds
were fixed beforehand in [docs/HYPOTHESES.md](docs/HYPOTHESES.md). Speed-up is calls/s at 16 threads divided by calls/s at 1
thread, with 10,000 delegates already alive.

| Prediction | Windows | Linux (WSL2) |
|---|---|---|
| Cost grows with `k` (net slope k=64 / k=16 >= 2.5) | 2.48, inconclusive | 5.11, **supported** |
| No growth without records (slope k=0 / k=16 <= 0.15) | 0.00, **supported** | 0.07, **supported** |
| With tracking on, k=16 does not scale (speed-up <= 2.0) | 1.55, **supported** | 0.68, **supported** |
| With tracking on and W^X off, k=16 still does not scale | 0.95, **supported** | 0.49, **supported** |
| `k=0`, tracking on, scales (>= 6.0) | 0.66, refuted | 0.25, refuted |
| `k=16`, tracking off, scales (>= 6.0) | 2.88, refuted | 0.70, refuted |
| `k=16`, tracking off, W^X off, scales (>= 6.0) | 4.03, inconclusive | 1.31, refuted |

On Windows, one thread at 20,000 live delegates, `k=16`: 0.12 ms per call at first, 0.74 ms later with tracking on;
nearly flat with tracking off. At 10,000 live delegates and 16 threads, `k=16` runs at 1,429 calls/s with tracking on
and 16,514 with it off.

**What this shows:** the cost of inline tracking is proportional to how many inlinings are recorded, and the records
serialize threads even with W^X off.

### Where is the remaining limit? (tracking off, W^X off)

Even with tracking and W^X off, compiling does not scale. To locate the limit, each row below adds one thing to the
previous one, and the harness times the stages of a call. Speed-up is calls/s at 16 threads divided by calls/s at 1.

| Row | What one call does | Speed-up, Windows | Speed-up, Linux |
|---|---|---:|---:|
| `compute` | arithmetic only, no allocation, no JIT | 12.6x | 5.7x |
| `build` | build the expression tree, do not compile | 4.7x | 2.2x |
| `compile k=0` | build and compile, no inlinings recorded | 1.3x | 0.6x |
| `compile k=16` | build and compile, 16 inlinings | 3.2x | 1.9x |
| `compile k=0`, workstation GC | as above | 2.8x | 0.5x |
| `compile k=0`, Server GC, DATAS off | as above | 0.3x | 1.0x |

Time spent in `Compile()` per call rises 12x (Windows) and 28x (Linux) from 1 to 16 threads for `k=0`, while building the
tree rises 4x to 11x. GC settings do not rescue it (G1 refuted on both). So the remaining serial time is inside
`Compile()` (IL generation, dynamic-method creation, delegate creation and the JIT it triggers), and not in the GC.

Two further splits narrowed it (same setup, `k=0`, 16 threads vs 1; "step" = mean time of that part of one call):

| Case | Speed-up, Windows | Speed-up, Linux | Slowest step, Windows | Slowest step, Linux |
|---|---:|---:|---|---|
| `Expression.Compile` | 2.1x | 0.8x | `Compile()`, 7.5x slower | `Compile()`, 22x slower |
| Raw `DynamicMethod` (no expression library) | 1.4x | 0.4x | first call (JIT), 11.5x | `CreateDelegate`, 193x |
| Ordinary method via `AssemblyBuilder` | 1.6x | 1.1x | defining the assembly, 12x; JIT step 1.0x | JIT step, 95x |

So the expression library is not the cause: the limit is in the runtime's dynamic-method path. On Windows, ordinary
methods JIT without slowing down, so there it is specific to dynamic methods. On Linux (under WSL2) the JIT step
slows for ordinary methods too, so the cause there is wider. I did not identify the individual lock.

**What it does not show:** which lock or resource inside the runtime is responsible.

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

- Whether threads mainly wait on the lock or burn CPU scanning the list is not separated; native lock-wait stacks
  were not captured. The knob also toggles other rejit behaviour, so the control is not perfectly surgical.
- It is not the only limit: with tracking off, 64 threads still reach only 2.8x (Linux) to 6.4x (Windows) of one
  thread, and the second limiter lies in the runtime's dynamic-method path but is not pinned to a specific lock (see "Why is it slow?").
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

Mechanism runs (`scripts/run-why.ps1 -Section <name>`, add `-Quick` for a smoke run; on Linux wrap with
`scripts/run-in-wsl.ps1 -ScriptName run-why.ps1 -ScriptArgs '-Section <name>'`). Each writes a report and raw logs:

| Section | Question | Windows report | Linux report |
|---|---|---|---|
| `mechanism` (default) | Does cost track the number of inlining records? | [WHY.md](results/why-windows-full/WHY.md) | [WHY.md](results/why-linux-wsl-full/WHY.md) |
| `wx` | Is W^X the other limiter? | [WX.md](results/why-windows-full/WX.md) | [WX.md](results/why-linux-wsl-full/WX.md) |
| `limiter` | Where is the remaining limit? | [LIMITER.md](results/why-windows-full/LIMITER.md) | [LIMITER.md](results/why-linux-wsl-full/LIMITER.md) |
| `dynmethod` | Is it the expression library? | [DYNMETHOD.md](results/why-windows-full/DYNMETHOD.md) | [DYNMETHOD.md](results/why-linux-wsl-full/DYNMETHOD.md) |
| `asmbuilder` | Is it specific to dynamic methods? | [ASMBUILDER.md](results/why-windows-full/ASMBUILDER.md) | [ASMBUILDER.md](results/why-linux-wsl-full/ASMBUILDER.md) |
