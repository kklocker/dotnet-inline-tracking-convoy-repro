# Is the serialization specific to dynamic methods? (H8)

Machine: AMD Ryzen AI 7 350 w/ Radeon 860M, 16 logical CPUs. runtime   : .NET 10.0.15 (10.0.15-servicing.26529.108+8e0f8ed2312954727f8919d7d1c2f78b483b4ee7). Tracking off and W^X off for every row. Median of 3 run(s), 10000 delegates preloaded.

| ID | Claim | Value | Rule | Verdict |
|---|---|---:|---|---|
| E1 | AssemblyBuilder k=0: first-invocation (JIT) stage inflation | 1.03 | supported >= 4.0, refuted < 2.0 | **REFUTED** |
| E2 | AssemblyBuilder k=0: calls/s at 16 threads / at 1 thread | 1.57 | supported <= 3.0, refuted >= 6.0 | **SUPPORTED** |

| Case | 1 thread (calls/s) | 16 threads | Speed-up | Cores busy at 16 |
|---|---:|---:|---:|---:|
| AssemblyBuilder static method, k=0 | 1,967 | 3,079 | 1.6x | 1.5 |
| DynamicMethod, k=0 | 38,487 | 53,734 | 1.4x | 6.2 |
| Expression.Compile, k=0 | 17,635 | 37,866 | 2.1x | 6.1 |
| AssemblyBuilder static method, k=16 | 1,291 | 2,088 | 1.6x | 2.0 |

Mean time per stage (ms), at 1 thread / at 16 threads (inflation = ratio). Stage 1 = define/emit (or build tree), stage 2 = CreateType + delegate (or Compile()), stage 3 = first invoke.

| Case | Stage 1 | Stage 2 | Stage 3 |
|---|---:|---:|---:|
| AssemblyBuilder static method, k=0 | 0.419 / 5.108 (12.2x) | 0.046 / 0.043 (0.9x) | 0.043 / 0.045 (1.0x) |
| DynamicMethod, k=0 | 0.001 / 0.003 (3.0x) | 0.002 / 0.022 (13.2x) | 0.023 / 0.266 (11.5x) |
| Expression.Compile, k=0 | 0.001 / 0.003 (5.0x) | 0.056 / 0.419 (7.5x) | 0.000 / 0.000 (2.0x) |
| AssemblyBuilder static method, k=16 | 0.517 / 7.416 (14.3x) | 0.082 / 0.091 (1.1x) | 0.174 / 0.187 (1.1x) |

