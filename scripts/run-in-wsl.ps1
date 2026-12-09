<#
.SYNOPSIS
  Runs the A/B benchmark natively inside WSL2 (Linux), copying the repo to the distro's home folder first
  so nothing is built under /mnt/c. Needs no Docker. The .NET SDK and PowerShell are installed per user
  into ~/.dotnet and ~/pwsh if missing (no sudo).
.PARAMETER Distro
  WSL distro name (default Ubuntu).
.PARAMETER Quick
  Short smoke run.
.PARAMETER ScriptName
  Driver under scripts/ to run (default run-ab.ps1; run-why.ps1 for the mechanism tests).
.PARAMETER ScriptArgs
  Extra arguments passed to that driver, for example '-Section wx -Out results/why-linux-wsl-full'.
#>
param(
    [string]$Distro = 'Ubuntu',
    [switch]$Quick,
    [string]$ScriptName = 'run-ab.ps1',
    [string]$ScriptArgs = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$wslRoot = (wsl -d $Distro -e wslpath -a ($root -replace '\\', '/')).Trim()
$quickArg = if ($Quick) { '-Quick' } else { '' }

$script = @"
set -e
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1 DOTNET_SYSTEM_GLOBALIZATION_INVARIANT=1
export PATH=`$HOME/.dotnet:`$HOME/pwsh:`$PATH
if ! dotnet --list-sdks 2>/dev/null | grep -q .; then
  curl -sSL https://dot.net/v1/dotnet-install.sh -o /tmp/dotnet-install.sh
  bash /tmp/dotnet-install.sh --channel 10.0 --install-dir `$HOME/.dotnet
fi
if ! command -v pwsh >/dev/null; then
  mkdir -p `$HOME/pwsh && curl -sSL https://github.com/PowerShell/PowerShell/releases/download/v7.7.1/powershell-7.7.1-linux-x64.tar.gz | tar -xz -C `$HOME/pwsh
  chmod +x `$HOME/pwsh/pwsh
fi
rm -rf `$HOME/repro && mkdir -p `$HOME/repro
cd '$wslRoot' && tar --exclude=./artifacts --exclude=./results --exclude=./bin --exclude=./obj -cf - . | tar -xf - -C `$HOME/repro
cd `$HOME/repro
pwsh -NoProfile -File scripts/$ScriptName $quickArg $ScriptArgs
mkdir -p '$wslRoot/results' && cp -r results/* '$wslRoot/results/'
"@

$tmp = Join-Path $env:TEMP 'wsl-run.sh'
[IO.File]::WriteAllText($tmp, ($script -replace "`r`n", "`n"))
wsl -d $Distro -e bash (wsl -d $Distro -e wslpath -a ($tmp -replace '\\', '/')).Trim()
