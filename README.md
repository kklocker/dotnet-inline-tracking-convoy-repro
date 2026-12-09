# Inline-tracking lock convoy repro

Standalone repro for [dotnet/runtime#107197](https://github.com/dotnet/runtime/issues/107197):
when many threads compile expression trees / dynamic methods concurrently, JIT inline tracking
(`JITInlineTrackingMap`, guarded by one process-wide lock) serializes them, and its per-inlinee
lists grow with the high-water mark of live dynamic methods.

The knob under test is read once at startup:

| `DOTNET_ProfApi_RejitOnAttach` | Meaning |
|---|---|
| `1` (default) | inline tracking on |
| `0` | inline tracking off (no map, no lock) |

## Run it (one command)

Requires the .NET SDK pinned in `global.json`.

```powershell
./scripts/run-ab.ps1 -Quick   # ~6 min smoke run, one sample per point
./scripts/run-ab.ps1          # full run, ~40 min, median of 3
./scripts/run-in-wsl.ps1      # same, natively on Linux under WSL2 (no Docker needed)
```

It builds, runs every scenario with knob `1` and `0` on the same binary, and writes
`results/<timestamp>/REPORT.md`: a verdict on pre-registered predictions first
(see [docs/HYPOTHESES.md](docs/HYPOTHESES.md)), then tables for thread scaling, throughput, latency,
JIT time per method, threads in JIT, cores busy, speed-up and single-thread cost growth, plus raw logs and `throughput.csv`.
Close other heavy apps first; results depend on core count.

## Run it isolated (container)

Runs on Linux inside Docker (or Podman), with CPU and memory capped, so nothing touches the host:

```powershell
./scripts/run-in-container.ps1 -Cpus 8 -Memory 8g -Quick
```

Or directly: `docker build -t inline-tracking-convoy .` then
`docker run --rm --cpus 8 -v ${PWD}/results:/repo/results inline-tracking-convoy -Quick`.

The report lands in `./results/` as usual. Notes: a container shares the host kernel and CPUs, so use `--cpus`
to pick the core count under test; the runtime sizes itself from that limit. Results from a Linux container
and from native Windows are not directly comparable. For full VM isolation, run the same Docker command
inside a VM (or Docker Desktop's WSL2/Hyper-V backend).

## Run a single scenario

```powershell
dotnet run -c Release --project src/InlineTrackingConvoy -- --help
$env:DOTNET_ProfApi_RejitOnAttach = '0'
dotnet run -c Release --project src/InlineTrackingConvoy -- --mode throughput --workload compile --preload 20000
dotnet run -c Release --project src/InlineTrackingConvoy -- --mode hwm --live 50000
```

Each run ends with a machine-readable `RESULT key=value ...` line.

## What it does

- **throughput**: N threads each build, compile and invoke a DTO projection per call
  (`compile`) or run an `AsQueryable().Select(..)` per call (`queryable`).
- **hwm**: one thread retains every compiled delegate and reports ms/call as live dynamic
  methods grow; `--drop` recycles them, and `--post` shows cost after releasing everything.

The workload is a synthetic order/customer model; nothing is application-specific.
