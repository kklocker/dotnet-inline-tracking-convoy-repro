# Is the serialization specific to dynamic methods? (H8)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.16 (10.0.16-servicing.26569.110+70751fcf866e05a69b085a8d9e233b5da81aef80). Tracking off and W^X off for every row. Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| E1 | AssemblyBuilder k=0: first-invocation (JIT) stage inflation | 95.34 | supported >= 4.0, refuted < 2.0 | **SUPPORTED** |
| E2 | AssemblyBuilder k=0: calls/s at 16 threads / at 1 thread | 1.09 | supported <= 3.0, refuted >= 6.0 | **SUPPORTED** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| AssemblyBuilder static method, k=0 | 1,019 | 1,111 | 1.1x | 1.9 |
| DynamicMethod, k=0 | 66,901 | 27,007 | 0.4x | 3.7 |
| Expression.Compile, k=0 | 62,640 | 47,294 | 0.8x | 8.0 |
| AssemblyBuilder static method, k=16 | 1,351 | 1,210 | 0.9x | 1.9 |

Mean time per stage (ms), at 1 thread / at 16 threads (inflation = ratio). Stage 1 = define/emit (or build tree), stage 2 = CreateType + delegate (or Compile()), stage 3 = first invoke.

| Case | Stage 1 | Stage 2 | Stage 3 |
|---|---:|---:|---:|
| AssemblyBuilder static method, k=0 | 0.789 / 6.261 (7.9x) | 0.120 / 1.346 (11.2x) | 0.071 / 6.779 (95.3x) |
| DynamicMethod, k=0 | 0.002 / 0.017 (11.1x) | 0.002 / 0.463 (192.8x) | 0.011 / 0.125 (11.5x) |
| Expression.Compile, k=0 | 0.001 / 0.005 (7.7x) | 0.015 / 0.332 (22.0x) | - |
| AssemblyBuilder static method, k=16 | 0.555 / 5.356 (9.7x) | 0.083 / 1.363 (16.4x) | 0.103 / 6.619 (64.3x) |

