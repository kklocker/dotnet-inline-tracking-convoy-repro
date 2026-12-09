# Which part of Compile() serializes? (H7)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80). Tracking off and W^X off for every row. Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| D1 | Reflection.Emit k=0: calls/s at 16 threads / at 1 thread | 0.45 | supported <= 3.0, refuted >= 6.0 | **SUPPORTED** |
| D2 | Reflection.Emit k=0: CreateDelegate stage inflation | 153.45 | supported >= 4.0, refuted < 2.0 | **SUPPORTED** |
| D3 | Reflection.Emit k=0: create + emit IL stage inflation | 32.50 | supported <= 2.5, refuted >= 5.0 | **REFUTED** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| Reflection.Emit, k=0 | 75,929 | 33,938 | 0.4x | 4.6 |
| Reflection.Emit, k=16 | 3,554 | 14,901 | 4.2x | 6.9 |
| Expression.Compile, k=0 | 15,178 | 35,767 | 2.4x | 7.8 |
| Expression.Compile, k=16 | 8,225 | 27,883 | 3.4x | 11.8 |

Mean time per stage (ms), at 1 thread / at 16 threads (inflation = ratio). Emit rows: stage 1 = create + emit IL, stage 2 = CreateDelegate, stage 3 = first invoke. Expression rows: stage 1 = build tree, stage 2 = Compile(), stage 3 = first invoke.

| Case | Stage 1 | Stage 2 | Stage 3 |
|---|---:|---:|---:|
| Reflection.Emit, k=0 | 0.001 / 0.033 (32.5x) | 0.002 / 0.307 (153.5x) | 0.010 / 0.183 (18.5x) |
| Reflection.Emit, k=16 | 0.017 / 0.078 (4.7x) | 0.032 / 0.453 (14.2x) | 0.232 / 0.566 (2.4x) |
| Expression.Compile, k=0 | 0.002 / 0.008 (4.1x) | 0.063 / 0.439 (7.0x) | 0.000 / 0.000 (4.0x) |
| Expression.Compile, k=16 | 0.005 / 0.025 (5.0x) | 0.117 / 0.547 (4.7x) | 0.000 / 0.000 (3.0x) |

