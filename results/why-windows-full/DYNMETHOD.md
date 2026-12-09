# Which part of Compile() serializes? (H7)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7). Tracking off and W^X off for every row. Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| D1 | Reflection.Emit k=0: calls/s at 16 threads / at 1 thread | 2.01 | supported <= 3.0, refuted >= 6.0 | **SUPPORTED** |
| D2 | Reflection.Emit k=0: CreateDelegate stage inflation | 6.87 | supported >= 4.0, refuted < 2.0 | **SUPPORTED** |
| D3 | Reflection.Emit k=0: create + emit IL stage inflation | 2.53 | supported <= 2.5, refuted >= 5.0 | **INCONCLUSIVE** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| Reflection.Emit, k=0 | 29,118 | 58,466 | 2.0x | 6.2 |
| Reflection.Emit, k=16 | 11,550 | 39,582 | 3.4x | 9.1 |
| Expression.Compile, k=0 | 28,684 | 51,165 | 1.8x | 6.0 |
| Expression.Compile, k=16 | 3,843 | 20,661 | 5.4x | 7.6 |

Mean time per stage (ms), at 1 thread / at 16 threads (inflation = ratio). Emit rows: stage 1 = create + emit IL, stage 2 = CreateDelegate, stage 3 = first invoke. Expression rows: stage 1 = build tree, stage 2 = Compile(), stage 3 = first invoke.

| Case | Stage 1 | Stage 2 | Stage 3 |
|---|---:|---:|---:|
| Reflection.Emit, k=0 | 0.002 / 0.004 (2.5x) | 0.002 / 0.016 (6.9x) | 0.031 / 0.253 (8.3x) |
| Reflection.Emit, k=16 | 0.003 / 0.006 (2.3x) | 0.004 / 0.008 (2.0x) | 0.079 / 0.388 (4.9x) |
| Expression.Compile, k=0 | 0.000 / 0.002 (4.3x) | 0.034 / 0.310 (9.0x) | - |
| Expression.Compile, k=16 | 0.007 / 0.013 (1.7x) | 0.252 / 0.762 (3.0x) | 0.000 / 0.000 (2.0x) |

