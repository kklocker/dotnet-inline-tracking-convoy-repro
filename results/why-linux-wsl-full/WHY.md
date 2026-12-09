# Why is inline tracking slow? Mechanism tests

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80). Median of 3 run(s).

**H3 NOT FULLY SUPPORTED: at least one prediction was refuted; see the table.**

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| W1 | Cost growth scales with inlinees: net slope at k=64 / at k=16 | 5.11 | supported >= 2.5, refuted < 1.5 | **SUPPORTED** |
| W2 | Growth needs inlining records: net slope at k=0 / at k=16 | 0.07 | supported <= 0.15, refuted > 0.50 | **SUPPORTED** |
| W3 | Serialized with records: calls/s at 16 threads / at 1 thread (k=16, tracking on) | 0.68 | supported <= 2.0, refuted >= 4.0 | **SUPPORTED** |
| W4 | Scales without records: same ratio at k=0, tracking on | 0.25 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| W5 | Scales with the knob off: same ratio at k=16, tracking off | 0.70 | supported >= 6.0, refuted < 3.0 | **REFUTED** |

## Single thread: cost per call while 20000 delegates are retained

| Inlinees per tree (k) | Tracking on: first / last 1,000 calls (ms) | Tracking off: first / last (ms) | Slope on (us per 1k live) | Slope off | Net slope |
|---:|---:|---:|---:|---:|---:|
| 0 | 0.016 / 0.036 | 0.018 / 0.031 | 0.56 | 0.13 | 0.43 |
| 4 | 0.039 / 0.076 | 0.031 / 0.053 | 1.89 | 0.20 | 1.69 |
| 16 | 0.100 / 0.239 | 0.107 / 0.083 | 5.22 | -1.30 | 6.52 |
| 64 | 0.372 / 0.933 | 0.303 / 0.244 | 26.51 | -6.80 | 33.31 |

## Threads: calls per second with 10000 delegates already alive

| Case | 1 thread | 16 threads | Speed-up | Cores busy at 16 | p50 latency at 16 (ms) |
|---|---:|---:|---:|---:|---:|
| k=16, tracking on | 3,640 | 2,465 | 0.7x | 3.6 | 5.3 |
| k=0, tracking on | 60,323 | 14,890 | 0.2x | 2.9 | 0.2 |
| k=16, tracking off | 13,952 | 9,748 | 0.7x | 4.3 | 0.9 |
| k=0, tracking off | 60,232 | 14,465 | 0.2x | 2.6 | 0.2 |

