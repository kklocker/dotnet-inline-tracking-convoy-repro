# Hypotheses, predictions and refutation criteria

Issue: [dotnet/runtime#107197](https://github.com/dotnet/runtime/issues/107197). The thresholds below are fixed in
`scripts/run-ab.ps1` before any result is read. `REPORT.md` evaluates each one as SUPPORTED, REFUTED or INCONCLUSIVE.

## Hypothesis

With the default `DOTNET_ProfApi_RejitOnAttach=1`, every successful JIT inline records an entry in
`JITInlineTrackingMap` under one process-wide lock. Concurrent compilation of dynamic methods therefore serializes
(H1), and the per-inlinee lists, scanned linearly before each insert, grow with the high-water mark of live dynamic
methods and never shrink (H2).

## Which predictions decide what

- **Phenomenon (P1, P3):** the stock runtime does not scale with threads, and turning inline tracking off helps. If
  both hold, the repro is a success.
- **Mechanism (P2, P4-P8):** why. A refuted mechanism prediction does not undo the phenomenon; it means the
  explanation is incomplete. Full-run observations (Windows 11, and Ubuntu 26.04 under WSL2): P4 (fewer busy cores
    with tracking on, fresh process) was refuted on both; P6-P8 (single-thread list growth) held on Windows and not on
    Linux; tracking off still scaled only 2.8x to 6.4x at 64 threads, so another bottleneck exists besides inline
    tracking. See the README for the results.

## H1: serialization under concurrency

| ID | If H1 is true | Refuted if |
|---|---|---|
| P1 | calls/s at 4x CPUs is at most 0.80 of the peak at <= CPUs threads | ratio > 0.95 (more threads still help or are neutral) |
| P2 | with tracking off, calls/s at 4x CPUs is at least 0.80 of that at CPUs threads | ratio < 0.50 (oversubscription collapses without the lock too, so the cause lies elsewhere) |
| P3 | off / default calls/s at 4x CPUs is at least 1.5 | ratio < 1.1 (no effect) |
| P4 | busy cores (default) / busy cores (off) at 4x CPUs is at most 0.80 | ratio > 0.95 (threads are running, not waiting) |
| P5 | managed Monitor contentions per call is at most 0.01 | > 0.10 (the wait is a managed lock, not the native one) |

## H2: list growth that does not shrink (single thread, no contention)

| ID | If H2 is true | Refuted if |
|---|---|---|
| P6 | cost-per-call slope with tracking on is at least 2x the slope with it off | ratio < 1.2 |
| P7 | cost after releasing everything is at least 1.3x the first bucket | ratio < 1.1 (the lists do shrink or never mattered) |
| P8 | slope when dropping (freed methods recycled) is at most 0.50 of the slope when retaining | ratio > 0.90 (growth is not tied to live methods) |

## Robustness

R-workstation-gc and R-tieredpgo-off repeat P3 with `DOTNET_gcServer=0` and `DOTNET_TieredPGO=0`. Refuted if the
off/default ratio drops below 1.1, meaning the effect depends on those settings.

## H3: the mechanism (pre-registered before `scripts/run-why.ps1` was written or run)

**What the runtime source says** (`release/10.0`, `src/coreclr/vm/inlinetracking.cpp`, `ceeload.cpp`, `rejit.inl`):
`DOTNET_ProfApi_RejitOnAttach` decides whether each module gets a `JITInlineTrackingMap`. Every successful inline
calls `AddInlining(inliner, inlinee)`, which takes the process-wide `s_mapCrst`, then `InliningExistsDontTakeLock`
walks *every inliner already recorded for that inlinee*, and appends if absent. The map never removes entries. (The
"last 10 inliners" filter in the same file belongs to the separate ReadyToRun map, not this one.)

**H3.** Cost per compiled method is about `k x L x c`, where `k` is the number of distinct inlinees inlined into it,
`L` the current length of those inlinees' inliner lists, and `c` a small per-entry cost; all of it runs inside one
global lock. So (a) cost grows with the number of inlining records per method, and (b) it serializes threads.

**Competing hypothesis H4**, from the maintainer's reply on the issue: the JIT's own compile cost is the bottleneck
and inline tracking is incidental. Stubbing out `reportInliningDecision` did not help on the reporter's repro.

To separate them the workload `inlinees` compiles an expression tree that calls `k` distinct tiny static methods
(each inlined), so `k` is a dial. `k = 0` leaves the compile cost but no inlining records.

| ID | If H3 is true | Refuted if |
|---|---|---|
| W1 | Single thread, 20,000 retained. Net slope (tracking on minus off, us per 1k live calls): `k=64` is at least 2.5x `k=16` | ratio < 1.5 (cost does not scale with the number of inlinees) |
| W2 | Same runs: net slope at `k=0` is at most 0.15 of that at `k=16` | ratio > 0.50 (growth does not need inlining records) |
| W3 | 16 threads, 10,000 delegates preloaded, `k=16`, tracking on: calls/s at 16 threads / at 1 thread is at most 2.0 | ratio >= 4.0 (it scales; no serialization) |
| W4 | Same, `k=0`, tracking on: that ratio is at least 6.0 | ratio < 3.0 (it does not scale even with no inlining records; H4 fits better) |
| W5 | Same, `k=16`, tracking off: that ratio is at least 6.0 | ratio < 3.0 (the knob does not remove the scaling limit; something else does) |

H3 is supported if W1 to W5 all hold. If W4 or W5 are refuted, H4 (general JIT cost) explains part of it, and the
README says so. Thresholds were set before any `inlinees` run and are not changed after seeing data.

**Exploratory control X1 (added after a quick smoke run refuted W4, so it carries no pre-registered verdict):** the
same 1-vs-16-thread ratio at `k=0` with tracking *off*. It tells whether the `k=0` workload fails to scale because of
something other than inline tracking.

## H5: a second serial limiter (W^X), pre-registered after the H3 run

The H3 run showed that even with tracking off, 16 threads speed up only 0.9x (`k=0`) to 2.9x (`k=16`) over one
thread. So something else serializes JIT-compiled dynamic methods. Candidate: W^X (write-xor-execute), on by default
since .NET 7, which routes every write of JIT output into executable memory through one allocator lock. It is switched
off with `DOTNET_EnableWriteXorExecute=0`. Run with `scripts/run-why.ps1 -Section wx`.

| ID | If H5 is true | Refuted if |
|---|---|---|
| V1 | `k=0`, tracking off, W^X off: calls/s at 16 threads / at 1 thread is at least 6.0 | ratio < 3.0 (W^X is not what limits it) |
| V2 | `k=16`, tracking off, W^X off: that ratio is at least 6.0 | ratio < 3.0 |
| V3 | `k=16`, tracking **on**, W^X off: that ratio is at most 2.0 (inline tracking still serializes by itself) | ratio >= 4.0 (the convoy depended on W^X) |

### Observed outcomes (H3 and H5; thresholds unchanged)

| ID | Windows | Linux (WSL2) |
|---|---|---|
| W1 | 2.48, inconclusive (bar 2.5) | 5.11, supported |
| W2 | 0.00, supported | 0.07, supported |
| W3 | 1.55, supported | 0.68, supported |
| W4 | 0.66, refuted | 0.25, refuted |
| W5 | 2.88, refuted | 0.70, refuted |
| V1 | 1.50, refuted | 0.70, refuted |
| V2 | 4.03, inconclusive | 1.31, refuted |
| V3 | 0.95, supported | 0.49, supported |

Reading: inline-tracking cost scales with the number of recorded inlinings and serializes threads (W1-W3, V3).
The `k=0` workload is not a valid scaling baseline (W4, X1), and W^X is at most a partial explanation for the second
limiter (V1, V2); its identity is unknown. The Linux run is the source of V1-V3 on Linux:
`results/why-linux-wsl-full/WX.md`.

## H6: where the second limiter sits (pre-registered after the H5 run, before `-Section limiter` was written or run)

H3 and H5 left an unexplained limit: with tracking off and W^X off, compiling still does not reach 6x at 16 threads.
Approach: build a ladder of workloads where each rung adds one thing, all with tracking off and W^X off
(`DOTNET_ProfApi_RejitOnAttach=0`, `DOTNET_EnableWriteXorExecute=0`), and compare speed-up (calls/s at all logical CPUs
/ calls/s at 1 thread). Rungs: `compute` (pure arithmetic, no allocation, no JIT), `build` (build the `k=16` expression
tree, no compile), `compile` (`k=0` and `k=16`, as before). The harness also times three stages inside each call:
building the tree, `Compile()` (IL generation and delegate creation), and the first invocation (where the JIT runs).
"Stage inflation" is the mean stage time at all CPUs divided by the mean at 1 thread; 1.0 means no slowdown from sharing.

| ID | If true | Refuted if |
|---|---|---|
| M0 | The machine itself scales: `compute` speed-up is at least 6.0 | speed-up < 3.0 (then no scaling verdict above says anything about the runtime) |
| M1 | Allocation and GC do not limit: `build` speed-up is at least 6.0 | speed-up < 3.0 (managed allocation or GC already limits) |
| S1 | The limiter is inside `Compile()` or first invocation: at `k=0`, the sum of those two stages has inflation at least 4.0 | inflation < 2.0 (the time goes elsewhere) |
| G1 | The GC configuration is the limiter: `compile k=0` reaches speed-up at least 6.0 under workstation GC (`DOTNET_gcServer=0`) or under Server GC with DATAS off (`DOTNET_GCDynamicAdaptationMode=0`) | both < 3.0 |

Verdict rule for each row: supported if the stated bar is met, refuted if the refute bar is met, otherwise
inconclusive. Medians of 3 runs; 10,000 delegates preloaded for the `compile` rungs, none for `compute` and `build`.

### Observed outcomes (H6; thresholds unchanged)

| ID | Windows | Linux (WSL2) |
|---|---|---|
| M0 | 12.59, supported | 5.72, inconclusive (bar 6.0) |
| M1 | 4.69, inconclusive | 2.20, refuted |
| S1 | 12.32, supported | 28.15, supported |
| G1 | 2.82, refuted | 1.04, refuted |

Reading: the extra serial time is inside `Compile()` (stage inflation 12x and 28x, against 3.6x to 7.6x for building the
tree), not in GC configuration. Allocation alone also scales poorly (M1), but far less than `Compile()`. Which part of
`Compile()` (IL generation, dynamic-method creation, delegate creation and the JIT it triggers) is not separated.
Single-thread baselines varied between cases by up to 1.6x on Windows, so speed-ups near a bar carry that noise.

## H7: which part of `Compile()` serializes (pre-registered after the H6 run, before `-Section dynmethod` was written or run)

`Expression.Compile()` does three things: it generates IL (managed code in the expression library), creates a
`DynamicMethod` and its delegate, and the delegate creation compiles the method (JIT). A new workload `dynmethod`
skips the expression library: it emits the same IL directly with `System.Reflection.Emit` and times three stages:
create the method and emit IL, `CreateDelegate` (where the runtime compiles it), and the first invocation. Tracking and
W^X off, 10,000 delegates preloaded, `k=0` and `k=16`, medians of 3. `compile` rows are re-run in the same session as
the baseline.

| ID | If true | Refuted if |
|---|---|---|
| D1 | The limit is in the runtime, not the expression library: `dynmethod` at `k=0` has speed-up at most 3.0 | speed-up >= 6.0 |
| D2 | `CreateDelegate` carries it: its stage time at all CPUs is at least 4.0x the 1-thread time (`k=0`) | < 2.0x |
| D3 | The managed side does not serialize: create + emit-IL stage inflation is at most 2.5 (`k=0`) | >= 5.0 |

Verdict rule as in H6.

Note added after the smoke run (no verdict attached): in a quick run `CreateDelegate` took only about 0.003 ms, so
the JIT seems to run at the first invocation for `Reflection.Emit` methods, not at `CreateDelegate`. The report
therefore also lists stage 3 (first invocation). Exploratory, no pre-registered bar. If D2 is refuted for that reason,
the next split is H8 (below, once written).

## H8: is the serialization specific to dynamic methods? (pre-registered after the H7 run, before the `asmbuilder` workload was written or run)

H7 on Windows showed the limit survives without the expression library: the first invocation of a `Reflection.Emit`
`DynamicMethod` (where the JIT runs) slows about 8x at 16 threads. The next split asks whether that is specific to
dynamic methods (their loader allocator, resolver and code heap) or true of JIT-compiling any new method. New workload
`asmbuilder`: each call defines a new non-collectible `AssemblyBuilder`, a type and a static method with the same IL,
creates the type, makes a delegate and invokes it. Stages: define assembly + type + emit IL, `CreateType` + delegate,
first invocation (the JIT). Tracking off, W^X off, 10,000 delegates preloaded, `k=0`, medians of 3.

| ID | If true | Refuted if |
|---|---|---|
| E1 | The JIT step serializes for ordinary methods too: first-invocation stage inflation of `asmbuilder` is at least 4.0 | < 2.0 (the cost is specific to dynamic methods) |
| E2 | `asmbuilder` whole-call speed-up (16 threads / 1 thread) is at most 3.0 | >= 6.0 |

Verdict rule as in H6. The `asmbuilder` rows are compared against `dynmethod` and `compile` rows run in the same session.

### Observed outcomes (H7 and H8; thresholds unchanged)

| ID | Windows | Linux (WSL2) |
|---|---|---|
| D1 | 2.01, supported | 0.45, supported |
| D2 | 6.87, supported (but the stage is only 0.002 ms; the JIT shows in stage 3, 8.3x) | 153.45, supported |
| D3 | 2.53, inconclusive (bar 2.5) | 32.50, refuted |
| E1 | 1.03, refuted | 95.34, supported |
| E2 | 1.57, supported (driven by the assembly-definition stage, 12x, not the JIT) | 1.09, supported |

Reading: the limit survives without the expression library (D1), so it is in the runtime. On Windows the JIT step
serializes only for dynamic methods (E1 refuted), while defining an assembly is a separate, heavily serialized step.
On Linux the JIT step serializes for ordinary methods too (E1 supported), so the cause there is not specific to
dynamic methods. On Linux the managed side also slows (D3 refuted), so some of it may be the machine under WSL2.

## Known confounders and controls confounders and controls

- **Oversubscription:** more threads than cores slows anything, which is why P2 and P4 compare against the same code
  with tracking off, not against ideal scaling.
- **Noise:** the full run uses 3 repeats and reports the median; cells with a coefficient of variation above 25 % are
  flagged. Quick mode has one sample and is a smoke test only.
- **Pinning:** the report records the exact runtime build. The Dockerfile takes `--build-arg DOTNET_SDK_TAG=<tag>`
  to pin the image; `global.json` pins the SDK.
- **Not covered:** native lock-wait stacks (need an elevated ETW or perf capture), and other runtimes or OSes.
  A result is only about the machine and runtime build in the report header.
