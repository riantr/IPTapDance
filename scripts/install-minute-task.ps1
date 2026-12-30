param(
  [string]$TaskName = 'IPTapDanceBlock',
  [string]$BlockDuration = '50ms',
  [int]$IntervalMinutes = 1,
  [switch]$NoV6
)
$ErrorActionPreference = 'Stop'

# Register a Windows scheduled task that runs IPTapDance once per minute in
# "single-shot" mode instead of keeping a long-lived rotation loop alive.
#
# Why: the built-in long loop blocks on a 60 s @async.sleep between cycles. On
# some hosts that suspend intermittently hangs (the log stops after a cycle and
# every thread waits forever), so the rotation silently dies. A fresh process
# per minute performs one cycle and exits, avoiding long sleeps entirely.
#
# How the 50 ms block still fires every run: with --block-interval 0 the first
# block check (now >= start + 0) is due immediately, so the run pauses for
# --block-duration before rotating. --once makes it exit after one cycle.
# IPv6 rotation is on by default (same as the program defaults); pass -NoV6 to
# keep IPv4 only.
#
# Requires an elevated (Administrator) PowerShell.

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
  Write-Host 'Administrator rights are required to register the scheduled task.'
  Write-Host 'Open PowerShell as Administrator and run this script again.'
  exit 1
}

if ($IntervalMinutes -lt 1) {
  Write-Host 'IntervalMinutes must be at least 1.'
  exit 1
}

$repo = Split-Path $PSScriptRoot -Parent
$exe  = Join-Path $repo '_build\native\debug\build\IPTapDance.exe'
if (-not (Test-Path -LiteralPath $exe)) {
  Push-Location -LiteralPath $repo
  try {
    moon build --target native
    if ($LASTEXITCODE -ne 0) { throw 'moon build failed' }
  } finally {
    Pop-Location
  }
}

$cliArgs = @('--once', '--block-duration', $BlockDuration, '--block-interval', '0')
if ($NoV6) { $cliArgs += '--no-v6' }

# WorkingDirectory must be the repo root: ipflip.log is written relative to CWD.
$action = New-ScheduledTaskAction -Execute $exe -Argument ($cliArgs -join ' ') -WorkingDirectory $repo
$trigger = New-ScheduledTaskTrigger -Once -At ((Get-Date).AddMinutes(1)) -RepetitionInterval (New-TimeSpan -Minutes $IntervalMinutes)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest

Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Force | Out-Null

Write-Host "Registered scheduled task: $TaskName"
Write-Host "  command : $exe $($cliArgs -join ' ')"
Write-Host "  workdir : $repo"
Write-Host "  schedule: every $IntervalMinutes minute(s), first run in ~1 minute"
Write-Host "Check with : Get-ScheduledTaskInfo -TaskName $TaskName (elevated)"
Write-Host '             or: Get-Content .\ipflip.log -Tail 12'
Write-Host 'Remove with : .\scripts\uninstall-minute-task.ps1'
