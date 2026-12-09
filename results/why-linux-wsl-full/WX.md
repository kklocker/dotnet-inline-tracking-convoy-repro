# A second serial limiter? W^X tests (H5)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80). Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| V1 | k=0, tracking off, W^X off: calls/s at 16 threads / at 1 thread | 0.70 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| V2 | k=16, tracking off, W^X off: same ratio | 1.31 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| V3 | k=16, tracking on, W^X off: same ratio | 0.49 | supported <= 2.0, refuted >= 4.0 | **SUPPORTED** |

| Case | 1 thread | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| k=0, tracking off, W^X off | 69,826 | 48,711 | 0.7x | 7.0 |
| k=16, tracking off, W^X off | 13,282 | 17,424 | 1.3x | 11.2 |
| k=16, tracking on, W^X off | 3,402 | 1,673 | 0.5x | 2.6 |
| k=16, tracking on, W^X on | 3,450 | 2,085 | 0.6x | 3.0 |

