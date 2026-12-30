#requires -RunAsAdministrator
<#
  Stop the moonx-based rotation started by start-moonx-rotate.ps1.

  The stop file carries the supervisor PID, so a stale stop file from an
  earlier run can never shut down a newer supervisor.
#>
param([string]$Repo = 'D:\src\MiniMax\Projects\IPTapDance')

$ErrorActionPreference = 'Continue'
$stopFile = Join-Path $Repo 'moonx-rotate.stop'

$sup = Get-CimInstance Win32_Process -Filter "Name = 'powershell.exe'" -ErrorAction SilentlyContinue |
  Where-Object { $_.CommandLine -like '*moonx-rotate-supervisor*' }
foreach ($p in $sup) {
  $p.ProcessId | Out-File -LiteralPath $stopFile -Encoding ascii
  Start-Sleep -Seconds 4
  Stop-Process -Id $p.ProcessId -Force -ErrorAction SilentlyContinue
  Write-Output ("stopped supervisor pid=" + $p.ProcessId)
}

Get-CimInstance Win32_Process -Filter "Name = 'moonx.exe'" -ErrorAction SilentlyContinue |
  ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
    Write-Output ("stopped moonx pid=" + $_.ProcessId)
  }

if ($null -eq $sup) { Write-Output 'no supervisor was running' }
Write-Output 'moonx rotation stopped'
