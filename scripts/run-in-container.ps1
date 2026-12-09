<#
.SYNOPSIS
  Runs the A/B benchmark inside a Linux container, so nothing runs on the host and CPU/memory are capped.
.PARAMETER Cpus
  CPU limit for the container (default 8). Also sets the logical CPU count the runtime sees.
.PARAMETER Memory
  Memory limit (default 8g).
.PARAMETER Quick
  Pass through for a short smoke run.
#>
param(
    [double]$Cpus = 8,
    [string]$Memory = '8g',
    [switch]$Quick
)

$ErrorActionPreference = 'Stop'
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) { throw 'docker not found; install Docker Desktop or Podman (alias docker).' }
$root = Split-Path $PSScriptRoot -Parent
$out = Join-Path $root 'results'
New-Item -ItemType Directory -Force $out | Out-Null

docker build -t inline-tracking-convoy $root
if ($LASTEXITCODE -ne 0) { throw 'docker build failed' }

$extra = if ($Quick) { @('-Quick') } else { @() }
docker run --rm --cpus $Cpus --memory $Memory -v "${out}:/repo/results" inline-tracking-convoy @extra
