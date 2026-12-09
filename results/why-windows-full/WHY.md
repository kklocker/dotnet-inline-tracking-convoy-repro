# Why is inline tracking slow? Mechanism tests

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7). Median of 3 run(s).

**H3 NOT FULLY SUPPORTED: at least one prediction was refuted; see the table.**

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| W1 | Cost growth scales with inlinees: net slope at k=64 / at k=16 | 2.48 | supported >= 2.5, refuted < 1.5 | **INCONCLUSIVE** |
| W2 | Growth needs inlining records: net slope at k=0 / at k=16 | 0.00 | supported <= 0.15, refuted > 0.50 | **SUPPORTED** |
| W3 | Serialized with records: calls/s at 16 threads / at 1 thread (k=16, tracking on) | 1.55 | supported <= 2.0, refuted >= 4.0 | **SUPPORTED** |
| W4 | Scales without records: same ratio at k=0, tracking on | 0.66 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| W5 | Scales with the knob off: same ratio at k=16, tracking off | 2.88 | supported >= 6.0, refuted < 3.0 | **REFUTED** |

## Single thread: cost per call while 20000 delegates are retained

| Inlinees per tree (k) | Tracking on: first / last 1,000 calls (ms) | Tracking off: first / last (ms) | Slope on (us per 1k live) | Slope off | Net slope |
|---:|---:|---:|---:|---:|---:|
| 0 | 0.020 / 0.023 | 0.025 / 0.024 | 0.15 | 0.04 | 0.11 |
| 4 | 0.050 / 0.102 | 0.051 / 0.053 | 1.95 | -0.20 | 2.15 |
| 16 | 0.122 / 0.737 | 0.140 / 0.145 | 38.14 | -1.63 | 39.77 |
| 64 | 0.512 / 1.904 | 0.313 / 0.548 | 112.14 | 13.66 | 98.48 |

## Threads: calls per second with 10000 delegates already alive

| Case | 1 thread | 16 threads | Speed-up | Cores busy at 16 | p50 latency at 16 (ms) |
|---|---:|---:|---:|---:|---:|
| k=16, tracking on | 925 | 1,429 | 1.5x | 1.7 | 8.3 |
| k=0, tracking on | 19,994 | 13,239 | 0.7x | 3.0 | 0.4 |
| k=16, tracking off | 5,727 | 16,514 | 2.9x | 7.4 | 0.7 |
| k=0, tracking off | 21,040 | 19,722 | 0.9x | 4.6 | 0.5 |

