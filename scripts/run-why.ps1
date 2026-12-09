<#
.SYNOPSIS
  Mechanism tests for dotnet/runtime#107197: WHY is inline tracking slow? Pre-registered predictions W1-W5 are in
  docs/HYPOTHESES.md (section H3); their thresholds are fixed below. Writes results/<name>/WHY.md.
.PARAMETER Quick
  Short smoke run. Default is the full run.
#>
[CmdletBinding()]
param(
    [switch]$Quick,
    [ValidateSet('mechanism', 'wx', 'limiter', 'dynmethod', 'asmbuilder')][string]$Section = 'mechanism',
    [string]$Out
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$cfg = if ($Quick) { @{ Warmup = 3; Duration = 8; Preload = 2000; Live = 8000; Repeats = 1 } }
       else        { @{ Warmup = 5; Duration = 15; Preload = 10000; Live = 20000; Repeats = 3 } }
if (-not $Out) { $Out = Join-Path $root (Join-Path 'results' ('why-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))) }
New-Item -ItemType Directory -Force $Out | Out-Null

Write-Host 'Building...' -ForegroundColor Cyan
dotnet build (Join-Path $root 'src\InlineTrackingConvoy') -c Release --nologo -v q | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'build failed' }
$dll = Get-ChildItem $root -Recurse -Filter InlineTrackingConvoy.dll -ErrorAction SilentlyContinue |
       Where-Object { $_.FullName -match 'Release' -and $_.FullName -notmatch '[\\/](obj|ref)[\\/]' } |
       Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $dll) { throw 'InlineTrackingConvoy.dll not found after build' }

function Invoke-Run([string]$Knob, [string[]]$ToolArgs, [string]$Name, [hashtable]$ExtraEnv = @{}) {
    $env:DOTNET_ProfApi_RejitOnAttach = $Knob
    if ($Knob -eq 'default') { Remove-Item Env:DOTNET_ProfApi_RejitOnAttach -ErrorAction SilentlyContinue }
    foreach ($e in $ExtraEnv.Keys) { Set-Item "Env:$e" $ExtraEnv[$e] }
    Write-Host ("  knob={0} {1} {2}" -f $Knob, (($ExtraEnv.Keys | ForEach-Object { "$_=$($ExtraEnv[$_])" }) -join ' '), ($ToolArgs -join ' ')) -ForegroundColor DarkGray
    try { $lines = & dotnet $dll.FullName @ToolArgs 2>&1 | ForEach-Object { "$_" } }
    finally { foreach ($e in $ExtraEnv.Keys) { Remove-Item "Env:$e" -ErrorAction SilentlyContinue } }
    $lines | Set-Content (Join-Path $Out "$Name.log")
    $result = $lines | Where-Object { $_ -like 'RESULT *' -and $_ -notlike 'RESULT index=*' } | Select-Object -Last 1
    if (-not $result) { throw "no RESULT line from: $Name" }
    $h = @{}
    ($result -replace '^RESULT ', '') -split ' ' | ForEach-Object { $k, $v = $_ -split '=', 2; $h[$k] = $v }
    [pscustomobject]$h
}
function Median($vals) { $s = @($vals | Sort-Object { [double]$_ }); [double]$s[[int][math]::Floor(($s.Count - 1) / 2)] }

$cpus = [Environment]::ProcessorCount
$cpuName = if ($IsLinux) { ((Select-String -Path /proc/cpuinfo -Pattern 'model name' -List).Line -split ':', 2)[1].Trim() }
           else { (Get-CimInstance Win32_Processor | Select-Object -First 1).Name.Trim() }
$hdr = (& dotnet $dll.FullName --mode hwm --live 1 --bucket 1 --post 0 2>&1 | Select-String 'runtime   :').ToString().Trim()

function Judge([double]$Value, [string]$Direction, [double]$Support, [double]$Refute) {
    if ([double]::IsNaN($Value) -or [double]::IsInfinity($Value)) { return 'INCONCLUSIVE' }
    if ($Direction -eq 'ge') { if ($Value -ge $Support) { 'SUPPORTED' } elseif ($Value -lt $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
    else { if ($Value -le $Support) { 'SUPPORTED' } elseif ($Value -ge $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
}

# --- Section wx (H5): does disabling W^X remove the second limiter? ---
if ($Section -eq 'wx') {
    $wxCases = @(
        @{ Id = 'k0-off-wxoff'; K = 0; Knob = '0'; Env = @{ DOTNET_EnableWriteXorExecute = '0' } }
        @{ Id = 'k16-off-wxoff'; K = 16; Knob = '0'; Env = @{ DOTNET_EnableWriteXorExecute = '0' } }
        @{ Id = 'k16-on-wxoff'; K = 16; Knob = '1'; Env = @{ DOTNET_EnableWriteXorExecute = '0' } }
        @{ Id = 'k16-on-wxon'; K = 16; Knob = '1'; Env = @{} }
    )
    $wx = @{}
    foreach ($c in $wxCases) {
        foreach ($n in 1, $cpus) {
            $runs = 1..$cfg.Repeats | ForEach-Object {
                Invoke-Run $c.Knob @('--mode', 'throughput', '--workload', 'inlinees', '--inlinees', $c.K, '--concurrency', $n,
                    '--preload', $cfg.Preload, '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "wx-$($c.Id)-n$n-r$_" $c.Env
            }
            $wx["$($c.Id)/$n"] = [pscustomobject]@{ CallsPerS = Median ($runs.calls_per_s); Cores = Median ($runs.cores_busy) }
        }
    }
    function WxRatio($id) { $wx["$id/$cpus"].CallsPerS / $wx["$id/1"].CallsPerS }
    $v = @(
        [pscustomobject]@{ Id = 'V1'; Claim = "k=0, tracking off, W^X off: calls/s at $cpus threads / at 1 thread"; Value = (WxRatio 'k0-off-wxoff'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (WxRatio 'k0-off-wxoff') 'ge' 6.0 3.0 }
        [pscustomobject]@{ Id = 'V2'; Claim = "k=16, tracking off, W^X off: same ratio"; Value = (WxRatio 'k16-off-wxoff'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (WxRatio 'k16-off-wxoff') 'ge' 6.0 3.0 }
        [pscustomobject]@{ Id = 'V3'; Claim = "k=16, tracking on, W^X off: same ratio"; Value = (WxRatio 'k16-on-wxoff'); Rule = 'supported <= 2.0, refuted >= 4.0'; Verdict = Judge (WxRatio 'k16-on-wxoff') 'le' 2.0 4.0 }
    )
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('# A second serial limiter? W^X tests (H5)')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Machine: $cpuName, $cpus logical CPUs. $hdr. Median of $($cfg.Repeats) run(s), $($cfg.Preload) delegates preloaded.")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| ID | Claim | Value | Rule | Verdict |')
    [void]$sb.AppendLine('|---|---|---:|---|---|')
    foreach ($p in $v) { [void]$sb.AppendLine("| $($p.Id) | $($p.Claim) | $($p.Value.ToString('0.00', [cultureinfo]::InvariantCulture)) | $($p.Rule) | **$($p.Verdict)** |") }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("| Case | 1 thread | $cpus threads | Speed-up | Cores busy at $cpus |")
    [void]$sb.AppendLine('|---|---:|---:|---:|---:|')
    foreach ($c in $wxCases) {
        $a = $wx["$($c.Id)/1"]; $b = $wx["$($c.Id)/$cpus"]
        $label = "k=$($c.K), tracking $(if ($c.Knob -eq '1') { 'on' } else { 'off' }), W^X $(if ($c.Env.Count) { 'off' } else { 'on' })"
        [void]$sb.AppendLine("| $label | $($a.CallsPerS.ToString('#,##0', [cultureinfo]::InvariantCulture)) | $($b.CallsPerS.ToString('#,##0', [cultureinfo]::InvariantCulture)) | $((WxRatio $c.Id).ToString('0.0', [cultureinfo]::InvariantCulture))x | $($b.Cores.ToString('0.0', [cultureinfo]::InvariantCulture)) |")
    }
    $sb.ToString() | Set-Content (Join-Path $Out 'WX.md')
    Write-Host $sb.ToString()
    exit 0
}

# --- Section asmbuilder (H8): is the serialization specific to dynamic methods? ---
if ($Section -eq 'asmbuilder') {
    $wxOff = @{ DOTNET_EnableWriteXorExecute = '0' }
    $cases = @(
        @{ Id = 'asm0'; W = 'asmbuilder'; K = 0; Label = 'AssemblyBuilder static method, k=0' }
        @{ Id = 'dyn0'; W = 'dynmethod'; K = 0; Label = 'DynamicMethod, k=0' }
        @{ Id = 'compile0'; W = 'inlinees'; K = 0; Label = 'Expression.Compile, k=0' }
        @{ Id = 'asm16'; W = 'asmbuilder'; K = 16; Label = 'AssemblyBuilder static method, k=16' }
    )
    $asm = @{}
    foreach ($c in $cases) {
        foreach ($n in 1, $cpus) {
            $runs = 1..$cfg.Repeats | ForEach-Object {
                Invoke-Run '0' @('--mode', 'throughput', '--workload', $c.W, '--inlinees', $c.K, '--concurrency', $n,
                    '--preload', $cfg.Preload, '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "asm-$($c.Id)-n$n-r$_" $wxOff
            }
            $asm["$($c.Id)/$n"] = [pscustomobject]@{
                CallsPerS = Median ($runs.calls_per_s); Cores = Median ($runs.cores_busy)
                Build = Median ($runs.stage_build_ms); Compile = Median ($runs.stage_compile_ms); Invoke = Median ($runs.stage_invoke_ms)
            }
        }
    }
    function ARatio($id) { $asm["$id/$cpus"].CallsPerS / $asm["$id/1"].CallsPerS }
    function AInfl($id, $s) { if ($asm["$id/1"].$s -gt 0) { $asm["$id/$cpus"].$s / $asm["$id/1"].$s } else { [double]::NaN } }
    $e1 = AInfl 'asm0' 'Invoke'
    $e2 = ARatio 'asm0'
    $v = @(
        [pscustomobject]@{ Id = 'E1'; Claim = 'AssemblyBuilder k=0: first-invocation (JIT) stage inflation'; Value = $e1; Rule = 'supported >= 4.0, refuted < 2.0'; Verdict = Judge $e1 'ge' 4.0 2.0 }
        [pscustomobject]@{ Id = 'E2'; Claim = "AssemblyBuilder k=0: calls/s at $cpus threads / at 1 thread"; Value = $e2; Rule = 'supported <= 3.0, refuted >= 6.0'; Verdict = Judge $e2 'le' 3.0 6.0 }
    )
    $f = { param($x, $fmt) if ($x -is [double] -and [double]::IsNaN($x)) { 'n/a' } else { ([double]$x).ToString($fmt, [cultureinfo]::InvariantCulture) } }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('# Is the serialization specific to dynamic methods? (H8)')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Machine: $cpuName, $cpus logical CPUs. $hdr. Tracking off and W^X off for every row. Median of $($cfg.Repeats) run(s), $($cfg.Preload) delegates preloaded.")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| ID | Claim | Value | Rule | Verdict |')
    [void]$sb.AppendLine('|---|---|---:|---|---|')
    foreach ($p in $v) { [void]$sb.AppendLine("| $($p.Id) | $($p.Claim) | $(& $f $p.Value '0.00') | $($p.Rule) | **$($p.Verdict)** |") }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("| Case | 1 thread (calls/s) | $cpus threads | Speed-up | Cores busy at $cpus |")
    [void]$sb.AppendLine('|---|---:|---:|---:|---:|')
    foreach ($c in $cases) {
        $a = $asm["$($c.Id)/1"]; $b = $asm["$($c.Id)/$cpus"]
        [void]$sb.AppendLine("| $($c.Label) | $(& $f $a.CallsPerS '#,##0') | $(& $f $b.CallsPerS '#,##0') | $(& $f (ARatio $c.Id) '0.0')x | $(& $f $b.Cores '0.0') |")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Mean time per stage (ms), at 1 thread / at $cpus threads (inflation = ratio). Stage 1 = define/emit (or build tree), stage 2 = CreateType + delegate (or Compile()), stage 3 = first invoke.")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| Case | Stage 1 | Stage 2 | Stage 3 |')
    [void]$sb.AppendLine('|---|---:|---:|---:|')
    foreach ($c in $cases) {
        $a = $asm["$($c.Id)/1"]; $b = $asm["$($c.Id)/$cpus"]
        $cell = { param($s) if ($a.$s -gt 0) { "$(& $f $a.$s '0.000') / $(& $f $b.$s '0.000') ($(& $f ($b.$s / $a.$s) '0.0')x)" } else { '-' } }
        [void]$sb.AppendLine("| $($c.Label) | $(& $cell 'Build') | $(& $cell 'Compile') | $(& $cell 'Invoke') |")
    }
    $sb.ToString() | Set-Content (Join-Path $Out 'ASMBUILDER.md')
    Write-Host $sb.ToString()
    exit 0
}

# --- Section dynmethod (H7): which part of Compile() serializes ---
if ($Section -eq 'dynmethod') {
    $wxOff = @{ DOTNET_EnableWriteXorExecute = '0' }
    $cases = @(
        @{ Id = 'dyn0'; W = 'dynmethod'; K = 0; Label = 'Reflection.Emit, k=0' }
        @{ Id = 'dyn16'; W = 'dynmethod'; K = 16; Label = 'Reflection.Emit, k=16' }
        @{ Id = 'compile0'; W = 'inlinees'; K = 0; Label = 'Expression.Compile, k=0' }
        @{ Id = 'compile16'; W = 'inlinees'; K = 16; Label = 'Expression.Compile, k=16' }
    )
    $dyn = @{}
    foreach ($c in $cases) {
        foreach ($n in 1, $cpus) {
            $runs = 1..$cfg.Repeats | ForEach-Object {
                Invoke-Run '0' @('--mode', 'throughput', '--workload', $c.W, '--inlinees', $c.K, '--concurrency', $n,
                    '--preload', $cfg.Preload, '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "dyn-$($c.Id)-n$n-r$_" $wxOff
            }
            $dyn["$($c.Id)/$n"] = [pscustomobject]@{
                CallsPerS = Median ($runs.calls_per_s); Cores = Median ($runs.cores_busy)
                Build = Median ($runs.stage_build_ms); Compile = Median ($runs.stage_compile_ms); Invoke = Median ($runs.stage_invoke_ms)
            }
        }
    }
    function DRatio($id) { $dyn["$id/$cpus"].CallsPerS / $dyn["$id/1"].CallsPerS }
    function DInfl($id, $s) { if ($dyn["$id/1"].$s -gt 0) { $dyn["$id/$cpus"].$s / $dyn["$id/1"].$s } else { [double]::NaN } }
    $d1 = DRatio 'dyn0'
    $d2 = DInfl 'dyn0' 'Compile'
    $d3 = DInfl 'dyn0' 'Build'
    $v = @(
        [pscustomobject]@{ Id = 'D1'; Claim = "Reflection.Emit k=0: calls/s at $cpus threads / at 1 thread"; Value = $d1; Rule = 'supported <= 3.0, refuted >= 6.0'; Verdict = Judge $d1 'le' 3.0 6.0 }
        [pscustomobject]@{ Id = 'D2'; Claim = 'Reflection.Emit k=0: CreateDelegate stage inflation'; Value = $d2; Rule = 'supported >= 4.0, refuted < 2.0'; Verdict = Judge $d2 'ge' 4.0 2.0 }
        [pscustomobject]@{ Id = 'D3'; Claim = 'Reflection.Emit k=0: create + emit IL stage inflation'; Value = $d3; Rule = 'supported <= 2.5, refuted >= 5.0'; Verdict = Judge $d3 'le' 2.5 5.0 }
    )
    $f = { param($x, $fmt) if ($x -is [double] -and [double]::IsNaN($x)) { 'n/a' } else { ([double]$x).ToString($fmt, [cultureinfo]::InvariantCulture) } }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('# Which part of Compile() serializes? (H7)')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Machine: $cpuName, $cpus logical CPUs. $hdr. Tracking off and W^X off for every row. Median of $($cfg.Repeats) run(s), $($cfg.Preload) delegates preloaded.")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| ID | Claim | Value | Rule | Verdict |')
    [void]$sb.AppendLine('|---|---|---:|---|---|')
    foreach ($p in $v) { [void]$sb.AppendLine("| $($p.Id) | $($p.Claim) | $(& $f $p.Value '0.00') | $($p.Rule) | **$($p.Verdict)** |") }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("| Case | 1 thread (calls/s) | $cpus threads | Speed-up | Cores busy at $cpus |")
    [void]$sb.AppendLine('|---|---:|---:|---:|---:|')
    foreach ($c in $cases) {
        $a = $dyn["$($c.Id)/1"]; $b = $dyn["$($c.Id)/$cpus"]
        [void]$sb.AppendLine("| $($c.Label) | $(& $f $a.CallsPerS '#,##0') | $(& $f $b.CallsPerS '#,##0') | $(& $f (DRatio $c.Id) '0.0')x | $(& $f $b.Cores '0.0') |")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Mean time per stage (ms), at 1 thread / at $cpus threads (inflation = ratio). Emit rows: stage 1 = create + emit IL, stage 2 = CreateDelegate, stage 3 = first invoke. Expression rows: stage 1 = build tree, stage 2 = Compile(), stage 3 = first invoke.")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| Case | Stage 1 | Stage 2 | Stage 3 |')
    [void]$sb.AppendLine('|---|---:|---:|---:|')
    foreach ($c in $cases) {
        $a = $dyn["$($c.Id)/1"]; $b = $dyn["$($c.Id)/$cpus"]
        $cell = { param($s) if ($a.$s -gt 0) { "$(& $f $a.$s '0.000') / $(& $f $b.$s '0.000') ($(& $f ($b.$s / $a.$s) '0.0')x)" } else { '-' } }
        [void]$sb.AppendLine("| $($c.Label) | $(& $cell 'Build') | $(& $cell 'Compile') | $(& $cell 'Invoke') |")
    }
    $sb.ToString() | Set-Content (Join-Path $Out 'DYNMETHOD.md')
    Write-Host $sb.ToString()
    exit 0
}

# --- Section limiter (H6): ladder of controls, tracking off and W^X off throughout ---
if ($Section -eq 'limiter') {
    $wxOff = @{ DOTNET_EnableWriteXorExecute = '0' }
    $cases = @(
        @{ Id = 'compute'; W = 'compute'; K = 0; Preload = 0; Env = $wxOff; Label = 'compute: arithmetic only' }
        @{ Id = 'build'; W = 'build'; K = 16; Preload = 0; Env = $wxOff; Label = 'build: expression tree, k=16, no compile' }
        @{ Id = 'compile0'; W = 'inlinees'; K = 0; Preload = $cfg.Preload; Env = $wxOff; Label = 'compile: k=0' }
        @{ Id = 'compile16'; W = 'inlinees'; K = 16; Preload = $cfg.Preload; Env = $wxOff; Label = 'compile: k=16' }
        @{ Id = 'compile0-wks'; W = 'inlinees'; K = 0; Preload = $cfg.Preload; Env = $wxOff + @{ DOTNET_gcServer = '0' }; Label = 'compile: k=0, workstation GC' }
        @{ Id = 'compile0-nodatas'; W = 'inlinees'; K = 0; Preload = $cfg.Preload; Env = $wxOff + @{ DOTNET_GCDynamicAdaptationMode = '0' }; Label = 'compile: k=0, Server GC, DATAS off' }
    )
    $lim = @{}
    foreach ($c in $cases) {
        foreach ($n in 1, $cpus) {
            $runs = 1..$cfg.Repeats | ForEach-Object {
                Invoke-Run '0' @('--mode', 'throughput', '--workload', $c.W, '--inlinees', $c.K, '--concurrency', $n,
                    '--preload', $c.Preload, '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "lim-$($c.Id)-n$n-r$_" $c.Env
            }
            $lim["$($c.Id)/$n"] = [pscustomobject]@{
                CallsPerS = Median ($runs.calls_per_s); Cores = Median ($runs.cores_busy)
                Build = Median ($runs.stage_build_ms); Compile = Median ($runs.stage_compile_ms); Invoke = Median ($runs.stage_invoke_ms)
            }
        }
    }
    function LRatio($id) { $lim["$id/$cpus"].CallsPerS / $lim["$id/1"].CallsPerS }
    function Infl($id, $stages) {
        $a = 0.0; $b = 0.0
        foreach ($s in $stages) { $a += $lim["$id/1"].$s; $b += $lim["$id/$cpus"].$s }
        if ($a -gt 0) { $b / $a } else { [double]::NaN }
    }
    $g1 = [math]::Max((LRatio 'compile0-wks'), (LRatio 'compile0-nodatas'))
    $s1 = Infl 'compile0' @('Compile', 'Invoke')
    $v = @(
        [pscustomobject]@{ Id = 'M0'; Claim = "compute: calls/s at $cpus threads / at 1 thread"; Value = (LRatio 'compute'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (LRatio 'compute') 'ge' 6.0 3.0 }
        [pscustomobject]@{ Id = 'M1'; Claim = 'build (allocation only): same ratio'; Value = (LRatio 'build'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (LRatio 'build') 'ge' 6.0 3.0 }
        [pscustomobject]@{ Id = 'S1'; Claim = 'compile k=0: inflation of Compile()+first invoke time, all threads vs 1'; Value = $s1; Rule = 'supported >= 4.0, refuted < 2.0'; Verdict = Judge $s1 'ge' 4.0 2.0 }
        [pscustomobject]@{ Id = 'G1'; Claim = 'compile k=0: best speed-up under workstation GC or Server GC with DATAS off'; Value = $g1; Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge $g1 'ge' 6.0 3.0 }
    )
    $f = { param($x, $fmt) if ($x -is [double] -and [double]::IsNaN($x)) { 'n/a' } else { ([double]$x).ToString($fmt, [cultureinfo]::InvariantCulture) } }
    $sb = [System.Text.StringBuilder]::new()
    [void]$sb.AppendLine('# Where does the second limiter sit? (H6)')
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Machine: $cpuName, $cpus logical CPUs. $hdr. Tracking off and W^X off for every row. Median of $($cfg.Repeats) run(s).")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| ID | Claim | Value | Rule | Verdict |')
    [void]$sb.AppendLine('|---|---|---:|---|---|')
    foreach ($p in $v) { [void]$sb.AppendLine("| $($p.Id) | $($p.Claim) | $(& $f $p.Value '0.00') | $($p.Rule) | **$($p.Verdict)** |") }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("| Case | 1 thread (calls/s) | $cpus threads | Speed-up | Cores busy at $cpus |")
    [void]$sb.AppendLine('|---|---:|---:|---:|---:|')
    foreach ($c in $cases) {
        $a = $lim["$($c.Id)/1"]; $b = $lim["$($c.Id)/$cpus"]
        [void]$sb.AppendLine("| $($c.Label) | $(& $f $a.CallsPerS '#,##0') | $(& $f $b.CallsPerS '#,##0') | $(& $f (LRatio $c.Id) '0.0')x | $(& $f $b.Cores '0.0') |")
    }
    [void]$sb.AppendLine()
    [void]$sb.AppendLine("Mean time per stage of one call (ms), at 1 thread / at $cpus threads (inflation = ratio):")
    [void]$sb.AppendLine()
    [void]$sb.AppendLine('| Case | Build tree | Compile() | First invoke (JIT) |')
    [void]$sb.AppendLine('|---|---:|---:|---:|')
    foreach ($c in $cases | Where-Object { $_.W -ne 'compute' }) {
        $a = $lim["$($c.Id)/1"]; $b = $lim["$($c.Id)/$cpus"]
        $cell = { param($s) if ($a.$s -gt 0) { "$(& $f $a.$s '0.000') / $(& $f $b.$s '0.000') ($(& $f ($b.$s / $a.$s) '0.0')x)" } else { '-' } }
        [void]$sb.AppendLine("| $($c.Label) | $(& $cell 'Build') | $(& $cell 'Compile') | $(& $cell 'Invoke') |")
    }
    $sb.ToString() | Set-Content (Join-Path $Out 'LIMITER.md')
    Write-Host $sb.ToString()
    exit 0
}

# --- W1, W2: single thread, cost slope against live methods, by number of inlinees k ---
$ks = 0, 4, 16, 64
$slope = @{}
foreach ($k in $ks) {
    foreach ($knob in '1', '0') {
        $runs = 1..$cfg.Repeats | ForEach-Object {
            Invoke-Run $knob @('--mode', 'hwm', '--workload', 'inlinees', '--inlinees', $k, '--live', $cfg.Live, '--bucket', 1000, '--post', 0) "hwm-k$k-knob$knob-r$_"
        }
        $slope["$k/$knob"] = [pscustomobject]@{
            Slope = Median ($runs.slope_us_per_1k_calls); First = Median ($runs.first_ms); Last = Median ($runs.last_ms)
        }
    }
}
function Net($k) { $slope["$k/1"].Slope - $slope["$k/0"].Slope }

# --- W3, W4, W5: scaling from 1 to cpus threads with delegates already alive ---
$scaleCases = @(
    @{ Id = 'k16-on'; K = 16; Knob = '1' }
    @{ Id = 'k0-on'; K = 0; Knob = '1' }
    @{ Id = 'k16-off'; K = 16; Knob = '0' }
    @{ Id = 'k0-off'; K = 0; Knob = '0' }
)
$scale = @{}
foreach ($c in $scaleCases) {
    foreach ($n in 1, $cpus) {
        $runs = 1..$cfg.Repeats | ForEach-Object {
            Invoke-Run $c.Knob @('--mode', 'throughput', '--workload', 'inlinees', '--inlinees', $c.K, '--concurrency', $n,
                '--preload', $cfg.Preload, '--warmup', $cfg.Warmup, '--duration', $cfg.Duration) "scale-$($c.Id)-n$n-r$_"
        }
        $scale["$($c.Id)/$n"] = [pscustomobject]@{ CallsPerS = Median ($runs.calls_per_s); Cores = Median ($runs.cores_busy); P50 = Median ($runs.p50_ms) }
    }
}
function Ratio($id) { $scale["$id/$cpus"].CallsPerS / $scale["$id/1"].CallsPerS }

# --- Verdicts: thresholds fixed before any run (docs/HYPOTHESES.md, H3) ---
function Judge([double]$Value, [string]$Direction, [double]$Support, [double]$Refute) {
    if ([double]::IsNaN($Value) -or [double]::IsInfinity($Value)) { return 'INCONCLUSIVE' }
    if ($Direction -eq 'ge') { if ($Value -ge $Support) { 'SUPPORTED' } elseif ($Value -lt $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
    else { if ($Value -le $Support) { 'SUPPORTED' } elseif ($Value -ge $Refute) { 'REFUTED' } else { 'INCONCLUSIVE' } }
}
$net16 = Net 16
$w1 = if ($net16 -gt 0) { (Net 64) / $net16 } else { [double]::NaN }
$w2 = if ($net16 -gt 0) { (Net 0) / $net16 } else { [double]::NaN }
$preds = @(
    [pscustomobject]@{ Id = 'W1'; Claim = 'Cost growth scales with inlinees: net slope at k=64 / at k=16'; Value = $w1; Rule = 'supported >= 2.5, refuted < 1.5'; Verdict = Judge $w1 'ge' 2.5 1.5 }
    [pscustomobject]@{ Id = 'W2'; Claim = 'Growth needs inlining records: net slope at k=0 / at k=16'; Value = $w2; Rule = 'supported <= 0.15, refuted > 0.50'; Verdict = Judge $w2 'le' 0.15 0.5001 }
    [pscustomobject]@{ Id = 'W3'; Claim = "Serialized with records: calls/s at $cpus threads / at 1 thread (k=16, tracking on)"; Value = (Ratio 'k16-on'); Rule = 'supported <= 2.0, refuted >= 4.0'; Verdict = Judge (Ratio 'k16-on') 'le' 2.0 4.0 }
    [pscustomobject]@{ Id = 'W4'; Claim = "Scales without records: same ratio at k=0, tracking on"; Value = (Ratio 'k0-on'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (Ratio 'k0-on') 'ge' 6.0 3.0 }
    [pscustomobject]@{ Id = 'W5'; Claim = "Scales with the knob off: same ratio at k=16, tracking off"; Value = (Ratio 'k16-off'); Rule = 'supported >= 6.0, refuted < 3.0'; Verdict = Judge (Ratio 'k16-off') 'ge' 6.0 3.0 }
)
$allSupported = @($preds | Where-Object Verdict -ne 'SUPPORTED').Count -eq 0
$overall = if ($allSupported) { 'H3 SUPPORTED: cost tracks the number of inlining records, and the records serialize threads.' }
           elseif (@($preds | Where-Object Verdict -eq 'REFUTED').Count -eq 0) { 'H3 INCONCLUSIVE: no prediction was refuted, but not all were supported.' }
           else { 'H3 NOT FULLY SUPPORTED: at least one prediction was refuted; see the table.' }

# --- Report ---
$f = { param($v, $fmt) if ($v -is [double] -and [double]::IsNaN($v)) { 'n/a' } else { ([double]$v).ToString($fmt, [cultureinfo]::InvariantCulture) } }
$sb = [System.Text.StringBuilder]::new()
[void]$sb.AppendLine('# Why is inline tracking slow? Mechanism tests')
[void]$sb.AppendLine()
[void]$sb.AppendLine("Machine: $cpuName, $cpus logical CPUs. $hdr. Median of $($cfg.Repeats) run(s).")
[void]$sb.AppendLine()
[void]$sb.AppendLine("**$overall**")
[void]$sb.AppendLine()
[void]$sb.AppendLine('| ID | Claim | Value | Rule | Verdict |')
[void]$sb.AppendLine('|---|---|---:|---|---|')
foreach ($p in $preds) { [void]$sb.AppendLine("| $($p.Id) | $($p.Claim) | $(& $f $p.Value '0.00') | $($p.Rule) | **$($p.Verdict)** |") }
[void]$sb.AppendLine()
[void]$sb.AppendLine("## Single thread: cost per call while $($cfg.Live) delegates are retained")
[void]$sb.AppendLine()
[void]$sb.AppendLine('| Inlinees per tree (k) | Tracking on: first / last 1,000 calls (ms) | Tracking off: first / last (ms) | Slope on (us per 1k live) | Slope off | Net slope |')
[void]$sb.AppendLine('|---:|---:|---:|---:|---:|---:|')
foreach ($k in $ks) {
    $on = $slope["$k/1"]; $off = $slope["$k/0"]
    [void]$sb.AppendLine("| $k | $(& $f $on.First '0.000') / $(& $f $on.Last '0.000') | $(& $f $off.First '0.000') / $(& $f $off.Last '0.000') | $(& $f $on.Slope '0.00') | $(& $f $off.Slope '0.00') | $(& $f (Net $k) '0.00') |")
}
[void]$sb.AppendLine()
[void]$sb.AppendLine("## Threads: calls per second with $($cfg.Preload) delegates already alive")
[void]$sb.AppendLine()
[void]$sb.AppendLine("| Case | 1 thread | $cpus threads | Speed-up | Cores busy at $cpus | p50 latency at $cpus (ms) |")
[void]$sb.AppendLine('|---|---:|---:|---:|---:|---:|')
foreach ($c in $scaleCases) {
    $a = $scale["$($c.Id)/1"]; $b = $scale["$($c.Id)/$cpus"]
    $label = "k=$($c.K), tracking $(if ($c.Knob -eq '1') { 'on' } else { 'off' })"
    [void]$sb.AppendLine("| $label | $(& $f $a.CallsPerS '#,##0') | $(& $f $b.CallsPerS '#,##0') | $(& $f (Ratio $c.Id) '0.0')x | $(& $f $b.Cores '0.0') | $(& $f $b.P50 '0.0') |")
}
$report = $sb.ToString()
$report | Set-Content (Join-Path $Out 'WHY.md')
Write-Host $report
Write-Host "Wrote $(Join-Path $Out 'WHY.md')" -ForegroundColor Green
