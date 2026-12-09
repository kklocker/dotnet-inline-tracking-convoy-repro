# Where does the second limiter sit? (H6)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7). Tracking off and W^X off for every row. Median of 3 run(s).

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| M0 | compute: calls/s at 16 threads / at 1 thread | 12.59 | supported >= 6.0, refuted < 3.0 | **SUPPORTED** |
| M1 | build (allocation only): same ratio | 4.69 | supported >= 6.0, refuted < 3.0 | **INCONCLUSIVE** |
| S1 | compile k=0: inflation of Compile()+first invoke time, all threads vs 1 | 12.32 | supported >= 4.0, refuted < 2.0 | **SUPPORTED** |
| G1 | compile k=0: best speed-up under workstation GC or Server GC with DATAS off | 2.82 | supported >= 6.0, refuted < 3.0 | **REFUTED** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| compute: arithmetic only | 8,661 | 109,016 | 12.6x | 12.5 |
| build: expression tree, k=16, no compile | 607,811 | 2,849,634 | 4.7x | 8.1 |
| compile: k=0 | 30,002 | 39,187 | 1.3x | 5.4 |
| compile: k=16 | 8,770 | 27,998 | 3.2x | 9.2 |
| compile: k=0, workstation GC | 18,919 | 53,354 | 2.8x | 5.3 |
| compile: k=0, Server GC, DATAS off | 24,067 | 6,365 | 0.3x | 1.6 |

Mean time per stage of one call (ms), at 1 thread / at 16 threads (inflation = ratio):

| Case | Build tree | Compile() | First invoke (JIT) |
|---|---:|---:|---:|
| build: expression tree, k=16, no compile | 0.002 / 0.005 (3.6x) | - | - |
| compile: k=0 | 0.000 / 0.002 (7.7x) | 0.033 / 0.405 (12.3x) | - |
| compile: k=16 | 0.002 / 0.010 (4.3x) | 0.111 / 0.561 (5.0x) | - |
| compile: k=0, workstation GC | 0.001 / 0.002 (3.2x) | 0.052 / 0.297 (5.7x) | - |
| compile: k=0, Server GC, DATAS off | 0.000 / 0.001 (3.0x) | 0.041 / 2.495 (60.8x) | - |

