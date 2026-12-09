<#
.SYNOPSIS
  A/B benchmark for dotnet/runtime#107197: same binary, DOTNET_ProfApi_RejitOnAttach=1 (default) vs 0.
  Writes a Markdown report (and raw output) to ./results/<timestamp>/ and prints it.
.PARAMETER Quick
  Short run (~2 min) for a smoke test. Default is the full run (~10 min).
.PARAMETER Repeats
  Repetitions per throughput cell; the median is reported.
#>
[CmdletBinding()]
param(
    [switch]$Quick,
    [int]$Repeats = 0,
    [string]$Out
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$cfg = if ($Quick) { @{ Warmup = 3; Duration = 8; Preload = 2000; Live = 10000; Repeats = 1 } }
       else        { @{ Warmup = 5; Duration = 20; Preload = 20000; Live = 50000; Repeats = 3 } }
if ($Repeats -gt 0) { $cfg.Repeats = $Repeats }

if (-not $Out) { $Out = Join-Path $root (Join-Path 'results' (Get-Date -Format 'yyyyMMdd-HHmmss')) }
New-Item -ItemType Directory -Force $Out | Out-Null

Write-Host "Building..." -ForegroundColor Cyan
dotnet build (Join-Path $root 'src\InlineTrackingConvoy') -c Release --nologo -v q | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'build failed' }
$dll = Get-ChildItem $root -Recurse -Filter InlineTrackingConvoy.dll -ErrorAction SilentlyContinue |
       Where-Object { $_.FullName -match 'Release' -and $_.FullName -notmatch '[\\/](obj|ref)[\\/]' } |
       Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $dll) { throw 'InlineTrackingConvoy.dll not found after build' }

function Invoke-Run([string]$Knob, [string[]]$ToolArgs, [string]$Name, [hashtable]$ExtraEnv = @{}) {
    $env:DOTNET_ProfApi_RejitOnAttach = $Knob
    if ($Knob -eq 'default') { Remove-Item Env:DOTNET_ProfApi_RejitOnAttach -ErrorAction SilentlyContinue }
    foreach ($k in $ExtraEnv.Keys) { Set-Item "Env:$k" $ExtraEnv[$k] }
    Write-Host ("  knob={0} {1} {2}" -f $Knob, (($ExtraEnv.Keys | ForEach-Object { "$_=$($ExtraEnv[$_])" }) -join ' '), ($ToolArgs -join ' ')) -ForegroundColor DarkGray
    try {
        $lines = & dotnet $dll.FullName @ToolArgs 2>&1 | ForEach-Object { "$_" }
    } finally {
        foreach ($k in $ExtraEnv.Keys) { Remove-Item "Env:$k" -ErrorAction SilentlyContinue }
    }
    $lines | Set-Content (Join-Path $Out "$Name.log")
    $result = $lines | Where-Object { $_ -like 'RESULT *' } | Select-Object -Last 1
    if (-not $result) { throw "no RESULT line from: $Name" }
    $h = @{}
    ($result -replace '^RESULT ', '') -split ' ' | ForEach-Object { $k, $v = $_ -split '=', 2; $h[$k] = $v }
    [pscustomobject]$h
}

function Median($vals) { $s = @($vals | Sort-Object { [double]$_ }); [double]$s[[int][math]::Floor(($s.Count - 1) / 2)] }

$cpus = [Environment]::ProcessorCount
$threads = $cpus * 4
$cpuName = if ($IsLinux) { ((Select-String -Path /proc/cpuinfo -Pattern 'model name' -List).Line -split ':', 2)[1].Trim() }
           else { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim() }
$hdr = (& dotnet $dll.FullName --mode hwm --live 1 --bucket 1 --post 0 2>&1 | Select-String 'runtime   :').ToString().Trim()

