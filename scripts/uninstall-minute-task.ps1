param(
  [string]$TaskName = 'IPTapDanceBlock'
)
$ErrorActionPreference = 'Stop'

# Remove the scheduled task registered by install-minute-task.ps1.
# Requires an elevated (Administrator) PowerShell.

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
  [Security.Principal.WindowsBuiltInRole]::Administrator
)
if (-not $isAdmin) {
  Write-Host 'Administrator rights are required to remove the scheduled task.'
  Write-Host 'Open PowerShell as Administrator and run this script again.'
  exit 1
}

$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $task) {
  Write-Host "Scheduled task not found: $TaskName"
  exit 0
}

Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
Write-Host "Removed scheduled task: $TaskName"
Write-Host 'Note: the last IPv4/IPv6 address written by the task is left in place.'
Write-Host 'Restore manually (elevated) if needed, with your own adapter/address:'
Write-Host '  netsh interface ip set address name="<iface>" static <origin-ip> 255.255.255.0 <gateway>'
Write-Host '  Restart-NetAdapter -Name "<iface>"'
