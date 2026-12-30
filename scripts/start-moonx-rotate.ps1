#requires -RunAsAdministrator
<#
  Switch IP rotation from the scheduled task to a long-lived moonx run.

  Order of operations:
    1. Stop a running IPTapDanceBlock instance and remove the task (this tool
       no longer needs per-minute task runs).
    2. Kill any earlier moonx rotation process and its supervisor.
    3. Start scripts\moonx-rotate-supervisor.ps1 hidden; the supervisor runs
       moonx riantr/IPTapDance@latest and restarts it if it exits.

  Must run elevated: changing an IP address needs Administrator.
  scripts\stop-moonx-rotate.ps1 stops it again.
#>
param(
  [string]$Repo = 'D:\src\MiniMax\Projects\IPTapDance',
  [string]$TaskName = 'IPTapDanceBlock',
  [switch]$KeepTask,
  [switch]$NoV6,
  [int]$IntervalMinutes = 1,
  [string]$BlockDuration = '50ms',
  [int]$BlockIntervalMinutes = 1
)

$ErrorActionPreference = 'Stop'
Set-Location -LiteralPath $Repo

# 1. Retire the scheduled task.
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($null -ne $task -and -not $KeepTask) {
  try { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch { }
  Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
  Write-Output ("removed scheduled task: " + $TaskName)
} elseif ($null -eq $task) {
  Write-Output ("scheduled task not present: " + $TaskName)
} else {
  Write-Output ("kept scheduled task: " + $TaskName)
}

# 2. Stop any supervisor and moonx process started earlier.
$old = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -like '*moonx-rotate-supervisor*' }
foreach ($p in $old) { Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue }
Get-CimInstance Win32_Process -Filter "Name = 'moonx.exe'" -ErrorAction SilentlyContinue |
  ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
Start-Sleep -Seconds 2

# 3. Start the supervisor hidden.
$argv = @('--interval', ($IntervalMinutes.ToString() + 'm'))
$argv += @('--block-duration', $BlockDuration)
$argv += @('--block-interval', ($BlockIntervalMinutes.ToString() + 'm'))
if ($NoV6) { $argv += '--no-v6' }
$argText = ($argv -join ' ')

$supervisor = Join-Path $Repo 'scripts\moonx-rotate-supervisor.ps1'
$argList = @(
  '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
  '-File', ('"' + $supervisor + '"'),
  '-Repo', ('"' + $Repo + '"'),
  '-ProgramArgsText', ('"' + $argText + '"')
)
$proc = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -WindowStyle Hidden -PassThru
Write-Output ("supervisor pid=" + $proc.Id + " args=" + $argText)
Write-Output ("log: " + (Join-Path $Repo 'moonx-rotate.log'))
Write-Output ("program log: " + (Join-Path $Repo 'ipflip.log'))
