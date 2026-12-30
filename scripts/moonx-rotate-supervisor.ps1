#requires -RunAsAdministrator
<#
  Supervisor for moonx-based IP rotation.

  Keeps `moonx riantr/IPTapDance@latest` running as a long-lived process and
  restarts it if the Wasm runtime ever exits, so the per-minute scheduled task
  is no longer needed.

  Status lines are ASCII on purpose: the program prints Chinese adapter names.
#>
param(
  [string]$Repo = 'D:\src\MiniMax\Projects\IPTapDance',
  [string]$Coord = 'riantr/IPTapDance@latest',
  [string]$ProgramArgsText = '',
  [string]$LogFile = 'moonx-rotate.log',
  [string]$StopFile = 'moonx-rotate.stop',
  [int]$RestartDelaySeconds = 10
)

$ErrorActionPreference = 'Continue'
$stopPath = Join-Path $Repo $StopFile
$logPath = Join-Path $Repo $LogFile
$moonx = Join-Path $env:USERPROFILE '.moon\bin\moonx.exe'
if (-not (Test-Path -LiteralPath $moonx)) { $moonx = 'moonx' }

Set-Location -LiteralPath $Repo

function Write-Status([string]$line) {
  $stamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
  "[$stamp] $line" | Out-File -LiteralPath $logPath -Append -Encoding utf8
}

$argv = @($Coord)
if ($ProgramArgsText.Trim().Length -gt 0) {
  $argv += ($ProgramArgsText.Trim() -split '\s+')
}

Write-Status ("supervisor start pid=" + $PID + " argv=" + ($argv -join ' '))

$runs = 0
while ($true) {
  if (Test-Path -LiteralPath $stopPath) {
    $mark = (Get-Content -LiteralPath $stopPath -Raw -ErrorAction SilentlyContinue)
    if ($null -ne $mark -and $mark.Trim() -eq $PID.ToString()) {
      Write-Status 'supervisor stop requested'
      break
    }
  }
  $runs = $runs + 1
  Write-Status ("run #" + $runs + " launching moonx")
  $started = Get-Date
  & $moonx @argv 2>&1 | ForEach-Object { $_ | Out-File -LiteralPath $logPath -Append -Encoding utf8 }
  $code = $LASTEXITCODE
  $secs = [int]((Get-Date) - $started).TotalSeconds
  Write-Status ("run #" + $runs + " exited code=" + $code + " after " + $secs + "s")
  if ($secs -lt 30) {
    Write-Status ("run #" + $runs + " was short-lived; backing off " + $RestartDelaySeconds + "s")
    Start-Sleep -Seconds $RestartDelaySeconds
  } else {
    Start-Sleep -Seconds 3
  }
}

Write-Status 'supervisor exit'
