#
# Continuous sampler for the moonx-based rotation.
#
# Every -EverySeconds it records: whether moonx is alive, how far ipflip.log
# has advanced, the live IPv4/IPv6 addresses, and how stale the newest program
# log line is. That staleness column is what catches a Wasm runtime hang, which
# a frozen process table would not reveal.
#
# Output: moonx-monitor.csv (appended, UTF-8) plus a one-line summary on stdout.
param(
  [string]$Repo = 'D:\src\MiniMax\Projects\IPTapDance',
  [int]$Minutes = 30,
  [int]$EverySeconds = 60,
  [string]$CsvFile = 'moonx-monitor.csv'
)

$ErrorActionPreference = 'Continue'
Set-Location -LiteralPath $Repo
$csv = Join-Path $Repo $CsvFile
$log = Join-Path $Repo 'ipflip.log'

if (-not (Test-Path -LiteralPath $csv)) {
  'time,moonx_alive,log_lines,last_log_time,log_age_s,ipv4,ipv6_count,ipv6_first,note' | Out-File -LiteralPath $csv -Encoding utf8
}

$deadline = (Get-Date).AddMinutes($Minutes)
while ((Get-Date) -lt $deadline) {
  $alive = (Get-Process -Name moonx -ErrorAction SilentlyContinue | Measure-Object).Count
  $lines = 0
  $lastTime = ''
  $age = -1
  $note = ''
  if (Test-Path -LiteralPath $log) {
    $all = Get-Content -LiteralPath $log -Tail 200
    $lines = (Get-Content -LiteralPath $log | Measure-Object -Line).Lines
    $last = $all | Where-Object { $_ -match '^\[\d{4}-' } | Select-Object -Last 1
    if ($null -ne $last) {
      $m = [regex]::Match($last, '^\[(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2})\]')
      if ($m.Success) {
        $lastTime = $m.Groups[1].Value
        $age = [int]((Get-Date) - [datetime]::ParseExact($lastTime, 'yyyy-MM-dd HH:mm:ss', $null)).TotalSeconds
      }
    }
  }
  if ($alive -eq 0) { $note = 'moonx_not_running' }
  elseif ($age -gt 300) { $note = 'log_stale_' + $age + 's_suspected_hang' }

  $v4 = ''
  Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -like '192.168.*' } |
    ForEach-Object { if ($v4 -eq '') { $v4 = $_.IPAddress } }
  $v6 = @(Get-NetIPAddress -AddressFamily IPv6 -ErrorAction SilentlyContinue |
    Where-Object { $_.IPAddress -like '24*' -and $_.AddressState -ne 'Deprecated' } |
    ForEach-Object { $_.IPAddress })
  $v6First = ''
  if ($v6.Count -gt 0) { $v6First = $v6[0] }

  $row = @(
    (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'),
    $alive,
    $lines,
    $lastTime,
    $age,
    $v4,
    $v6.Count,
    $v6First,
    $note
  ) -join ','
  $row | Out-File -LiteralPath $csv -Append -Encoding utf8
  Write-Output $row
  Start-Sleep -Seconds $EverySeconds
}

Write-Output 'watcher finished'
