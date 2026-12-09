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

## Known confounders and controls

- **Oversubscription:** more threads than cores slows anything, which is why P2 and P4 compare against the same code
  with tracking off, not against ideal scaling.
- **Noise:** the full run uses 3 repeats and reports the median; cells with a coefficient of variation above 25 % are
  flagged. Quick mode has one sample and is a smoke test only.
- **Pinning:** the report records the exact runtime build. The Dockerfile takes `--build-arg DOTNET_SDK_TAG=<tag>`
  to pin the image; `global.json` pins the SDK.
- **Not covered:** native lock-wait stacks (need an elevated ETW or perf capture), and other runtimes or OSes.
  A result is only about the machine and runtime build in the report header.