# --- Scaling: stock runtime (knob unset = default) vs. thread count -----------
# The headline result: does adding threads add throughput? No env var is involved for the "default" series.
$levels = @(1, 2, 4, 8, 16, 32, 64, $cpus, $threads) | Where-Object { $_ -le [math]::Max($threads, 16) } | Sort-Object -Unique
$scale = @()
foreach ($n in $levels) {
    foreach ($knob in 'default', '0') {
        $runs = 1..$cfg.Repeats | ForEach-Object {
            Invoke-Run $knob @('--mode', 'throughput', '--workload', 'compile', '--concurrency', $n,
                '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "scale-n$n-knob$knob-r$_"
        }
        $scale += [pscustomobject]@{
            N = $n; Series = $knob; CallsPerS = Median ($runs.calls_per_s); P50 = Median ($runs.p50_ms)
            JitPerMethod = Median ($runs.jit_ms_per_method); JitThreads = Median ($runs.jit_threads); Cores = Median ($runs.cores_busy)
            Monitor = Median ($runs.monitor_contentions_per_s); Values = @($runs | ForEach-Object { [double]$_.calls_per_s })
        }
    }
}

# --- High-water mark: single thread ----------------------------------------
$hwm = @()
foreach ($knob in '1', '0') {
    $hwm += [pscustomobject]@{ Scenario = 'retain'; Knob = $knob; R = (Invoke-Run $knob @('--mode', 'hwm', '--live', $cfg.Live, '--bucket', 1000, '--post', 2) "hwm-retain-knob$knob") }
    $hwm += [pscustomobject]@{ Scenario = 'drop'; Knob = $knob; R = (Invoke-Run $knob @('--mode', 'hwm', '--live', $cfg.Live, '--bucket', 1000, '--drop', '--post', 0) "hwm-drop-knob$knob") }
}

# --- Robustness: does the effect survive other runtime configurations? -----------
$robust = @()
foreach ($cfgName in 'workstation-gc', 'tieredpgo-off') {
    $envs = if ($cfgName -eq 'workstation-gc') { @{ DOTNET_gcServer = '0' } } else { @{ DOTNET_TieredPGO = '0' } }
    $vals = @{}
    foreach ($knob in 'default', '0') {
        $runs = 1..$cfg.Repeats | ForEach-Object {
            Invoke-Run $knob @('--mode', 'throughput', '--workload', 'compile', '--concurrency', $threads,
                '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "robust-$cfgName-knob$knob-r$_" $envs
        }
        $vals[$knob] = Median ($runs.calls_per_s)
    }
    $robust += [pscustomobject]@{ Config = $cfgName; Default = $vals['default']; Off = $vals['0']; Ratio = $vals['0'] / $vals['default'] }
}

# --- Predictions ---------------------------------------------------------------
# Thresholds are fixed here, before looking at data; see docs/HYPOTHESES.md.
function Judge([double]$Value, [string]$Direction, [double]$Support, [double]$Refute) {
    if ([double]::IsNaN($Value)) { return 'INCONCLUSIVE' }
    if ($Direction -eq 'ge') { if ($Value -ge $Support) { 'SUPPORTED' } elseif ($Value -lt $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
    else { if ($Value -le $Support) { 'SUPPORTED' } elseif ($Value -gt $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
}
function Cell($n, $series) { $scale | Where-Object { $_.N -eq $n -and $_.Series -eq $series } }
function Hwm($scenario, $knob) { ($hwm | Where-Object { $_.Scenario -eq $scenario -and $_.Knob -eq $knob }).R }
function Cv($values) {
    if (@($values).Count -lt 2) { return [double]::NaN }
    $m = ($values | Measure-Object -Average).Average
    [math]::Sqrt((($values | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / (@($values).Count - 1)) / $m
}

$defCpu = Cell $cpus 'default'; $defMax = Cell $threads 'default'; $offCpu = Cell $cpus '0'; $offMax = Cell $threads '0'
$peak = ($scale | Where-Object { $_.Series -eq 'default' -and $_.N -le $cpus } | Measure-Object CallsPerS -Maximum).Maximum
$slopeOn = [double](Hwm 'retain' '1').slope_us_per_1k_calls
$slopeOff = [double](Hwm 'retain' '0').slope_us_per_1k_calls
$slopeDrop = [double](Hwm 'drop' '1').slope_us_per_1k_calls
$preds = @(
    [pscustomobject]@{ Id = 'P1'; Claim = "Stock runtime does not scale past the core count: calls/s at $threads threads / peak at <= $cpus threads"; Value = $defMax.CallsPerS / $peak; Rule = 'supported <= 0.80, refuted > 0.95'; Verdict = Judge ($defMax.CallsPerS / $peak) 'le' 0.80 0.95 }
    [pscustomobject]@{ Id = 'P2'; Claim = "With tracking off, oversubscription does not collapse: calls/s at $threads / at $cpus threads"; Value = $offMax.CallsPerS / $offCpu.CallsPerS; Rule = 'supported >= 0.80, refuted < 0.50'; Verdict = Judge ($offMax.CallsPerS / $offCpu.CallsPerS) 'ge' 0.80 0.50 }
    [pscustomobject]@{ Id = 'P3'; Claim = "Effect size: off / default calls/s at $threads threads"; Value = $offMax.CallsPerS / $defMax.CallsPerS; Rule = 'supported >= 1.5, refuted < 1.1'; Verdict = Judge ($offMax.CallsPerS / $defMax.CallsPerS) 'ge' 1.5 1.1 }
    [pscustomobject]@{ Id = 'P4'; Claim = "Threads wait instead of running: busy cores default / off at $threads threads"; Value = $defMax.Cores / $offMax.Cores; Rule = 'supported <= 0.80, refuted > 0.95'; Verdict = Judge ($defMax.Cores / $offMax.Cores) 'le' 0.80 0.95 }
    [pscustomobject]@{ Id = 'P5'; Claim = "The wait is not a managed lock: Monitor contentions per call at $threads threads (default)"; Value = $defMax.Monitor / $defMax.CallsPerS; Rule = 'supported <= 0.01, refuted > 0.10'; Verdict = Judge ($defMax.Monitor / $defMax.CallsPerS) 'le' 0.01 0.10 }
    [pscustomobject]@{ Id = 'P6'; Claim = 'Single thread, retained: cost-per-call slope with tracking on / off (off floored at 1 us per 1k calls)'; Value = $slopeOn / [math]::Max($slopeOff, 1); Rule = 'supported >= 2.0, refuted < 1.2'; Verdict = Judge ($slopeOn / [math]::Max($slopeOff, 1)) 'ge' 2.0 1.2 }
    [pscustomobject]@{ Id = 'P7'; Claim = 'Lists do not shrink: ms/call after releasing everything / first bucket (tracking on)'; Value = [double](Hwm 'retain' '1').post_vs_first; Rule = 'supported >= 1.3, refuted < 1.1'; Verdict = Judge ([double](Hwm 'retain' '1').post_vs_first) 'ge' 1.3 1.1 }
    [pscustomobject]@{ Id = 'P8'; Claim = 'Recycling bounds growth: slope when dropping / slope when retaining (tracking on)'; Value = $slopeDrop / [math]::Max($slopeOn, 1); Rule = 'supported <= 0.50, refuted > 0.90'; Verdict = Judge ($slopeDrop / [math]::Max($slopeOn, 1)) 'le' 0.5 0.9 }
)
foreach ($r in $robust) {
    $preds += [pscustomobject]@{ Id = "R-$($r.Config)"; Claim = "P3 holds under $($r.Config): off / default calls/s at $threads threads"; Value = $r.Ratio; Rule = 'supported >= 1.5, refuted < 1.1'; Verdict = Judge $r.Ratio 'ge' 1.5 1.1 }
}
$noise = @($defMax, $offMax, $defCpu, $offCpu | ForEach-Object { Cv $_.Values } | Where-Object { -not [double]::IsNaN($_) -and $_ -gt 0.25 }).Count
$singleSample = $cfg.Repeats -lt 2

# --- Throughput: knob x workload x preload ---------------------------------
$thr = @()
foreach ($workload in 'compile', 'queryable') {
    foreach ($preload in 0, $cfg.Preload) {
        foreach ($knob in '1', '0') {
            $runs = 1..$cfg.Repeats | ForEach-Object {
                Invoke-Run $knob @('--mode', 'throughput', '--workload', $workload, '--concurrency', $threads,
                    '--warmup', $cfg.Warmup, '--duration', $cfg.Duration, '--preload', $preload) "thr-$workload-pre$preload-knob$knob-r$_"
            }
            $thr += [pscustomobject]@{
                Workload = $workload; Preload = $preload; Knob = $knob
                CallsPerS = Median ($runs.calls_per_s); P50 = Median ($runs.p50_ms); P99 = Median ($runs.p99_ms)
                JitPerMethod = Median ($runs.jit_ms_per_method); JitThreads = Median ($runs.jit_threads)
                Cores = Median ($runs.cores_busy); Monitor = Median ($runs.monitor_contentions_per_s)
            }
        }
    }
}

# --- Report -----------------------------------------------------------------
$f = { param($x, $d = 1) ([double]$x).ToString("N$d", [cultureinfo]::InvariantCulture) }
$md = [System.Collections.Generic.List[string]]::new()
$md.Add("# JIT inline-tracking lock: A/B results (dotnet/runtime#107197)")
$md.Add("")
$md.Add("Same binary, only ``DOTNET_ProfApi_RejitOnAttach`` differs. **1** = runtime default (inline tracking on), **0** = off.")
$md.Add("")
$md.Add("- Machine: $cpuName, $cpus logical CPUs, $threads worker threads")
$md.Add("- $hdr")
$md.Add("- Mode: $(if ($Quick) { 'quick' } else { 'full' }); throughput = median of $($cfg.Repeats) run(s), $($cfg.Duration) s window after $($cfg.Warmup) s warm-up")
$md.Add("")
$md.Add("## Verdict")
$md.Add("")
$core = 'P1', 'P3' | ForEach-Object { $id = $_; ($preds | Where-Object Id -eq $id).Verdict }
$anyRefuted = @($preds | Where-Object Verdict -eq 'REFUTED').Count
$mechanism = @($preds | Where-Object { $_.Id -in 'P4', 'P5', 'P6', 'P7', 'P8' -and $_.Verdict -eq 'REFUTED' }).Id
if (($core | Where-Object { $_ -eq 'SUPPORTED' }).Count -eq 2) {
    $md.Add("**Reproduced.** The stock runtime stops scaling past the core count and gets slower with more threads (P1), and turning inline tracking off removes a large part of that (P3).")
    if ($mechanism) { $md.Add(""); $md.Add("**The mechanism is only partly confirmed:** $($mechanism -join ', ') refuted. The slowdown is real and tied to inline tracking, but the explanation in docs/HYPOTHESES.md is incomplete.") }
    else { $md.Add(""); $md.Add("The mechanism predictions (P4-P8) are all consistent with a lock convoy plus ever-growing tracking lists.") }
} elseif ($core -contains 'REFUTED') {
    $md.Add("**Not reproduced on this machine.** A core prediction (P1 or P3) was refuted; see the table.")
} else {
    $md.Add("**Inconclusive.** The core predictions (P1, P3) are not both supported; run the full mode on a quiet machine.")
}
if ($anyRefuted -gt 0) { $md.Add(""); $md.Add("Refuted predictions: $((($preds | Where-Object Verdict -eq 'REFUTED').Id) -join ', '). A refuted prediction means that part of the explanation is wrong or incomplete, not that the harness failed.") }
if ($singleSample) { $md.Add(""); $md.Add("> Single sample per cell (quick mode): treat verdicts as a smoke test. Use the full run for conclusions.") }
if ($noise -gt 0) { $md.Add(""); $md.Add("> $noise throughput cell(s) had a coefficient of variation above 25 %: results are noisy.") }
$md.Add("")
$md.Add("| ID | Prediction | Rule (fixed in advance) | Measured | Verdict |")
$md.Add("|---|---|---|---:|:-:|")
foreach ($p in $preds) { $md.Add("| $($p.Id) | $($p.Claim) | $($p.Rule) | $(& $f $p.Value 3) | **$($p.Verdict)** |") }
$md.Add("")
$md.Add("Limits of what this shows: ``DOTNET_ProfApi_RejitOnAttach=0`` removes the whole inline-tracking map, so P3 shows the map is the cause, not whether the cost is lock waiting (P4, P5 are indirect) or the linear list scan (P6-P8). Native lock-wait stacks were not captured. See docs/HYPOTHESES.md.")
$md.Add("")
$md.Add("## 1. Headline: does the stock runtime scale with threads?")
$md.Add("")
$md.Add("Workload: compile + invoke a projection per call, no preload. **default** = nothing set (stock runtime). **off** = ``DOTNET_ProfApi_RejitOnAttach=0``, shown only as a reference for what the same code can do.")
$md.Add("Speed-up = calls/s relative to 1 thread. Ideal scaling is min(threads, $cpus). *Cores busy* well below *threads in JIT* means threads are in the JIT but not running, i.e. they are blocked.")
$md.Add("")
$md.Add("| Threads | default calls/s | speed-up vs 1 | threads in JIT | cores busy | JIT ms/method | off calls/s | speed-up vs 1 | JIT ms/method |")
$md.Add("|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
$base = @{}
foreach ($s in 'default', '0') { $base[$s] = ($scale | Where-Object { $_.N -eq 1 -and $_.Series -eq $s }).CallsPerS }
foreach ($n in $levels) {
    $d = $scale | Where-Object { $_.N -eq $n -and $_.Series -eq 'default' }
    $o = $scale | Where-Object { $_.N -eq $n -and $_.Series -eq '0' }
    $md.Add("| $n | $(& $f $d.CallsPerS) | $(& $f ($d.CallsPerS / $base['default']) 2)x | $(& $f $d.JitThreads) | $(& $f $d.Cores) | $(& $f $d.JitPerMethod 2) | $(& $f $o.CallsPerS) | $(& $f ($o.CallsPerS / $base['0']) 2)x | $(& $f $o.JitPerMethod 2) |")
}
$md.Add("")
$md.Add("## 2. Throughput under concurrency")
$md.Add("")
$md.Add("""Preload"" retains that many calls' delegates first, so the tracking lists are long, as in an app that has been running a while.")
$md.Add("")
$md.Add("| Workload | Preload | Knob | calls/s | p50 ms | p99 ms | JIT ms/method | threads in JIT | cores busy | Monitor cont./s |")
$md.Add("|---|---:|:-:|---:|---:|---:|---:|---:|---:|---:|")
foreach ($r in $thr) {
    $md.Add("| $($r.Workload) | $($r.Preload) | $($r.Knob) | $(& $f $r.CallsPerS) | $(& $f $r.P50 2) | $(& $f $r.P99 2) | $(& $f $r.JitPerMethod 2) | $(& $f $r.JitThreads) | $(& $f $r.Cores) | $(& $f $r.Monitor 0) |")
}
$md.Add("")
$md.Add("### Speed-up from turning inline tracking off")
$md.Add("")
$md.Add("| Workload | Preload | calls/s (on -> off) | Speed-up | p99 (on -> off) |")
$md.Add("|---|---:|---:|---:|---:|")
foreach ($on in $thr | Where-Object Knob -eq '1') {
    $off = $thr | Where-Object { $_.Knob -eq '0' -and $_.Workload -eq $on.Workload -and $_.Preload -eq $on.Preload }
    $md.Add("| $($on.Workload) | $($on.Preload) | $(& $f $on.CallsPerS) -> $(& $f $off.CallsPerS) | **$(& $f ($off.CallsPerS / $on.CallsPerS) 2)x** | $(& $f $on.P99 1) -> $(& $f $off.P99 1) ms |")
}
$md.Add("")
$md.Add("## 3. Single thread: cost per call vs. live dynamic methods (high-water mark)")
$md.Add("")
$md.Add("No contention here. ``retain`` keeps every delegate alive; ``drop`` forces a GC between buckets. ``post`` = cost after releasing everything.")
$md.Add("")
$md.Add("| Scenario | Knob | first ms/call | last ms/call | growth | slope us/1k calls | post ms/call |")
$md.Add("|---|:-:|---:|---:|---:|---:|---:|")
foreach ($h in $hwm) {
    $r = $h.R
    $post = if ($r.post_ms -eq 'nan') { '-' } else { $r.post_ms }
    $md.Add("| $($h.Scenario) | $($h.Knob) | $($r.first_ms) | $($r.last_ms) | $($r.growth)x | $($r.slope_us_per_1k_calls) | $post |")
}
$md.Add("")
$md.Add("## How to read this")
$md.Add("")
$md.Add("- **Convoy signature (knob=1):** many threads inside the JIT, JIT ms/method far above the single-thread cost, idle cores, and near-zero managed Monitor contention (the lock is native).")
$md.Add("- **Knob=0** removes ``JITInlineTrackingMap`` and its lock; if throughput recovers, the lock is the cause.")
$md.Add("- **HWM:** with knob=1 cost per call rises with retained dynamic methods and stays high after release; with knob=0 (or ``drop``) it stays flat.")
$md.Add("")
$md.Add("Raw logs: ``$(Split-Path $Out -Leaf)/`` next to this report")

$report = Join-Path $Out 'REPORT.md'
$md | Set-Content $report
$thr | Export-Csv (Join-Path $Out 'throughput.csv') -NoTypeInformation
Remove-Item Env:DOTNET_ProfApi_RejitOnAttach -ErrorAction SilentlyContinue
Write-Host ""
$md | ForEach-Object { Write-Host $_ }
Write-Host "`nReport: $report" -ForegroundColor Green
