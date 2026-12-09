# A second serial limiter? W^X tests (H5)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7). Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| V1 | k=0, tracking off, W^X off: calls/s at 16 threads / at 1 thread | 1.50 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| V2 | k=16, tracking off, W^X off: same ratio | 4.03 | supported >= 6.0, refuted < 3.0 | **INCONCLUSIVE** |
| V3 | k=16, tracking on, W^X off: same ratio | 0.95 | supported <= 2.0, refuted >= 4.0 | **SUPPORTED** |

| Case | 1 thread | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| k=0, tracking off, W^X off | 21,877 | 32,711 | 1.5x | 5.4 |
| k=16, tracking off, W^X off | 5,671 | 22,867 | 4.0x | 8.2 |
| k=16, tracking on, W^X off | 1,346 | 1,277 | 0.9x | 1.5 |
| k=16, tracking on, W^X on | 1,354 | 1,269 | 0.9x | 1.5 |

