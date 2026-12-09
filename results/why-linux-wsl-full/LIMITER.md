# Where does the second limiter sit? (H6)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80). Tracking off and W^X off for every row. Median of 3 run(s).

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| M0 | compute: calls/s at 16 threads / at 1 thread | 5.72 | supported >= 6.0, refuted < 3.0 | **INCONCLUSIVE** |
| M1 | build (allocation only): same ratio | 2.20 | supported >= 6.0, refuted < 3.0 | **REFUTED** |
| S1 | compile k=0: inflation of Compile()+first invoke time, all threads vs 1 | 28.15 | supported >= 4.0, refuted < 2.0 | **SUPPORTED** |
| G1 | compile k=0: best speed-up under workstation GC or Server GC with DATAS off | 1.04 | supported >= 6.0, refuted < 3.0 | **REFUTED** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| compute: arithmetic only | 13,072 | 74,759 | 5.7x | 15.9 |
| build: expression tree, k=16, no compile | 614,263 | 1,349,433 | 2.2x | 8.8 |
| compile: k=0 | 95,800 | 56,569 | 0.6x | 7.3 |
| compile: k=16 | 16,316 | 30,322 | 1.9x | 12.1 |
| compile: k=0, workstation GC | 79,520 | 42,323 | 0.5x | 6.7 |
| compile: k=0, Server GC, DATAS off | 50,781 | 52,965 | 1.0x | 7.4 |

Mean time per stage of one call (ms), at 1 thread / at 16 threads (inflation = ratio):

| Case | Build tree | Compile() | First invoke (JIT) |
|---|---:|---:|---:|
| build: expression tree, k=16, no compile | 0.002 / 0.011 (7.6x) | - | - |
| compile: k=0 | 0.000 / 0.003 (10.7x) | 0.010 / 0.279 (28.1x) | - |
| compile: k=16 | 0.002 / 0.014 (7.5x) | 0.059 / 0.512 (8.7x) | - |
| compile: k=0, workstation GC | 0.001 / 0.008 (16.2x) | 0.012 / 0.369 (31.0x) | - |
| compile: k=0, Server GC, DATAS off | 0.001 / 0.003 (5.0x) | 0.019 / 0.299 (16.0x) | 0.000 / 0.000 (1.0x) |

